/* fw.c - machine-mode firmware: set-up, the SBI calls, interrupt forwarding.
 *
 * What machine mode does for the kernel, and why it is done here:
 *
 * - The timer (soc/soc_timer.v) and the UART (soc/soc_uart.v) can only
 *   raise machine interrupts. The firmware takes them and raises the
 *   supervisor's timer or external interrupt instead (mip.STIP, mip.SEIP),
 *   which are delegated to the kernel. A timer interrupt is switched off
 *   (mie.MTIE) until the kernel names the next time; a received byte is
 *   taken from the UART at once, because its receiver holds only one, and
 *   kept in a small buffer until the kernel asks for it.
 * - The console: the kernel prints and reads through SBI calls and never
 *   touches the UART.
 * - PMP: the firmware's own memory is closed to supervisor and user mode;
 *   everything else is open, and dividing that is the kernel's business
 *   (page tables).
 *
 * - Several harts. Each has its own timer compare register, and the
 *   firmware of each hart serves that hart's timer. The UART interrupts
 *   hart 0 only (the others leave mie.MEIE off), so the received bytes
 *   and the supervisor's external interrupt are hart 0's. The harts
 *   other than 0 wait here after reset until the kernel starts them
 *   (SBI_HART_START). One hart interrupts another through its msip
 *   (SBI_IPI), which arrives there as the supervisor's software interrupt.
 *   The firmware has no lock: its state is per hart, or written by one
 *   hart only (the receive buffer: hart 0 puts, and takes when the kernel
 *   on hart 0 asks), and the kernel sends one byte at a time.
 *
 * Everything that can be delegated is: page faults, illegal instructions,
 * misaligned and failed accesses, ECALL from user mode, breakpoints. Only
 * ECALL from supervisor mode comes here.
 */
#include <stdint.h>
#include "sbi.h"

#define REG32(addr)   (*(volatile uint32_t *)(addr))
#define MSIP(h)        REG32(0x02000000 + 4 * (h))
#define MTIMECMP_LO(h) REG32(0x02004000 + 8 * (h))
#define MTIMECMP_HI(h) REG32(0x02004004 + 8 * (h))
#define UART_TXDATA   REG32(0x10000000)
#define UART_RXDATA   REG32(0x10000004)
#define UART_CTRL     REG32(0x1000000c)
#define UART_BUSY     0x80000000u
#define UART_RX_EMPTY 0x80000000u

#define MIP_SSIP 0x002u
#define MIP_STIP 0x020u
#define MIP_SEIP 0x200u
#define MIE_MSIE 0x008u
#define MIE_MTIE 0x080u
#define MIE_MEIE 0x800u

#define csr_read(name)        ({ uint32_t v_; __asm__ volatile("csrr %0, " #name : "=r"(v_)); v_; })
#define csr_write(name, v)    __asm__ volatile("csrw " #name ", %0" : : "r"((uint32_t)(v)))
#define csr_set(name, bits)   __asm__ volatile("csrs " #name ", %0" : : "r"((uint32_t)(bits)))
#define csr_clear(name, bits) __asm__ volatile("csrc " #name ", %0" : : "r"((uint32_t)(bits)))

extern char _fw_end[], _kernel_entry[];

/* Received bytes the kernel has not asked for yet. Head and tail count
 * bytes; the buffer is full when they are RX_SIZE apart, and a byte that
 * arrives then is dropped. */
#define RX_SIZE 64
static uint8_t  rx_buf[RX_SIZE];
static uint32_t rx_head, rx_tail;

static void uart_put(uint32_t c) {
    while (UART_TXDATA & UART_BUSY) { }
    UART_TXDATA = c & 0xff;
}

static void fw_puts(const char *s) {
    while (*s) uart_put((uint8_t)*s++);
}

static void fw_hex(uint32_t v) {
    for (int i = 28; i >= 0; i -= 4) uart_put("0123456789abcdef"[(v >> i) & 15]);
}

static void shutdown(void) __attribute__((noreturn));
static void shutdown(void) {
    /* The testbenches end the run on this byte (EOT), as they do for the
     * bare programs' exit(). On the board the machine simply stops. */
    uart_put(0x04);
    csr_write(mie, 0);
    for (;;) __asm__ volatile("wfi");
}

/* The harts the firmware has room for (fw.ld: a stack each). */
#define FW_NHARTS 8
/* Where hart h is to start, once the kernel has said; 0 before. */
static volatile uint32_t hart_entry[FW_NHARTS];
/* Set by hart 0 when the firmware's memory is ready. In .data: the others
 * read it while hart 0 is still clearing .bss. */
static volatile uint32_t fw_ready __attribute__((section(".data"))) = 0;

