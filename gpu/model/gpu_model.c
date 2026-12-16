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
/* persp (TRI_PERSP only): an eighth quantity, q = 1/w as 8.24 (words 26
 * to 28), and u and v are u/w and v/w: a pixel's texel is their quotient
 * by q (as 16.16, its low 8 bits dropped), rounded down; a q under 1/65536
 * is taken as that. */
static int64_t floordiv(int64_t a, int64_t b);
static int tri(gpu_model *g, const uint32_t *w, int persp)
{
    uint32_t f = w[0];
    uint32_t x0 = w[1] & 0xffff, y0 = w[1] >> 16;
    uint32_t x1 = w[2] & 0xffff, y1 = w[2] >> 16;
    uint32_t row[8], cur[8];    /* e0 e1 e2 z s u v q */
    int n = persp ? 8 : 7;
    uint32_t lw = w[25] & 15, lh = (w[25] >> 4) & 15;
    if (x1 > GPU_W - 1) x1 = GPU_W - 1;
    if (y1 > GPU_H - 1) y1 = GPU_H - 1;
    if (x0 > x1 || y0 > y1)
        return 0;
    for (int k = 0; k < n; k++)
        row[k] = w[(k < 7 ? 3 : 5) + 3 * k];        /* q's words come after the texture's two */
    for (uint32_t y = y0; y <= y1; y++) {
        for (int k = 0; k < n; k++)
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
                    uint32_t tu = cur[5] >> 16, tv = cur[6] >> 16;
                    if (persp) {
                        int32_t q = (int32_t)cur[7] >> 8;       /* the plane has 8 bits more: below */
                        if (q < 1)
                            q = 1;
                        tu = (uint32_t)floordiv((int32_t)cur[5], q);
                        tv = (uint32_t)floordiv((int32_t)cur[6], q);
                    }
                    tu &= (1u << lw) - 1;
                    tv &= (1u << lh) - 1;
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
            for (int k = 0; k < n; k++)
                cur[k] += w[(k < 7 ? 4 : 6) + 3 * k];
        }
        for (int k = 0; k < n; k++)
            row[k] += w[(k < 7 ? 5 : 7) + 3 * k];
    }
    return 0;
}

/* Division rounding down. */
static int64_t floordiv(int64_t a, int64_t b)
{
    int64_t q = a / b;
    if ((a % b != 0) && ((a < 0) != (b < 0)))
        q--;
    return q;
}

/* TRI_VERTS (GPU v2): the triangle's set-up, which G1 left to the program
 * (gpu_tri in gpu/driver/gpu_cmd.h; docs/GPU.md, "What the driver
 * computes"), done by the GPU. The command's 15 words:
 *
 *   0       as TRI's word 0 (the flags, the flat colour, the key colour)
 *   1 + 4i  corner i: x in bits 15:0 and y in bits 31:16, each a signed
 *           number of sixteenths of a pixel
 *   2 + 4i  its depth in bits 15:0, its shade in bits 23:16 (sixteenths
 *           of a colour number)
 *   3 + 4i  its u; 4 + 4i its v (texel column and row, 16.16)
 *   13, 14  as TRI's words 24 and 25 (the texture's address and size)
 *
 * The arithmetic is in 64 bits. It draws exactly what TRI draws with the 26 words below, and nothing if
 * the corners have no area or no pixel's centre can be inside: t is those
 * words, and the result is zero when there is nothing to draw.
 *
 * TRI_PERSP (persp; 18 words): each corner has a fifth word, q = 65536 / w
 * in its low 17 bits (0x10000 is a w of 1), and its u and v are u / w and
 * v / w (the texel coordinate times q, shifted right by 16: the driver's
 * gpu_tri_persp does it). q gets a plane as u and v do, in t[26] to t[28],
 * and the texture's two words are the command's last two as before. */
