/* plat.h - what the demo needs from whatever it runs on: the SoC
 * (plat_soc.c) or, to check the simulation's frames against an independent
 * build, a computer (host/plat_host.c). */
#ifndef PLAT_H
#define PLAT_H

#include <stdint.h>

#define W 160
#define H 120

void plat_palette(int index, unsigned rgb444);
void plat_pixel(int index, int colour);         /* index = y * W + x, straight to the screen */
void plat_blit(const uint8_t *pixels);          /* W * H pixels, between two frames */
void plat_present(void);                        /* the picture is complete: let it be seen */
void plat_puts(const char *s);                  /* a line of text on the serial port */

#endif
