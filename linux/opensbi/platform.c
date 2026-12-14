/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * OpenSBI platform for this project's SoC (soc/rv32_soc.v, docs/SOC.md):
 * one hart (or SOC_HARTS of them: below), the timer and software interrupt
 * in the CLINT layout at 0x0200_0000 (registers 32 bits wide: no 64-bit
 * accesses), and the SoC's
 * own UART at 0x1000_0000, which no OpenSBI driver knows, so its two
 * registers are driven here. Linux talks to the console through SBI (the
 * debug console extension), so it needs no driver for this UART either.
 */
#include <sbi/riscv_asm.h>
#include <sbi/riscv_io.h>
#include <sbi/sbi_console.h>
#include <sbi/sbi_const.h>
#include <sbi/sbi_ipi.h>
#include <sbi/sbi_irqchip.h>
#include <sbi/sbi_platform.h>
#include <sbi/sbi_system.h>
#include <sbi/sbi_timer.h>

/*
 * Several harts (ROADMAP X10; soc/rv32_soc.v compiled with SOC_MP,
 * docs/MP.md): built with SOC_HARTS=<n> on OpenSBI's make command line
 * (objects.mk; scripts/linux_build.py --harts). Then there is an msip and an
 * mtimecmp per hart, and the console's state below is shared, so it is kept
 * under two locks. With one hart nothing here compiles to anything else
 * than it did: the image of `make linux` must stay what it was.
 */
#ifndef SOC_HARTS
#define SOC_HARTS 1
#endif
#if SOC_HARTS > 1
#include <sbi/riscv_locks.h>
#include <sbi/sbi_hart.h>
static spinlock_t rx_lock = SPIN_LOCK_INITIALIZER;  /* the receive buffer and the UART's receiver */
static spinlock_t tx_lock = SPIN_LOCK_INITIALIZER;  /* the UART's transmitter */
#define SOC_LOCK(l)    spin_lock(l)
#define SOC_UNLOCK(l)  spin_unlock(l)
#define SOC_THIS_HART  current_hartid()
#else
#define SOC_LOCK(l)    do { } while (0)
#define SOC_UNLOCK(l)  do { } while (0)
#define SOC_THIS_HART  0
#endif

/*
 * The timer and the software interrupt are driven here rather than by
 * OpenSBI's ACLINT drivers: each of those adds a region to the root
 * domain, and with the firmware's two and the one that lets S and U mode
 * reach everything that makes five, while the core has four PMP entries
 * (rtl/, PMP_ENTRIES). OpenSBI then leaves out the last region, the one S
 * mode needs, and the kernel's first fetch is an access fault. M mode
 * reaches these registers without a PMP entry.
 */
#define SOC_CLINT_ADDR   0x02000000
#define SOC_MSIP         (SOC_CLINT_ADDR + 0x0000)
#define SOC_MTIMECMP     (SOC_CLINT_ADDR + 0x4000)    /* low word, then high */
#define SOC_MTIME        (SOC_CLINT_ADDR + 0xbff8)
#define SOC_UART_ADDR    0x10000000
#define SOC_TIMER_FREQ   27000000   /* mtime counts clock cycles; the board's clock */

#define UART_TXDATA      0x0        /* write: send; read: bit 31 = busy */
#define UART_RXDATA      0x4        /* read: bit 31 = empty, bits 7:0 = the byte */

static u64 soc_timer_value(void)
{
	volatile u32 *t = (volatile u32 *)SOC_MTIME;
	u32 hi, lo;
	do {                    /* the low word may carry into the high one between reads */
		hi = readl(&t[1]);
		lo = readl(&t[0]);
	} while (hi != readl(&t[1]));
	return ((u64)hi << 32) | lo;
}

static void soc_timer_event_start(u64 next)
{
	volatile u32 *c = (volatile u32 *)(SOC_MTIMECMP + 8 * SOC_THIS_HART);
	/* No spurious interrupt in between: the high word to all ones first. */
	writel(0xffffffffu, &c[1]);
	writel((u32)next, &c[0]);
	writel((u32)(next >> 32), &c[1]);
}

static void soc_timer_event_stop(void)
{
	volatile u32 *c = (volatile u32 *)(SOC_MTIMECMP + 8 * SOC_THIS_HART);
	writel(0xffffffffu, &c[1]);
	writel(0xffffffffu, &c[0]);
}

