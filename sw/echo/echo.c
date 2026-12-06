/* echo.c - UART input. The testbench types a line each time it sees the
 * prompt '>' (sw/echo/uart_in.txt; tb/tb_soc.v). The first line is read by
 * polling; one of its characters (a 'Z') is sent with a broken stop bit and
 * must not arrive. The second line comes through the receive interrupt, and
 * the third arrives faster than the program reads, to show the overrun flag. */
#include "soc.h"

static char line[64];
static volatile int len, complete;
static volatile uint32_t irq_cause;

uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    if (mcause == 0x8000000bu) {                /* machine external: the UART */
        uint32_t v = UART_RXDATA;               /* reading removes the request */
        irq_cause = mcause;
        if (!(v & UART_RX_EMPTY)) {
            char c = (char)v;
            if (c == '\n') complete = 1;
            else if (len < 63) line[len++] = c;
        }
        return mepc;
    }
    printf("\n[unexpected trap mcause=%08x mepc=%08x mtval=%08x]\n", mcause, mepc, mtval);
    exit(254);
}

int main(void) {
    uint32_t v, start;

    puts("polling:");
    putchar('>');
    for (len = 0;;) {
        v = UART_RXDATA;
        if (v & UART_RX_EMPTY) continue;
        if ((char)v == '\n') break;
        if (len < 63) line[len++] = (char)v;
    }
    line[len] = 0;
    printf("got \"%s\"\n", line);

    puts("interrupts:");
    len = 0;
    UART_CTRL = 1;
    set_csr(mie, MIE_MEIE);
    set_csr(mstatus, MSTATUS_MIE);
    putchar('>');
    while (!complete)
        ;
    UART_CTRL = 0;
    line[len] = 0;
    printf("got \"%s\", mcause %08x\n", line, irq_cause);

    puts("overrun:");
    putchar('>');
    start = MTIME_LO;                           /* seven characters take 280 cycles */
    while (MTIME_LO - start < 1000)
        ;
    v = UART_RXDATA;
    printf("first byte '%c', empty %u, overrun %u\n", (char)v, v >> 31, (v >> 30) & 1);
    v = UART_RXDATA;
    printf("after that: empty %u, overrun %u\n", v >> 31, (v >> 30) & 1);
    return 0;
}
