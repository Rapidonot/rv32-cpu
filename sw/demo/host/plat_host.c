/* plat_host.c - the demo's platform functions on a computer: a model of the
 * framebuffer and palette that writes every presented picture to
 * <dir>/host_NNNN.ppm (argv[1], default "."), W x H pixels. scripts/demo.py
 * compares these with the frames captured from the simulated video output. */
#include <stdio.h>
#include <stdlib.h>
#include "../plat.h"

static unsigned palette[16];
static uint8_t  screen[W * H];
static int      frames;
static const char *dir = ".";

void plat_palette(int index, unsigned rgb444) { palette[index & 15] = rgb444 & 0xfff; }
void plat_pixel(int index, int colour) { screen[index] = (uint8_t)(colour & 15); }
void plat_blit(const uint8_t *pixels) {
    for (int i = 0; i < W * H; i++) screen[i] = pixels[i] & 15;
}

void plat_present(void) {
    char name[512];
    snprintf(name, sizeof name, "%s/host_%04d.ppm", dir, frames++);
    FILE *f = fopen(name, "wb");
    if (!f) { perror(name); exit(1); }
    fprintf(f, "P6\n%d %d\n255\n", W, H);
    for (int i = 0; i < W * H; i++) {
        unsigned c = palette[screen[i]];
        /* 4 bits to 8 by repeating them, as the hardware does. */
        fputc((int)(((c >> 8) & 15) * 17), f);
        fputc((int)(((c >> 4) & 15) * 17), f);
        fputc((int)((c & 15) * 17), f);
    }
    fclose(f);
    putchar('\f');
}

void plat_puts(const char *s) { puts(s); }

int demo_main(void);
int main(int argc, char **argv) {
    if (argc > 1) dir = argv[1];
    return demo_main();
}
