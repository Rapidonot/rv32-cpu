/* memtest.c - all of RAM that the program itself does not occupy: every
 * word gets a value that depends on its address, is read back, gets the
 * opposite, is read back, and is then written one byte at a time and read
 * back as a word. Between writing and reading lies the whole memory, so a
 * store that lands in a second place (an address bit ignored, a bank
 * selected wrongly) is seen as well as one that does not land at all.
 *
 * The top kilobyte, where the stack is, is left alone. The size comes from
 * the linker script, so the same source tests whatever RAM it is built
 * for. */
#include "soc.h"

extern char _end[], _stack_top[];

static uint32_t pattern(uint32_t *p) {
    uint32_t a = (uint32_t)(uintptr_t)p;
    return (a << 13) ^ (a >> 2) ^ (a * 0x9e3779b1u);
}

int main(void) {
    uint32_t *lo = (uint32_t *)(((uintptr_t)_end + 3) & ~(uintptr_t)3);
    uint32_t *hi = (uint32_t *)((uintptr_t)_stack_top - 1024);
    unsigned bad = 0;

    printf("memtest: %d words from %x\n", (int)(hi - lo), (uint32_t)(uintptr_t)lo);

    for (uint32_t *p = lo; p < hi; p++) *p = pattern(p);
    for (uint32_t *p = lo; p < hi; p++) if (*p != pattern(p)) bad++;
    printf("words: %d wrong\n", bad);

    bad = 0;
    for (uint32_t *p = lo; p < hi; p++) *p = ~pattern(p);
    for (uint32_t *p = lo; p < hi; p++) if (*p != ~pattern(p)) bad++;
    printf("opposite: %d wrong\n", bad);

    /* Byte by byte, highest byte first, so that each lane is written alone. */
    bad = 0;
    for (uint32_t *p = lo; p < hi; p++) {
        uint32_t v = pattern(p) ^ 0x00ff00ffu;
        volatile uint8_t *b = (volatile uint8_t *)p;
        b[3] = (uint8_t)(v >> 24);
        b[2] = (uint8_t)(v >> 16);
        b[1] = (uint8_t)(v >> 8);
        b[0] = (uint8_t)v;
    }
    for (uint32_t *p = lo; p < hi; p++) if (*p != (pattern(p) ^ 0x00ff00ffu)) bad++;
    printf("bytes: %d wrong\n", bad);
    return 0;
}
