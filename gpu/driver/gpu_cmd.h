/* gpu_cmd.h - building command lists for the GPU (docs/GPU.md).
 *
 * For any C program: the operating system's driver, a demo on the bare
 * SoC, a test on the host. Nothing here touches the GPU's registers; it
 * only fills an array of words. Every function returns the number of words
 * it wrote (0 if the command draws nothing or the list is full), so a list
 * is built by adding up.
 *
 * Triangle setup lives here because the GPU has none: gpu_tri turns three
 * corners into the box, edge functions and planes of the TRI command.
 * scripts/gpu_test.py has the same arithmetic in Python, and 'make
 * gpu-test' requires the two to produce the same words.
 */
#ifndef GPU_CMD_H
#define GPU_CMD_H

#include <stdint.h>

#define GPU_SCREEN_W 160
#define GPU_SCREEN_H 120

#define GPU_CMD_END   0u
#define GPU_CMD_FILL  1u
#define GPU_CMD_COPY  2u
#define GPU_CMD_BLIT  3u
#define GPU_CMD_TRI   4u

#define GPU_FILL_COLOUR  (1u << 8)
#define GPU_FILL_DEPTH   (1u << 9)
#define GPU_KEY          (1u << 8)      /* COPY, BLIT */
#define GPU_TRI_GOURAUD  (1u << 8)
#define GPU_TRI_TEX      (1u << 9)
#define GPU_TRI_ZTEST    (1u << 10)
#define GPU_TRI_ZWRITE   (1u << 11)
#define GPU_TRI_DITHER   (1u << 12)
#define GPU_TRI_KEY      (1u << 13)

#define GPU_TRI_WORDS 26

/* GPU v2 (ROADMAP G2a): a triangle by its corners, set up by the GPU. */
#define GPU_CMD_TRI_VERTS 5u
#define GPU_TRI_VERTS_WORDS 15

typedef struct gpu_list {
    uint32_t *words;
    unsigned  n;        /* words used */
    unsigned  max;      /* words there are; keep one for gpu_end */
} gpu_list;

/* A corner of a triangle. */
typedef struct gpu_vertex {
    int32_t  x, y;      /* sixteenths of a pixel; keep within 500 pixels of the screen */
    uint32_t z;         /* depth, 0 (near) to 65535 */
    uint32_t shade;     /* sixteenths of a colour number, 0 to 255 */
    int32_t  u, v;      /* texel column and row, 16.16; keep within 2048 texels of 0 */
} gpu_vertex;

static inline uint32_t gpu_xy(unsigned x, unsigned y)
{
    return (x & 0xffffu) | (uint32_t)(y & 0xffffu) << 16;
}

static inline uint32_t *gpu_room(gpu_list *l, unsigned words)
{
    uint32_t *p = l->words + l->n;
    if (l->n + words > l->max)
        return 0;
    l->n += words;
    return p;
}

static inline unsigned gpu_end(gpu_list *l)
{
    uint32_t *p = gpu_room(l, 1);
    if (!p) return 0;
    p[0] = GPU_CMD_END;
    return 1;
}

/* flags: GPU_FILL_COLOUR, GPU_FILL_DEPTH. The far corner is inclusive. */
static inline unsigned gpu_fill(gpu_list *l, unsigned flags, unsigned x0, unsigned y0, unsigned x1, unsigned y1,
                                unsigned colour, unsigned depth)
{
    uint32_t *p = gpu_room(l, 4);
    if (!p) return 0;
    p[0] = GPU_CMD_FILL | flags;
    p[1] = gpu_xy(x0, y0);
    p[2] = gpu_xy(x1, y1);
    p[3] = (colour & 15u) | (uint32_t)(depth & 0xffffu) << 16;
    return 4;
}

/* key: a colour to leave out, or -1. */
static inline unsigned gpu_copy(gpu_list *l, unsigned sx, unsigned sy, unsigned dx, unsigned dy,
                                unsigned w, unsigned h, int key)
{
    uint32_t *p = gpu_room(l, 4);
    if (!p) return 0;
    p[0] = GPU_CMD_COPY | (key >= 0 ? GPU_KEY | (uint32_t)(key & 15) << 16 : 0);
    p[1] = gpu_xy(sx, sy);
    p[2] = gpu_xy(dx, dy);
    p[3] = (w & 0x3ffu) | (uint32_t)(h & 0x3ffu) << 16;
    return 4;
}

