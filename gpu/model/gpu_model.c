/* gpu_model.c - the reference model of the GPU. See gpu_model.h. */
#include "gpu_model.h"

/* Ordered dither, 4 x 4: a shade's fraction (sixteenths) rounds up where it
 * is greater than the entry for the pixel. */
static const uint8_t bayer[4][4] = {
    { 0,  8,  2, 10},
    {12,  4, 14,  6},
    { 3, 11,  1,  9},
    {15,  7, 13,  5},
};

static int fetch(gpu_model *g, uint32_t *w)
{
    if (g->read(g->ctx, g->pc, w))
        return 1;
    g->pc += 4;
    return 0;
}

/* The byte at a byte address, through the word that holds it. */
static int read_byte(gpu_model *g, uint32_t addr, uint32_t *b)
{
    uint32_t w;
    if (g->read(g->ctx, addr & ~3u, &w))
        return 1;
    *b = (w >> (8 * (addr & 3))) & 0xff;
    return 0;
}

static void put(gpu_model *g, uint32_t x, uint32_t y, uint32_t c)
{
    g->fb[y * GPU_W + x] = c & 15;
    g->count++;
}

static void fill(gpu_model *g, const uint32_t *w)
{
    uint32_t x0 = w[1] & 0xffff, y0 = w[1] >> 16;
    uint32_t x1 = w[2] & 0xffff, y1 = w[2] >> 16;
    if (x1 > GPU_W - 1) x1 = GPU_W - 1;
    if (y1 > GPU_H - 1) y1 = GPU_H - 1;
    if (x0 > x1 || y0 > y1)
        return;
    for (uint32_t y = y0; y <= y1; y++)
        for (uint32_t x = x0; x <= x1; x++) {
            if (w[0] & GPU_F_COLOUR) put(g, x, y, w[3]);
            if (w[0] & GPU_F_DEPTH)  g->zb[y * GPU_W + x] = w[3] >> 16;
        }
}

/* Framebuffer to framebuffer. The order is chosen so that overlapping
 * rectangles copy correctly (as memmove): backwards if the destination
 * comes after the source in reading order. A pixel whose source or
 * destination is off the screen is left out. */
static void copy(gpu_model *g, const uint32_t *w)
{
    uint32_t sx = w[1] & 0xffff, sy = w[1] >> 16;
    uint32_t dx = w[2] & 0xffff, dy = w[2] >> 16;
    uint32_t cw = w[3] & 0x3ff, ch = (w[3] >> 16) & 0x3ff;
    uint32_t key = (w[0] >> 16) & 15;
    int back = dy > sy || (dy == sy && dx > sx);
    for (uint32_t i = 0; i < ch; i++) {
        uint32_t r = back ? ch - 1 - i : i;
        for (uint32_t j = 0; j < cw; j++) {
            uint32_t c = back ? cw - 1 - j : j;
            if (sx + c >= GPU_W || sy + r >= GPU_H || dx + c >= GPU_W || dy + r >= GPU_H)
                continue;
            uint32_t p = g->fb[(sy + r) * GPU_W + sx + c];
            if ((w[0] & GPU_F_KEY) && p == key)
                continue;
            put(g, dx + c, dy + r, p);
        }
    }
}

/* Memory to framebuffer: one byte a pixel, row after row without padding.
 * Bytes of pixels that fall off the screen are not read. */
static int blit(gpu_model *g, const uint32_t *w)
{
    uint32_t dx = w[2] & 0xffff, dy = w[2] >> 16;
    uint32_t cw = w[3] & 0x3ff, ch = (w[3] >> 16) & 0x3ff;
    uint32_t key = (w[0] >> 16) & 15;
    uint32_t i = 0;
    for (uint32_t r = 0; r < ch; r++)
        for (uint32_t c = 0; c < cw; c++, i++) {
            uint32_t b;
            if (dx + c >= GPU_W || dy + r >= GPU_H)
                continue;
            if (read_byte(g, w[1] + i, &b))
                return 1;
            if ((w[0] & GPU_F_KEY) && (b & 15) == key)
                continue;
            put(g, dx + c, dy + r, b);
        }
    return 0;
}