static struct sbi_timer_device soc_timer = {
	.name = "rv32-soc-timer",
	.timer_freq = SOC_TIMER_FREQ,
	.timer_value = soc_timer_value,
	.timer_event_start = soc_timer_event_start,
	.timer_event_stop = soc_timer_event_stop,
};

/* A hart's index is its number here (the platform gives no other table). */
#if SOC_HARTS > 1
#define SOC_MSIP_OF(hart_index)  (SOC_MSIP + 4 * (hart_index))
#else
#define SOC_MSIP_OF(hart_index)  SOC_MSIP
#endif

static void soc_ipi_send(u32 hart_index)
{
	writel(1, (volatile u32 *)SOC_MSIP_OF(hart_index));
}

static void soc_ipi_clear(u32 hart_index)
{
	writel(0, (volatile u32 *)SOC_MSIP_OF(hart_index));
}

static struct sbi_ipi_device soc_ipi = {
	.name = "rv32-soc-msip",
	.ipi_send = soc_ipi_send,
	.ipi_clear = soc_ipi_clear,
};


/*
 * Input. The UART holds one received byte, and a byte arrives every 2,340
 * clock cycles at 115200 baud, while Linux asks for input through SBI only
 * when its console's poll timer fires (every few milliseconds). Read that
 * way, all but one byte of a typed line were lost on the RTL (the
 * reference model's receiver never loses a byte, so it did not show
 * there). So the receive interrupt (CTRL bit 0, mip.MEIP) is taken here in
 * machine mode and every byte goes into a buffer that getc empties.
 */
#define UART_CTRL        0xc        /* bit 0: interrupt while a byte waits */
#define RX_SIZE          256
static unsigned char rx_buf[RX_SIZE];
static unsigned int rx_head, rx_tail;   /* bytes rx_head..rx_tail-1 wait */
static unsigned int rx_overruns, rx_full; /* bytes lost by the UART, by this buffer */
static unsigned long first_lost_pc, first_lost_mode, first_lost_from_irq;
static u64 first_lost_time;
static int draining_from_irq;

/* Called with rx_lock held. */
static void soc_uart_drain_locked(void)
{
	u32 v;
	while (!((v = readl((volatile char *)SOC_UART_ADDR + UART_RXDATA)) & 0x80000000u)) {
		if ((v & 0x40000000u) && rx_overruns++ == 0) {
			/* Where the hart was when the late byte was noticed. */
			first_lost_pc = csr_read(CSR_MEPC);
			first_lost_mode = (csr_read(CSR_MSTATUS) >> 11) & 3;
			first_lost_from_irq = draining_from_irq;
			first_lost_time = soc_timer_value();
			sbi_printf("\nrv32-soc: first input byte lost: noticed %s at mtime %lu, mepc 0x%lx, mode %lu\n",
				   first_lost_from_irq ? "by the receive interrupt" : "in an SBI call",
				   (unsigned long)first_lost_time, first_lost_pc, first_lost_mode);
		}
		if (rx_tail - rx_head < RX_SIZE)
			rx_buf[rx_tail++ % RX_SIZE] = (unsigned char)v;
		else
			rx_full++;
	}
}

static void soc_uart_drain(void)
{
	SOC_LOCK(&rx_lock);
	soc_uart_drain_locked();
	SOC_UNLOCK(&rx_lock);
}

static int soc_uart_irq(void)
{
	SOC_LOCK(&rx_lock);
	draining_from_irq = 1;
	soc_uart_drain_locked();
	draining_from_irq = 0;
	SOC_UNLOCK(&rx_lock);
	return 0;
}

static void soc_uart_putc(char ch)
{
	volatile char *base = (volatile char *)SOC_UART_ADDR;
	/* A write while the transmitter is busy is ignored: wait first. The
	 * wait is in machine mode with interrupts off and lasts up to a byte's
	 * time, in which a byte can arrive: keep taking them meanwhile. With
	 * several harts the wait and the write are one hart's at a time. */
	SOC_LOCK(&tx_lock);
	while (readl(base + UART_TXDATA) & 0x80000000u)
		soc_uart_drain();
	writel((unsigned char)ch, base + UART_TXDATA);
	SOC_UNLOCK(&tx_lock);
}