static inline unsigned gpu_blit(gpu_list *l, uint32_t addr, unsigned dx, unsigned dy, unsigned w, unsigned h, int key)
{
    uint32_t *p = gpu_room(l, 4);
    if (!p) return 0;
    p[0] = GPU_CMD_BLIT | (key >= 0 ? GPU_KEY | (uint32_t)(key & 15) << 16 : 0);
    p[1] = addr;
    p[2] = gpu_xy(dx, dy);
    p[3] = (w & 0x3ffu) | (uint32_t)(h & 0x3ffu) << 16;
    return 4;
}

/* Division rounding down, which C's does not do for negative numbers. */
static inline int64_t gpu_floordiv(int64_t a, int64_t b)
{
    int64_t q = a / b;
    if ((a % b != 0) && ((a < 0) != (b < 0)))
        q--;
    return q;
}

/* A triangle. flags: GPU_TRI_*; colour: the flat colour; key: the texture's
 * key colour; tex, lw, lh: the texture's address and log2 of its width and
 * height. Corners in either winding. Returns 0 for a triangle without area
 * or without a pixel centre on the screen. */
static inline unsigned gpu_tri(gpu_list *l, unsigned flags, const gpu_vertex *va, const gpu_vertex *vb,
                               const gpu_vertex *vc, unsigned colour, unsigned key,
                               uint32_t tex, unsigned lw, unsigned lh)
{
    const gpu_vertex *v[3] = {va, vb, vc};
    int64_t area = (int64_t)(vb->x - va->x) * (vc->y - va->y) - (int64_t)(vb->y - va->y) * (vc->x - va->x);
    int32_t minx, maxx, miny, maxy, x0, y0, x1, y1;
    int64_t cx, cy;
    uint32_t *p;

    if (area == 0)
        return 0;
    if (area < 0) {
        v[1] = vc;
        v[2] = vb;
        area = -area;
    }
    minx = maxx = v[0]->x;
    miny = maxy = v[0]->y;
    for (int i = 1; i < 3; i++) {
        if (v[i]->x < minx) minx = v[i]->x;
        if (v[i]->x > maxx) maxx = v[i]->x;
        if (v[i]->y < miny) miny = v[i]->y;
        if (v[i]->y > maxy) maxy = v[i]->y;
    }
    /* The pixels whose centres can be inside (>> of a negative number
     * rounds down with every compiler this project uses). */
    x0 = (minx + 7) >> 4;
    y0 = (miny + 7) >> 4;
    x1 = (maxx - 8) >> 4;
    y1 = (maxy - 8) >> 4;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > GPU_SCREEN_W - 1) x1 = GPU_SCREEN_W - 1;
    if (y1 > GPU_SCREEN_H - 1) y1 = GPU_SCREEN_H - 1;
    if (x0 > x1 || y0 > y1)
        return 0;
    p = gpu_room(l, GPU_TRI_WORDS);
    if (!p)
        return 0;
    cx = 16 * x0 + 8;
    cy = 16 * y0 + 8;
    p[0] = GPU_CMD_TRI | flags | (uint32_t)(colour & 15u) << 16 | (uint32_t)(key & 15u) << 20;
    p[1] = gpu_xy((unsigned)x0, (unsigned)y0);
    p[2] = gpu_xy((unsigned)x1, (unsigned)y1);
    for (int i = 0; i < 3; i++) {
        const gpu_vertex *a = v[i], *b = v[(i + 1) % 3];
        int64_t ea = -(int64_t)(b->y - a->y), eb = b->x - a->x;
        int64_t e = eb * (cy - a->y) + ea * (cx - a->x);
        /* Top-left rule: a centre exactly on the edge is inside only for a
         * left edge or a horizontal top one. */
        if (!(ea > 0 || (ea == 0 && eb > 0)))
            e--;
        p[3 + 3 * i] = (uint32_t)e;
        p[4 + 3 * i] = (uint32_t)(16 * ea);
        p[5 + 3 * i] = (uint32_t)(16 * eb);
    }
    for (int k = 0; k < 4; k++) {
        int64_t q[3];
        for (int i = 0; i < 3; i++)
            q[i] = k == 0 ? (int64_t)(v[i]->z & 0xffffu) << 16 :
                   k == 1 ? (int64_t)(v[i]->shade & 0xffu) << 16 :
                   k == 2 ? v[i]->u : v[i]->v;
        int64_t nx = (q[1] - q[0]) * (v[2]->y - v[0]->y) - (q[2] - q[0]) * (v[1]->y - v[0]->y);
        int64_t ny = (q[2] - q[0]) * (v[1]->x - v[0]->x) - (q[1] - q[0]) * (v[2]->x - v[0]->x);
        int64_t start = q[0] + gpu_floordiv(nx * (cx - v[0]->x) + ny * (cy - v[0]->y), area);
        if (k < 2)
            start += 0x8000;    /* half a unit: see docs/GPU.md */
        p[12 + 3 * k] = (uint32_t)start;
        p[13 + 3 * k] = (uint32_t)gpu_floordiv(16 * nx, area);
        p[14 + 3 * k] = (uint32_t)gpu_floordiv(16 * ny, area);
    }
    p[24] = tex;
    p[25] = (lw & 15u) | (lh & 15u) << 4;
    return GPU_TRI_WORDS;
}

