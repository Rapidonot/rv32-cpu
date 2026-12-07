/* plat_soc.c - the demo's platform functions on the SoC. */
#include "plat.h"
#include "video.h"

void plat_palette(int index, unsigned rgb444) { VIDEO_PALETTE(index) = rgb444; }

void plat_pixel(int index, int colour) { VIDEO_PIXEL(index) = (uint32_t)colour; }

/* Copy a whole picture without a tear: start when the beam leaves the
 * picture. The copy needs about a quarter of a frame and the beam does not
 * come back to the top line for 45 line times, so the copy stays ahead of
 * the beam all the way down. */
void plat_blit(const uint8_t *pixels) {
    while (VIDEO_STATUS & 1) ;
    while (!(VIDEO_STATUS & 1)) ;
    for (int i = 0; i < W * H; i++)
        VIDEO_PIXEL(i) = pixels[i];
}

/* A form feed on the serial port says "this picture is complete" to whoever
 * listens (the simulation testbench then saves the next frame the video
 * output carries; a terminal ignores it). Then leave the picture alone for
 * one whole frame: until the frame counter has moved twice. */
void plat_present(void) {
    putchar('\f');
    while (UART_TXDATA & 0x80000000u) ;
    uint32_t f = VIDEO_FRAME;
    while (VIDEO_FRAME - f < 2) ;
}

void plat_puts(const char *s) { puts(s); }