static int soc_uart_getc(void)
{
#if SOC_HARTS > 1
	int ch = -1;
	spin_lock(&rx_lock);
	soc_uart_drain_locked();
	if (rx_head != rx_tail)
		ch = rx_buf[rx_head++ % RX_SIZE];
	spin_unlock(&rx_lock);
	return ch;
#else
	soc_uart_drain();
	if (rx_head == rx_tail)
		return -1;
	return rx_buf[rx_head++ % RX_SIZE];
#endif
}

static struct sbi_console_device soc_uart = {
	.name = "rv32-soc-uart",
	.console_putc = soc_uart_putc,
	.console_getc = soc_uart_getc,
};

/*
 * Power off and reset: the SoC has no such device. In simulation the byte
 * 0x04 on the UART ends the run (tb/tb_soc.v and ref/rv32_ref.c report
 * RESULT EXIT), which is the nearest thing to powering off; on a board it
 * would only be a byte sent. Either way the hart then waits for ever.
 */
static int soc_reset_check(u32 type, u32 reason)
{
	return 1;
}

static void soc_reset(u32 type, u32 reason)
{
	/* Say whether typed input was lost, and where (tests read this). */
	sbi_printf("rv32-soc: input lost: %u by the UART (overrun), %u by OpenSBI's buffer\n",
		   rx_overruns, rx_full);
	if (rx_overruns)
		sbi_printf("rv32-soc: the first was noticed %s at mtime %lu, mepc 0x%lx, mode %lu before the trap\n",
			   first_lost_from_irq ? "by the receive interrupt" : "in an SBI call",
			   (unsigned long)first_lost_time, first_lost_pc, first_lost_mode);
	soc_uart_putc(0x04);
	for (;;)
		wfi();
}

static struct sbi_system_reset_device soc_reset_dev = {
	.name = "rv32-soc-uart-eot",
	.system_reset_check = soc_reset_check,
	.system_reset = soc_reset,
};

static int platform_early_init(bool cold_boot)
{
	if (cold_boot)
		sbi_system_reset_add_device(&soc_reset_dev);
	return 0;
}

static int platform_console_init(void)
{
	sbi_console_set_device(&soc_uart);
	return 0;
}

static int platform_irqchip_init(bool cold_boot)
{
	if (cold_boot) {
		sbi_irqchip_set_irqfn(soc_uart_irq);    /* OpenSBI then enables mie.MEIE */
		writel(1, (volatile char *)SOC_UART_ADDR + UART_CTRL);
	}
	return 0;
}

static int platform_ipi_init(bool cold_boot)
{
	if (cold_boot)
		sbi_ipi_set_device(&soc_ipi);
	return 0;
}

static int platform_timer_init(bool cold_boot)
{
	if (cold_boot)
		sbi_timer_set_device(&soc_timer);
	return 0;
}

#if SOC_HARTS > 1
/*
 * The UART's interrupt goes to every core (soc/rv32_soc.v), and OpenSBI
 * enables mie.MEIE on every hart that has a handler for it. One hart is
 * enough to take a byte: the one that booted first keeps the interrupt,
 * the others give it up here, each time they are started.
 */
static int platform_final_init(bool cold_boot)
{
	if (!cold_boot)
		csr_clear(CSR_MIE, MIP_MEIP);
	return 0;
}
#endif

const struct sbi_platform_operations platform_ops = {
#if SOC_HARTS > 1
	.final_init   = platform_final_init,
#endif
	.early_init   = platform_early_init,
	.console_init = platform_console_init,
	.irqchip_init = platform_irqchip_init,
	.ipi_init     = platform_ipi_init,
	.timer_init   = platform_timer_init,
};

const struct sbi_platform platform = {
	.opensbi_version   = OPENSBI_VERSION,
	.platform_version  = SBI_PLATFORM_VERSION(0x0, 0x01),
	.name              = "rv32-cpu SoC",
	.features          = SBI_PLATFORM_DEFAULT_FEATURES,
	.hart_count        = SOC_HARTS,
	.hart_stack_size   = SBI_PLATFORM_DEFAULT_HART_STACK_SIZE,
	.heap_size         = SBI_PLATFORM_DEFAULT_HEAP_SIZE(SOC_HARTS),
	.platform_ops_addr = (unsigned long)&platform_ops,
};