/* The same triangle for a GPU with triangle setup (GPU v2): the corners
 * as they are, 15 words, and no arithmetic here. The GPU draws what
 * gpu_tri's command draws, and nothing where gpu_tri returns 0; this
 * always writes the command. Arguments as gpu_tri's. */
static inline unsigned gpu_tri_verts(gpu_list *l, unsigned flags, const gpu_vertex *va, const gpu_vertex *vb,
                                     const gpu_vertex *vc, unsigned colour, unsigned key,
                                     uint32_t tex, unsigned lw, unsigned lh)
{
    const gpu_vertex *v[3] = {va, vb, vc};
    uint32_t *p = gpu_room(l, GPU_TRI_VERTS_WORDS);
    if (!p)
        return 0;
    p[0] = GPU_CMD_TRI_VERTS | flags | (uint32_t)(colour & 15u) << 16 | (uint32_t)(key & 15u) << 20;
    for (int i = 0; i < 3; i++) {
        p[1 + 4 * i] = gpu_xy((unsigned)v[i]->x, (unsigned)v[i]->y);
        p[2 + 4 * i] = (v[i]->z & 0xffffu) | (v[i]->shade & 0xffu) << 16;
        p[3 + 4 * i] = (uint32_t)v[i]->u;
        p[4 + 4 * i] = (uint32_t)v[i]->v;
    }
    p[13] = tex;
    p[14] = (lw & 15u) | (lh & 15u) << 4;
    return GPU_TRI_VERTS_WORDS;
}

/* GPU v2, step 2 (TRI_PERSP; gpu/rtl/gpu2.v and the model with v2 = 2): the same with a
 * perspective-correct texture. q[i] is 65536 / w at corner i (0x10000 for
 * a w of 1; at most 0x1ffff); the corners' u and v are texels as before,
 * and are multiplied by q here. */
#define GPU_CMD_TRI_PERSP 6u
#define GPU_TRI_PERSP_WORDS 18
static inline unsigned gpu_tri_persp(gpu_list *l, unsigned flags, const gpu_vertex *va, const gpu_vertex *vb,
                                     const gpu_vertex *vc, const uint32_t *q, unsigned colour, unsigned key,
                                     uint32_t tex, unsigned lw, unsigned lh)
{
    const gpu_vertex *v[3] = {va, vb, vc};
    uint32_t *p = gpu_room(l, GPU_TRI_PERSP_WORDS);
    if (!p)
        return 0;
    p[0] = GPU_CMD_TRI_PERSP | flags | (uint32_t)(colour & 15u) << 16 | (uint32_t)(key & 15u) << 20;
    for (int i = 0; i < 3; i++) {
        uint32_t qi = q[i] & 0x1ffffu;
        p[1 + 5 * i] = gpu_xy((unsigned)v[i]->x, (unsigned)v[i]->y);
        p[2 + 5 * i] = (v[i]->z & 0xffffu) | (v[i]->shade & 0xffu) << 16;
        p[3 + 5 * i] = (uint32_t)gpu_floordiv((int64_t)v[i]->u * qi, 65536);
        p[4 + 5 * i] = (uint32_t)gpu_floordiv((int64_t)v[i]->v * qi, 65536);
        p[5 + 5 * i] = qi;
    }
    p[16] = tex;
    p[17] = (lw & 15u) | (lh & 15u) << 4;
    return GPU_TRI_PERSP_WORDS;
}

#endif