/* A triangle, already set up by whoever wrote the list: a bounding box,
 * three edge functions and four interpolated quantities, each as its value
 * at the box's first pixel and its steps to the right and down. A pixel is
 * inside where none of the edge functions is negative. */
static int tri(gpu_model *g, const uint32_t *w)
{
    uint32_t f = w[0];
    uint32_t x0 = w[1] & 0xffff, y0 = w[1] >> 16;
    uint32_t x1 = w[2] & 0xffff, y1 = w[2] >> 16;
    uint32_t row[7], cur[7];    /* e0 e1 e2 z s u v */
    uint32_t lw = w[25] & 15, lh = (w[25] >> 4) & 15;
    if (x1 > GPU_W - 1) x1 = GPU_W - 1;
    if (y1 > GPU_H - 1) y1 = GPU_H - 1;
    if (x0 > x1 || y0 > y1)
        return 0;
    for (int k = 0; k < 7; k++)
        row[k] = w[3 + 3 * k];
    for (uint32_t y = y0; y <= y1; y++) {
        for (int k = 0; k < 7; k++)
            cur[k] = row[k];
        for (uint32_t x = x0; x <= x1; x++) {
            if (!((cur[0] | cur[1] | cur[2]) >> 31)) {
                uint32_t idx = y * GPU_W + x;
                uint32_t z = cur[3] >> 16;
                uint32_t level = (cur[4] >> 20) & 15, frac = (cur[4] >> 16) & 15;
                uint32_t c = (f >> 16) & 15;
                int draw = !(f & GPU_T_ZTEST) || z < g->zb[idx];
                if ((f & GPU_T_DITHER) && frac > bayer[y & 3][x & 3] && level != 15)
                    level++;
                if (f & GPU_T_GOURAUD)
                    c = level;
                if (draw && (f & GPU_T_TEX)) {
                    uint32_t tu = (cur[5] >> 16) & ((1u << lw) - 1);
                    uint32_t tv = (cur[6] >> 16) & ((1u << lh) - 1);
                    uint32_t b;
                    if (read_byte(g, w[24] + (tv << lw) + tu, &b))
                        return 1;
                    b &= 15;
                    if ((f & GPU_T_KEY) && b == ((f >> 20) & 15))
                        draw = 0;
                    c = b;
                    if (f & GPU_T_GOURAUD)
                        c = b + level > 15 ? 15 : b + level;
                }
                if (draw) {
                    put(g, x, y, c);
                    if (f & GPU_T_ZWRITE)
                        g->zb[idx] = z;
                }
            }
            for (int k = 0; k < 7; k++)
                cur[k] += w[4 + 3 * k];
        }
        for (int k = 0; k < 7; k++)
            row[k] += w[5 + 3 * k];
    }
    return 0;
}

void gpu_model_run(gpu_model *g)
{
    static const int words[5] = {1, 4, 4, 4, 26};
    uint32_t w[26];

    g->pc = g->list & ~3u;
    g->count = 0;
    g->ctrl = 0;
    for (;;) {
        int err = fetch(g, &w[0]);
        uint32_t op = w[0] & 0xff;
        if (!err && op > GPU_TRI)
            err = 1;
        for (int i = 1; !err && i < words[op]; i++)
            err = fetch(g, &w[i]);
        if (!err)
            switch (op) {
            case GPU_END:  return;
            case GPU_FILL: fill(g, w); break;
            case GPU_COPY: copy(g, w); break;
            case GPU_BLIT: err = blit(g, w); break;
            case GPU_TRI:  err = tri(g, w); break;
            }
        if (err) {
            g->ctrl = GPU_ERROR;
            return;
        }
    }
}
