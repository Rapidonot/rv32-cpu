/* hello.c - first program on the SoC: UART output, the M extension from C,
 * GPIO, and both interrupts the SoC can raise. Its output is compared with
 * expected.txt, so nothing here prints anything that depends on timing. */
#include "soc.h"

static volatile uint32_t timer_hits, soft_hits, fault_hits, last_cause;

void jump_to(uint32_t addr);                /* jump.S */
extern uint32_t jump_resume;

uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    (void)mtval;
    last_cause = mcause;
    if (mcause == 0x80000007u) {            /* machine timer */
        MTIMECMP_LO = 0xffffffffu;          /* never again */
        MTIMECMP_HI = 0xffffffffu;
        timer_hits++;
        return mepc;
    }
    if (mcause == 0x80000003u) {            /* machine software */
        MSIP = 0;
        soft_hits++;
        return mepc;
    }
    if (mcause == 5) {                      /* load access fault: skip the load */
        fault_hits++;
        /* A compressed instruction is two bytes long: its low bits are not 11. */
        return mepc + ((*(const volatile uint16_t *)mepc & 3) == 3 ? 4 : 2);
    }
    if (mcause == 1) {                      /* instruction access fault: back to jump_to's caller */
        fault_hits++;
        return jump_resume;
    }
    printf("\n[unexpected trap mcause=%08x mepc=%08x]\n", mcause, mepc);
    exit(254);
}

int main(void) {
    volatile int32_t a = 123456, b = -789;

    puts("Hello, world!");
    printf("misa = %08x\n", read_csr(misa));
    printf("%d * %d = %d\n", a, b, a * b);
    printf("%d / %d = %d remainder %d\n", a, b, a / b, a % b);
    printf("padding: [%5d] [%05d] [%x] [%08x] [%s] [%c] [%u]\n", 42, -42, 0xbeef, 0xbeef, "str", 'c', 4000000000u);

    GPIO_OUT = 0x2a;
    printf("leds = %02x, buttons = %x\n", GPIO_OUT, GPIO_IN);

    set_csr(mie, MIE_MTIE | MIE_MSIE);
    set_csr(mstatus, MSTATUS_MIE);

    MTIMECMP_HI = 0;                        /* 500 cycles from now */
    MTIMECMP_LO = MTIME_LO + 500;
    while (!timer_hits)
        ;
    printf("timer interrupt: mcause = %08x, taken %u time(s)\n", last_cause, timer_hits);

    MSIP = 1;
    while (!soft_hits)
        ;
    printf("software interrupt: mcause = %08x, taken %u time(s)\n", last_cause, soft_hits);

    volatile uint32_t v = REG32(0x40000000);    /* nothing there */
    (void)v;
    printf("load from an unmapped address: mcause = %u, taken %u time(s)\n", last_cause, fault_hits);

    jump_to(0x80000000u + 0x00100000u);         /* beyond the end of RAM */
    printf("jump to an unmapped address: mcause = %u, taken %u time(s)\n", last_cause, fault_hits);

    /* The addresses around the boot ROM that the board's SoC has at
     * 0x00010000 (1 KiB): nothing may answer a fetch there, with or without
     * the ROM. (The ROM itself would run the bootloader.) */
    jump_to(0x0000fffcu);
    jump_to(0x00010400u);
    jump_to(0x00020000u);
    jump_to(0x00000000u);
    printf("jumps around the boot ROM: mcause = %u, taken %u time(s)\n", last_cause, fault_hits);

    GPIO_OUT = 0x15;
    return 0;
}
