/* fbtest.c - the framebuffer as a program sees it. It draws a picture that
 * scripts/video.py can compute for itself (keep the two in step), shows it,
 * changes the palette and a few pixels and shows it again; on the way it
 * reads pixels and registers back and touches addresses that must fault. */
#include "video.h"

static volatile uint32_t faults;

uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    (void)mtval;
    if (mcause == 5 || mcause == 7) {       /* load or store access fault: skip it */
        faults++;
        return mepc + ((*(const volatile uint16_t *)mepc & 3) == 3 ? 4 : 2);
    }
    printf("unexpected trap, mcause %x\n", mcause);
    exit(1);
}

static void show(void) {
    putchar('\f');                          /* "picture complete", see sw/demo/plat_soc.c */
    while (UART_TXDATA & 0x80000000u) ;
    uint32_t f = VIDEO_FRAME;
    while (VIDEO_FRAME - f < 2) ;
}

/* The framebuffer's size comes from the hardware: the tests also run on a
 * much smaller one than the board's. */
static unsigned w, h;

static unsigned pattern(unsigned x, unsigned y) {
    if (x == 0 || y == 0 || x == w - 1 || y == h - 1)
        return 15;                          /* a frame around the picture */
    return (x + 3 * y + ((x * y) >> 5)) & 15;
}

int main(void) {
    w = VIDEO_SIZE & 0xffff;
    h = VIDEO_SIZE >> 16;

    /* Palette: entry i is colour 0x(i)(15-i)(i xor 5). */
    for (unsigned i = 0; i < 16; i++)
        VIDEO_PALETTE(i) = (i << 8) | ((15 - i) << 4) | (i ^ 5);

    for (unsigned y = 0; y < h; y++)
        for (unsigned x = 0; x < w; x++)
            VIDEO_PIXEL(y * w + x) = pattern(x, y);

    /* Read every pixel back. */
    unsigned wrong = 0;
    for (unsigned y = 0; y < h; y++)
        for (unsigned x = 0; x < w; x++)
            if (VIDEO_PIXEL(y * w + x) != pattern(x, y))
                wrong++;
    printf("read back: %d wrong\n", wrong);

    /* Only the low four bits of a pixel exist. */
    VIDEO_PIXEL(5 * w + 5) = 0xffffff07u;
    printf("pixel: %x\n", VIDEO_PIXEL(5 * w + 5));
    VIDEO_PIXEL(5 * w + 5) = pattern(5, 5);

    /* What must not exist: the pixel after the last, a register between
     * the registers and the palette, one after the palette. */
    uint32_t before = faults;
    (void)VIDEO_PIXEL(w * h);
    VIDEO_PIXEL(w * h) = 1;
    (void)REG32(0x2002000cu);
    (void)REG32(0x20020080u);
    (void)REG32(0x20100000u);
    printf("faults: %d\n", faults - before);
    printf("palette reads as %x\n", VIDEO_PALETTE(3));

    /* The frame counter moves, and the blanking flag is seen both ways. */
    uint32_t f0 = VIDEO_FRAME;
    while (VIDEO_STATUS & 1) ;
    while (!(VIDEO_STATUS & 1)) ;
    while (VIDEO_STATUS & 1) ;
    uint32_t f1 = VIDEO_FRAME;
    printf("frames passed: %s\n", (f1 - f0 == 1 || f1 - f0 == 2) ? "ok" : "wrong");

    show();

    /* Second picture: the palette reversed and a diagonal of colour 9. */
    for (unsigned i = 0; i < 16; i++)
        VIDEO_PALETTE(15 - i) = (i << 8) | ((15 - i) << 4) | (i ^ 5);
    for (unsigned i = 0; i < h; i++)
        VIDEO_PIXEL(i * w + i) = 9;
    show();

    puts("done");
    return 0;
}