static int tri_setup(const uint32_t *w, uint32_t *t, int persp)
{
    int32_t  x[3], y[3];
    int64_t  q[5][3];
    int      o[3] = {0, 1, 2};
    int      cw = persp ? 5 : 4;        /* words a corner */
    for (int i = 0; i < 3; i++) {
        x[i] = (int16_t)(w[1 + cw * i] & 0xffff);
        y[i] = (int16_t)(w[1 + cw * i] >> 16);
        q[0][i] = (int64_t)(w[2 + cw * i] & 0xffff) << 16;
        q[1][i] = (int64_t)((w[2 + cw * i] >> 16) & 0xff) << 16;
        q[2][i] = (int32_t)w[3 + cw * i];
        q[3][i] = (int32_t)w[4 + cw * i];
        /* 8 bits more of fraction than u and v have: q changes little
         * from pixel to pixel, and steps rounded to 1/65536 would be 2% out
         * after 160 of them (found by gpu_persp_test.c: 0.6% of pixels more
         * than a quarter of a texel out). The pixel divides by q without them. */
        q[4][i] = persp ? (int64_t)(w[5 + cw * i] & 0x1ffff) << 8 : 0;
    }
    int64_t area = (int64_t)(x[1] - x[0]) * (y[2] - y[0]) - (int64_t)(y[1] - y[0]) * (x[2] - x[0]);
    if (area == 0)
        return 0;
    if (area < 0) {         /* the corners in the order that makes the area positive */
        o[1] = 2;
        o[2] = 1;
        area = -area;
    }
    int32_t minx = x[0], maxx = x[0], miny = y[0], maxy = y[0];
    for (int i = 1; i < 3; i++) {
        if (x[i] < minx) minx = x[i];
        if (x[i] > maxx) maxx = x[i];
        if (y[i] < miny) miny = y[i];
        if (y[i] > maxy) maxy = y[i];
    }
    /* The pixels whose centres (16 X + 8, 16 Y + 8) can be inside; the
     * divisions round down. */
    int32_t x0 = (int32_t)floordiv(minx + 7, 16), y0 = (int32_t)floordiv(miny + 7, 16);
    int32_t x1 = (int32_t)floordiv(maxx - 8, 16), y1 = (int32_t)floordiv(maxy - 8, 16);
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > GPU_W - 1) x1 = GPU_W - 1;
    if (y1 > GPU_H - 1) y1 = GPU_H - 1;
    if (x0 > x1 || y0 > y1)
        return 0;
    int64_t cx = 16 * x0 + 8, cy = 16 * y0 + 8;
    t[0] = (w[0] & ~0xffu) | GPU_TRI;
    t[1] = (uint32_t)x0 | (uint32_t)y0 << 16;
    t[2] = (uint32_t)x1 | (uint32_t)y1 << 16;
    for (int i = 0; i < 3; i++) {
        int a = o[i], b = o[(i + 1) % 3];
        int64_t ea = -(int64_t)(y[b] - y[a]), eb = x[b] - x[a];
        int64_t e = eb * (cy - y[a]) + ea * (cx - x[a]);
        /* A centre exactly on the edge is inside only for a left edge or
         * a horizontal top one. */
        if (!(ea > 0 || (ea == 0 && eb > 0)))
            e--;
        t[3 + 3 * i] = (uint32_t)e;
        t[4 + 3 * i] = (uint32_t)(16 * ea);
        t[5 + 3 * i] = (uint32_t)(16 * eb);
    }
    int a = o[0], b = o[1], c = o[2];
    for (int k = 0; k < (persp ? 5 : 4); k++) {
        int p = k < 4 ? 12 + 3 * k : 26;    /* where the plane's three words go */
        int64_t nx = (q[k][b] - q[k][a]) * (y[c] - y[a]) - (q[k][c] - q[k][a]) * (y[b] - y[a]);
        int64_t ny = (q[k][c] - q[k][a]) * (x[b] - x[a]) - (q[k][b] - q[k][a]) * (x[c] - x[a]);
        /* 64 bits, wrapping: with corners or texels far outside what the
         * driver allows (gpu_cmd.h) this sum can pass 64 bits, and the RTL
         * keeps the low 64 as this does. Nothing else here can. */
        int64_t num = (int64_t)((uint64_t)nx * (uint64_t)(cx - x[a]) + (uint64_t)ny * (uint64_t)(cy - y[a]));
        int64_t start = q[k][a] + floordiv(num, area);
        if (k < 2)
            start += 0x8000;    /* half a unit: docs/GPU.md */
        t[p] = (uint32_t)start;
        t[p + 1] = (uint32_t)floordiv(16 * nx, area);
        t[p + 2] = (uint32_t)floordiv(16 * ny, area);
    }
    t[24] = w[1 + 3 * cw];
    t[25] = w[2 + 3 * cw];
    return 1;
}

void gpu_model_run(gpu_model *g)
{
    static const int words[7] = {1, 4, 4, 4, 26, 15, 18};
    uint32_t w[26], t[29];

    g->pc = g->list & ~3u;
    g->count = 0;
    g->ctrl = 0;
    for (;;) {
        int err = fetch(g, &w[0]);
        uint32_t op = w[0] & 0xff;
        if (!err && op > (g->v2 >= 2 ? GPU_TRI_PERSP : g->v2 ? GPU_TRI_VERTS : GPU_TRI))
            err = 1;
        for (int i = 1; !err && i < words[op]; i++)
            err = fetch(g, &w[i]);
        if (!err)
            switch (op) {
            case GPU_END:  return;
            case GPU_FILL: fill(g, w); break;
            case GPU_COPY: copy(g, w); break;
            case GPU_BLIT: err = blit(g, w); break;
            case GPU_TRI:  err = tri(g, w, 0); break;
            case GPU_TRI_VERTS:
            case GPU_TRI_PERSP: {
                int draws = tri_setup(w, t, op == GPU_TRI_PERSP);
                if (g->on_setup)
                    g->on_setup(g->ctx, draws ? t : 0, op == GPU_TRI_PERSP ? 29 : 26);
                err = draws ? tri(g, t, op == GPU_TRI_PERSP) : 0;
                break;
            }
            }
        if (err) {
            g->ctrl = GPU_ERROR;
            return;
        }
    }
}
