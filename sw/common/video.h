/* video.h - the SoC's framebuffer (soc/soc_video.v, docs/SOC.md).
 *
 * Pixels of four bits, one pixel per word, shown through a palette of
 * sixteen colours of twelve bits (0xRGB). The size is in VIDEO_SIZE: 160 x
 * 120 on the board. */
#ifndef SOC_VIDEO_H
#define SOC_VIDEO_H

#include "soc.h"

#define VIDEO_PIXEL(i)   REG32(0x20000000u + 4u * (uint32_t)(i))   /* i = y * width + x */
#define VIDEO_FRAME      REG32(0x20020000u)     /* frames shown so far */
#define VIDEO_STATUS     REG32(0x20020004u)     /* bit 0: vertical blanking */
#define VIDEO_SIZE       REG32(0x20020008u)     /* width | height << 16 */
#define VIDEO_PALETTE(i) REG32(0x20020040u + 4u * (uint32_t)(i))   /* write only */

#endif