/* What every hart sets up for itself. */
static void hart_setup(void) {
    /* PMP, lowest entry first: devices (below RAM) read/write; the
     * firmware nothing; the rest of the address space everything.
     * pmpaddr holds address bits 33:2; each entry is top-of-range (TOR,
     * A = 1), from the previous entry's address up to its own. */
    csr_write(pmpaddr0, 0x80000000u >> 2);
    csr_write(pmpaddr1, (uint32_t)_fw_end >> 2);
    csr_write(pmpaddr2, 0xffffffffu);
    csr_write(pmpcfg0, 0x0b | 0x08 << 8 | 0x0f << 16);

    /* Exceptions 0-8 (not 9, ECALL from supervisor mode), 12, 13, 15. */
    csr_write(medeleg, 0xb1ff);
    csr_write(mideleg, MIP_SSIP | MIP_STIP | MIP_SEIP);
    csr_write(mcounteren, 7);
    /* mret will enter supervisor mode (MPP = 1) with interrupts as the
     * kernel left them: off. */
    csr_write(mstatus, (csr_read(mstatus) & ~0x1800u) | 0x0800u);
}

/* Called once from reset, on hart 0; returns where the kernel starts. */
uint32_t fw_init(void) {
    hart_setup();
    UART_CTRL = 1;                              /* interrupt on a received byte */
    csr_write(mie, MIE_MEIE | MIE_MSIE);
    fw_ready = 1;
    return (uint32_t)_kernel_entry;
}

/* The other harts, from reset: wait until the kernel wants this one, and
 * return where it is to start. (Machine mode has its interrupts off, so
 * nothing is taken while it waits.) */
uint32_t fw_secondary(uint32_t hart) {
    uint32_t entry;
    while (!fw_ready) { }
    if (hart >= FW_NHARTS)
        for (;;) __asm__ volatile("wfi");       /* no room for it: it stays here */
    hart_setup();
    csr_write(mie, MIE_MSIE);
    while (!(entry = hart_entry[hart])) { }
    return entry;
}

/* regs: the registers saved by fw_trap_entry (ra t0-t2 a0-a7 t3-t6). */
enum { R_A0 = 4, R_A1 = 5, R_A7 = 11 };

void fw_trap(uint32_t *regs) {
    uint32_t cause = csr_read(mcause);

    uint32_t hart = csr_read(mhartid);
    if (cause == 0x80000003u) {                 /* another hart's SBI_IPI */
        MSIP(hart) = 0;
        csr_set(mip, MIP_SSIP);
        return;
    }
    if (cause == 0x80000007u) {                 /* machine timer */
        csr_clear(mie, MIE_MTIE);
        csr_set(mip, MIP_STIP);
        return;
    }
    if (cause == 0x8000000bu) {                 /* UART: a byte has arrived */
        uint32_t v = UART_RXDATA;
        if (!(v & UART_RX_EMPTY) && rx_head - rx_tail < RX_SIZE)
            rx_buf[rx_head++ % RX_SIZE] = (uint8_t)v;
        if (rx_head != rx_tail) csr_set(mip, MIP_SEIP);
        return;
    }
    if (cause == 9 && (csr_read(mstatus) & 0x1800u) == 0x0800u) {   /* ECALL from supervisor mode */
        csr_write(mepc, csr_read(mepc) + 4);
        switch (regs[R_A7]) {
        case SBI_SET_TIMER:
            /* High word first to all ones, so that no value in between
             * is in the past. */
            MTIMECMP_HI(hart) = 0xffffffffu;
            MTIMECMP_LO(hart) = regs[R_A0];
            MTIMECMP_HI(hart) = regs[R_A1];
            csr_clear(mip, MIP_STIP);
            csr_set(mie, MIE_MTIE);
            regs[R_A0] = 0;
            return;
        case SBI_PUTCHAR:
            uart_put(regs[R_A0]);
            regs[R_A0] = 0;
            return;
        case SBI_GETCHAR:
            if (rx_head == rx_tail) {
                regs[R_A0] = 0xffffffffu;
            } else {
                regs[R_A0] = rx_buf[rx_tail++ % RX_SIZE];
            }
            if (rx_head == rx_tail) csr_clear(mip, MIP_SEIP);
            return;
        case SBI_SHUTDOWN:
            shutdown();
        case SBI_HART_START:
            if (regs[R_A0] == 0 || regs[R_A0] >= FW_NHARTS || hart_entry[regs[R_A0]] || !regs[R_A1]) {
                regs[R_A0] = (uint32_t)-1;
            } else {
                hart_entry[regs[R_A0]] = regs[R_A1];
                regs[R_A0] = 0;
            }
            return;
        case SBI_IPI:
            /* (A hart the machine does not have is the kernel's mistake:
             * the write is a bus error, which stops the machine below.) */
            MSIP(regs[R_A0] % FW_NHARTS) = 1;
            regs[R_A0] = 0;
            return;
        default:
            regs[R_A0] = (uint32_t)-2;          /* not supported */
            return;
        }
    }
    /* Nothing else should arrive: a fault in the firmware itself, or an
     * exception that was not delegated. */
    fw_puts("\nFIRMWARE: unexpected trap, mcause=");
    fw_hex(cause);
    fw_puts(" mepc=");
    fw_hex(csr_read(mepc));
    fw_puts(" mtval=");
    fw_hex(csr_read(mtval));
    fw_puts("\n");
    shutdown();
}
