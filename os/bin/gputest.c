/* gputest - the GPU from a program (the system call gpu), for the tests.
 *
 *   gputest draw    take the screen from the console, set a palette, and
 *                   have the GPU draw: fills, pictures from this program's
 *                   memory (one across several pages, one wider than the
 *                   screen, one with a key colour), triangles with depth,
 *                   shading and a texture, a copy, and a list too long
 *                   for one of the kernel's pages. What can be computed
 *                   here is read back from the screen and compared. Then
 *                   "this picture is complete" (form feed) and a key.
 *   gputest refuse  lists the kernel must not pass on: addresses that are
 *                   not this program's, commands that do not exist or are
 *                   cut off. Each must fail and leave the screen alone.
 *   gputest v2      GPU v2's triangles by their corners (TRI_VERTS and
 *                   TRI_PERSP; docs/GPU.md): the same scene by TRI, by
 *                   TRI_VERTS and by TRI_PERSP with a w of 1 must be the
 *                   same picture, pixel for pixel (257 small triangles
 *                   among them: more words than one of the kernel's pages
 *                   holds); textures whose texels are computed here; then
 *                   a floor in perspective with corners off the screen,
 *                   form feed and a key.
 *   gputest refuse2 lists with those commands that the kernel must not
 *                   pass on.
 *                   On a machine whose GPU is G1 both say so in one line
 *                   (the kernel answers -2 and draws nothing of the list).
 *   gputest         whether there is a GPU
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "gpu_cmd.h"

#define W 160
#define H 120
#define KERNEL 0x80004000u          /* the kernel's image is here */

static volatile unsigned *pix;
static uint32_t words[8192];
static uint8_t  tex[4096] __attribute__((aligned(4096)));   /* 64 x 64, in one page */
static uint8_t  tex2[4096] __attribute__((aligned(4096)));  /* 32 x 32 from its byte 2055 */
#define TEX2 (tex2 + 2055)

static int key(void) {
    char c;
    return read(0, &c, 1) == 1 ? c : -1;
}

/* A value for pixel (x, y) of picture n: never 0, so that 0 can be a key. */
static unsigned dot(unsigned n, unsigned x, unsigned y) { return 1 + (x * 7 + y * 3 + (x * y >> 3) + n * 5) % 15; }

static unsigned screen_sum(void) {
    unsigned s = 0;
    for (unsigned i = 0; i < W * H; i++) s = s * 31 + (pix[i] & 15);
    return s;
}

static int draw(void) {
    gpu_list l = { words, 0, 2048 };
    int bad = 0;

    /* 1. The screen and the depth buffer; a frame. */
    gpu_fill(&l, GPU_FILL_COLOUR | GPU_FILL_DEPTH, 0, 0, W - 1, H - 1, 1, 0xffff);
    gpu_fill(&l, GPU_FILL_COLOUR, 2, 2, W - 3, H - 3, 0, 0);
    gpu_end(&l);
    printf("clear: %d pixels\n", gpu(words, l.n));

    /* 2. A picture of 100 x 50 from the heap, starting 5 bytes before a
     * page ends: whole rows from three pages, and rows cut in two. */
    char *heap = malloc(6 * 4096);
    if (!heap) return 1;
    /* Touched last page first, so that the kernel hands the pages out in
     * that order: neighbours here are not neighbours in physical memory. */
    for (int i = 6 * 4096 - 1; i >= 0; i -= 4096) heap[i] = 0;
    uint8_t *a = (uint8_t *)((((uint32_t)heap + 4095) & ~4095u) + 4091);
    for (unsigned y = 0; y < 50; y++)
        for (unsigned x = 0; x < 100; x++) a[y * 100 + x] = (uint8_t)(0xa0 | dot(0, x, y));
    l.n = 0;
    gpu_blit(&l, (uint32_t)a, 4, 4, 100, 50, -1);
    printf("picture: %d pixels", gpu(words, l.n));          /* no END: the list's length ends it */
    for (unsigned y = 0; y < 50; y++)
        for (unsigned x = 0; x < 100; x++) bad += (pix[(4 + y) * W + 4 + x] & 15) != dot(0, x, y);
    printf(", %d wrong\n", bad);

    /* 3. A picture of 300 x 20 of which 50 columns are on the screen, and
     * 30 rows of one of 20 x 40 at the bottom; the rest is never read,
     * and need not be there: the second picture's end is past the break. */
    uint8_t *b = a + 5000;
    for (unsigned i = 0; i < 6000; i++) b[i] = (uint8_t)dot(1, i % 300, i / 300);
    uint8_t *c = (uint8_t *)sbrk(0) - 20 * 30;
    uint8_t keep[600];
    memcpy(keep, c, 600);
    for (unsigned i = 0; i < 600; i++) c[i] = (uint8_t)dot(2, i % 20, i / 20);
    l.n = 0;
    gpu_blit(&l, (uint32_t)b, 110, 4, 300, 20, -1);
    gpu_blit(&l, (uint32_t)c, 112, 90, 20, 40, -1);
    gpu_end(&l);
    words[l.n] = 5;                                         /* after END: not looked at */
    printf("off the edge: %d pixels", gpu(words, l.n + 1));
    bad = 0;
    for (unsigned y = 0; y < 20; y++)
        for (unsigned x = 0; x < 50; x++) bad += (pix[(4 + y) * W + 110 + x] & 15) != dot(1, x, y);
    for (unsigned y = 0; y < 30; y++)
        for (unsigned x = 0; x < 20; x++) bad += (pix[(90 + y) * W + 112 + x] & 15) != dot(2, x, y);
    printf(", %d wrong\n", bad);
    memcpy(c, keep, 600);

    /* 4. With a key: a picture from read-only memory, its spaces left out;
     * and a copy of it that a page boundary cuts in its third row. */
    static const uint8_t arrow[7 * 8] = {
        0,0,0,15,0,0,0,  0,0,15,15,15,0,0,  0,15,15,15,15,15,0,  15,15,15,15,15,15,15,
        0,0,15,15,15,0,0,  0,0,15,15,15,0,0,  0,0,15,15,15,0,0,  0,0,15,15,15,0,0,
    };
    l.n = 0;
    uint8_t *cut = (uint8_t *)((((uint32_t)heap + 4095) & ~4095u) + 4 * 4096 - 17);
    memcpy(cut, arrow, sizeof arrow);
    for (unsigned i = 0; i < 6; i++) gpu_blit(&l, (uint32_t)(i & 1 ? cut : arrow), 8 + 16 * i, 8 + 2 * i, 7, 8, 0);
    gpu_end(&l);
    printf("arrows: %d pixels", gpu(words, l.n));
    bad = 0;
    for (unsigned i = 0; i < 2; i++)
        for (unsigned y = 0; y < 8; y++)
            for (unsigned x = 0; x < 7; x++)
                bad += (pix[(8 + 2 * i + y) * W + 8 + 16 * i + x] & 15) !=
                       (arrow[y * 7 + x] ? 15 : dot(0, 4 + 16 * i + x, 4 + 2 * i + y));
    printf(", %d wrong\n", bad);

    /* 5. Triangles: two shaded ones that pass through each other, and a
     * textured one whose texels are the pixels' own coordinates. */
    for (unsigned y = 0; y < 64; y++)
        for (unsigned x = 0; x < 64; x++) tex[y * 64 + x] = (uint8_t)dot(3, x, y);
    gpu_vertex p0 = { 16 * 10, 16 * 60, 10000, 16, 0, 0 }, p1 = { 16 * 100, 16 * 64, 50000, 240, 0, 0 },
               p2 = { 16 * 40, 16 * 112, 10000, 120, 0, 0 };
    gpu_vertex q0 = { 16 * 20, 16 * 110, 60000, 250, 0, 0 }, q1 = { 16 * 90, 16 * 58, 5000, 30, 0, 0 },
               q2 = { 16 * 100, 16 * 105, 30000, 140, 0, 0 };
    gpu_vertex t0 = { 16 * 96, 16 * 30, 100, 0, 0, 0 }, t1 = { 16 * 156, 16 * 30, 100, 0, 60 << 16, 0 },
               t2 = { 16 * 96, 16 * 90, 100, 0, 0, 60 << 16 };
    unsigned shaded = GPU_TRI_GOURAUD | GPU_TRI_DITHER | GPU_TRI_ZTEST | GPU_TRI_ZWRITE;
    l.n = 0;
    gpu_tri(&l, shaded, &p0, &p1, &p2, 0, 0, 0xdeadbeef, 0, 0);    /* no texture: the address is nothing */
    gpu_tri(&l, shaded, &q0, &q1, &q2, 0, 0, KERNEL, 15, 15);
    gpu_tri(&l, GPU_TRI_TEX | GPU_TRI_ZTEST, &t0, &t1, &t2, 0, 0, (uint32_t)tex, 6, 6);
    gpu_end(&l);
    printf("triangles: %d pixels", gpu(words, l.n));
    bad = 0;
    for (unsigned y = 0; y < 60; y++)
        for (unsigned x = 0; x + y < 59; x++) bad += (pix[(30 + y) * W + 96 + x] & 15) != dot(3, x, y);
    printf(", %d texels wrong\n", bad);

    /* 6. A copy within the screen, and 400 fills: more words than one of
     * the kernel's pages holds. */
    l.n = 0;
    gpu_copy(&l, 96, 30, 126, 60, 30, 30, -1);
    for (unsigned i = 0; i < 400; i++)
        gpu_fill(&l, GPU_FILL_COLOUR, 4 + 2 * (i % 50), 100 + 2 * (i / 50), 4 + 2 * (i % 50), 100 + 2 * (i / 50),
                 1 + i % 15, 0);
    gpu_end(&l);
    printf("copy and %u words: %d pixels", l.n, gpu(words, l.n));
    bad = 0;
    for (unsigned y = 0; y < 30; y++)
        for (unsigned x = 0; x < 30; x++) bad += (pix[(60 + y) * W + 126 + x] & 15) != (pix[(30 + y) * W + 96 + x] & 15);
    for (unsigned i = 0; i < 400; i++) bad += (pix[(100 + 2 * (i / 50)) * W + 4 + 2 * (i % 50)] & 15) != 1 + i % 15;
    printf(", %d wrong\n", bad);

    /* 7. Twelve whole screens in one list: longer than a time slice. */
    l.n = 0;
    for (unsigned i = 0; i < 12; i++) gpu_copy(&l, 0, 0, 0, 0, W, H, -1);
    unsigned before = screen_sum();
    printf("twelve screens: %d pixels, the picture %s\n", gpu(words, l.n), screen_sum() == before ? "as it was" : "CHANGED");
    free(heap);
    return 0;
}

#define CASE(text, build) do { \
        unsigned start_ = l.n; build; \
        cases[n].what = text; cases[n].list = words + start_; cases[n].len = l.n - start_; n++; \
    } while (0)

/* A triangle as TRI (how 0), TRI_VERTS (1) or TRI_PERSP with a w of 1 (2). */
static unsigned tri3(gpu_list *l, int how, unsigned flags, const gpu_vertex *a, const gpu_vertex *b,
                     const gpu_vertex *c, unsigned colour, uint32_t t, unsigned lw, unsigned lh) {
    static const uint32_t one[3] = { 0x10000, 0x10000, 0x10000 };
    if (how == 0) return gpu_tri(l, flags, a, b, c, colour, 0, t, lw, lh);
    if (how == 1) return gpu_tri_verts(l, flags, a, b, c, colour, 0, t, lw, lh);
    return gpu_tri_persp(l, flags, a, b, c, one, colour, 0, t, lw, lh);
}

/* The scene of `gputest v2`, drawn one of the three ways. Returns the
 * pixels the GPU says it wrote, or what the kernel answered if less than 0. */
static int scene(int how) {
    gpu_list l = { words, 0, 8192 };
    gpu_fill(&l, GPU_FILL_COLOUR | GPU_FILL_DEPTH, 0, 0, W - 1, H - 1, 1, 0xffff);
    /* Two shaded ones that pass through each other, one with a corner off the screen. */
    gpu_vertex p0 = { 16 * 10, 16 * 60, 10000, 16, 0, 0 }, p1 = { 16 * 100, 16 * 64, 50000, 240, 0, 0 },
               p2 = { 16 * 40, 16 * 112, 10000, 120, 0, 0 };
    gpu_vertex q0 = { 16 * 20, 16 * 110, 60000, 250, 0, 0 }, q1 = { 16 * 90, 16 * 58, 5000, 30, 0, 0 },
               q2 = { 16 * 100, 16 * 135, 30000, 140, 0, 0 };
    unsigned shaded = GPU_TRI_GOURAUD | GPU_TRI_DITHER | GPU_TRI_ZTEST | GPU_TRI_ZWRITE;
    tri3(&l, how, shaded, &p0, &p1, &p2, 0, 0xdeadbeef, 0, 0);      /* no texture: the address is nothing */
    tri3(&l, how, shaded, &q0, &q1, &q2, 0, KERNEL, 15, 15);
    /* Two textured ones whose texels are the pixels' own coordinates: a
     * whole page of texture, and one that begins at an odd byte. */
    gpu_vertex t0 = { 16 * 96, 16 * 30, 100, 0, 0, 0 }, t1 = { 16 * 156, 16 * 30, 100, 0, 60 << 16, 0 },
               t2 = { 16 * 96, 16 * 90, 100, 0, 0, 60 << 16 };
    gpu_vertex s0 = { 16 * 10, 16 * 5, 100, 0, 0, 0 }, s1 = { 16 * 40, 16 * 5, 100, 0, 30 << 16, 0 },
               s2 = { 16 * 10, 16 * 35, 100, 0, 0, 30 << 16 };
    tri3(&l, how, GPU_TRI_TEX | GPU_TRI_ZTEST | GPU_TRI_ZWRITE, &t0, &t1, &t2, 0, (uint32_t)tex, 6, 6);
    tri3(&l, how, GPU_TRI_TEX | GPU_TRI_ZTEST | GPU_TRI_ZWRITE, &s0, &s1, &s2, 0, (uint32_t)TEX2, 5, 5);
    /* 257 small flat ones, between pixels and behind the textured two:
     * 3,855 words by their corners. */
    for (unsigned i = 0; i < 300; i++) {
        int x = 16 * 8 * (int)(i % 20) + (int)(i * 3 % 16), y = 16 * 8 * (int)(i / 20) + (int)(i * 5 % 16);
        gpu_vertex a = { x + 14, y + 20, 40000, 0, 0, 0 }, b = { x + 110, y + 33, 40000, 0, 0, 0 },
                   c = { x + 50, y + 118, 40000, 0, 0, 0 };
        if (i % 7 != 3) tri3(&l, how, GPU_TRI_ZTEST, &a, i & 1 ? &b : &c, i & 1 ? &c : &b, 1 + i % 15, 0, 0, 0);
    }
    return gpu(words, l.n);                                 /* no END: the list's length ends it */
}

static int v2draw(void) {
    for (unsigned y = 0; y < 64; y++)
        for (unsigned x = 0; x < 64; x++) tex[y * 64 + x] = (uint8_t)dot(3, x, y);
    for (unsigned y = 0; y < 32; y++)
        for (unsigned x = 0; x < 32; x++) TEX2[y * 32 + x] = (uint8_t)(0x50 | dot(4, x, y));
    int n0 = scene(0);
    unsigned sum0 = screen_sum();
    printf("by TRI: %d pixels\n", n0);
    int n1 = scene(1);
    printf("by TRI_VERTS: %d pixels, the picture %s\n", n1, screen_sum() == sum0 ? "the same" : "DIFFERENT");
    gpu_list l = { words, 0, 8192 };
    gpu_fill(&l, GPU_FILL_COLOUR, 0, 0, W - 1, H - 1, 9, 0);
    gpu(words, l.n);                                        /* so that the third cannot pass by drawing nothing */
    int n2 = scene(2);
    printf("by TRI_PERSP with a w of 1: %d pixels, the picture %s\n", n2, screen_sum() == sum0 ? "the same" : "DIFFERENT");
    int bad = 0;
    for (unsigned y = 0; y < 60; y++)
        for (unsigned x = 0; x + y < 59; x++) bad += (pix[(30 + y) * W + 96 + x] & 15) != dot(3, x, y);
    for (unsigned y = 0; y < 30; y++)
        for (unsigned x = 0; x + y < 29; x++) bad += (pix[(5 + y) * W + 10 + x] & 15) != dot(4, x, y);
    printf("texels: %d wrong\n", bad);

    /* A floor in perspective over the lower part: its near corners are 40
     * pixels off the screen to either side and 16 below it, w is 1 there
     * and 6 at the far edge. Two triangles; the kernel counts their cost
     * from corners that are not on the screen. */
    uint32_t qn = 0x10000, qf = 0x10000 / 6;
    gpu_vertex f0 = { 16 * -40, 16 * 136, 1000, 0, 0, 0 }, f1 = { 16 * 200, 16 * 136, 1000, 0, 64 << 16, 0 },
               f2 = { 16 * 100, 16 * 70, 6000, 0, 64 << 16, 384 << 16 }, f3 = { 16 * 60, 16 * 70, 6000, 0, 0, 384 << 16 };
    uint32_t qa[3] = { qn, qn, qf }, qb[3] = { qn, qf, qf };
    l.n = 0;
    gpu_tri_persp(&l, GPU_TRI_TEX | GPU_TRI_ZTEST | GPU_TRI_ZWRITE, &f0, &f1, &f2, qa, 0, 0, (uint32_t)tex, 6, 6);
    gpu_tri_persp(&l, GPU_TRI_TEX | GPU_TRI_ZTEST | GPU_TRI_ZWRITE, &f0, &f2, &f3, qb, 0, 0, (uint32_t)tex, 6, 6);
    gpu_end(&l);
    printf("a floor in perspective: %d pixels\n", gpu(words, l.n));
    return n0 < 0 || n1 < 0 || n2 < 0;
}

/* Lists with GPU v2's commands that must be refused, the screen left alone. */
static int refuse2(void) {
    gpu_list l = { words, 0, 8192 };
    static const uint32_t one[3] = { 0x10000, 0x10000, 0x10000 };
    gpu_vertex t0 = { 16 * 10, 16 * 10, 100, 0, 0, 0 }, t1 = { 16 * 70, 16 * 10, 100, 0, 60 << 16, 0 },
               t2 = { 16 * 10, 16 * 70, 100, 0, 0, 60 << 16 };
    unsigned before = screen_sum(), n = 0;
    struct { const char *what; const uint32_t *list; unsigned len; } cases[16];
    CASE("corners, a texture in the kernel", gpu_tri_verts(&l, GPU_TRI_TEX, &t0, &t1, &t2, 0, 0, KERNEL, 6, 6));
    CASE("corners, a texture across two pages", gpu_tri_verts(&l, GPU_TRI_TEX, &t0, &t1, &t2, 0, 0, (uint32_t)tex + 1, 6, 6));
    CASE("corners, a texture of two pages", gpu_tri_verts(&l, GPU_TRI_TEX, &t0, &t1, &t2, 0, 0, (uint32_t)tex, 7, 6));
    CASE("corners, a texture nowhere", gpu_tri_verts(&l, GPU_TRI_TEX, &t0, &t1, &t2, 0, 0, 0x2000, 2, 2));
    CASE("corners, a texture in the video device", gpu_tri_verts(&l, GPU_TRI_TEX, &t0, &t1, &t2, 0, 0, FB_UVA, 6, 6));
    CASE("perspective, a texture in the kernel", gpu_tri_persp(&l, GPU_TRI_TEX, &t0, &t1, &t2, one, 0, 0, KERNEL, 6, 6));
    CASE("perspective, a texture across two pages",
         gpu_tri_persp(&l, GPU_TRI_TEX, &t0, &t1, &t2, one, 0, 0, (uint32_t)tex + 1, 6, 6));
    CASE("perspective, a texture of two pages", gpu_tri_persp(&l, GPU_TRI_TEX, &t0, &t1, &t2, one, 0, 0, (uint32_t)tex, 7, 6));
    CASE("perspective, a texture nowhere", gpu_tri_persp(&l, GPU_TRI_TEX, &t0, &t1, &t2, one, 0, 0, 0x2000, 2, 2));
    CASE("perspective, a texture in the video device",
         gpu_tri_persp(&l, GPU_TRI_TEX, &t0, &t1, &t2, one, 0, 0, FB_UVA, 6, 6));
    /* With a fill of the screen before it: the kernel must refuse it itself,
     * with the fill not yet drawn, and not leave that to the GPU's error bit. */
    CASE("a fill, then command 7", (gpu_fill(&l, GPU_FILL_COLOUR, 0, 0, W - 1, H - 1, ~pix[0] & 15, 0),
                                    gpu_tri_persp(&l, 0, &t0, &t1, &t2, one, 3, 0, 0, 0, 0), words[start_ + 4] += 1));
    CASE("corners in 14 words", (gpu_tri_verts(&l, 0, &t0, &t1, &t2, 3, 0, 0, 0, 0), l.n--));
    CASE("perspective in 17 words", (gpu_tri_persp(&l, 0, &t0, &t1, &t2, one, 3, 0, 0, 0, 0), l.n--));
    CASE("perspective in 15 words", (gpu_tri_persp(&l, 0, &t0, &t1, &t2, one, 3, 0, 0, 0, 0), l.n -= 3));
    for (unsigned i = 0; i < n; i++) {
        int r = gpu(cases[i].list, cases[i].len);
        printf("%s: %s\n", cases[i].what, r == -1 && screen_sum() == before ? "refused" : "NOT REFUSED");
    }
    /* And what is not: the same triangles whole and without a texture's
     * flag, whatever their address word says. */
    l.n = 0;
    gpu_tri_verts(&l, GPU_TRI_ZTEST, &t0, &t1, &t2, 3, 0, KERNEL, 15, 15);
    gpu_tri_persp(&l, GPU_TRI_ZTEST, &t0, &t1, &t2, one, 3, 0, 0x2000, 15, 15);
    int r = gpu(words, l.n);
    printf("no texture, whatever the address: %d pixels%s\n", r, screen_sum() != before ? "" : ", NOTHING DRAWN");
    return 0;
}

/* Every list here must be refused, and the screen must stay as it is. */
static int refuse(void) {
    gpu_list l = { words, 0, 2048 };
    gpu_vertex t0 = { 16 * 10, 16 * 10, 100, 0, 0, 0 }, t1 = { 16 * 70, 16 * 10, 100, 0, 60 << 16, 0 },
               t2 = { 16 * 10, 16 * 70, 100, 0, 0, 60 << 16 };
    unsigned before = screen_sum(), n = 0;
    uint32_t top = 0x7ffff000u;                             /* the first page after the stack */
    struct { const char *what; const uint32_t *list; unsigned len; } cases[16];

    CASE("a picture in the kernel", gpu_blit(&l, KERNEL, 0, 0, 16, 16, -1));
    CASE("a picture at the kernel's address for a device", gpu_blit(&l, 0xf0800000u, 0, 0, 16, 16, -1));
    CASE("a picture nowhere", gpu_blit(&l, 0x1000, 0, 0, 16, 16, -1));
    CASE("a picture that runs past the stack", gpu_blit(&l, top - 40, 0, 0, 10, 10, -1));
    CASE("a picture in the video device", gpu_blit(&l, FB_UVA, 0, 0, 16, 16, -1));
    CASE("a picture at the top of what a program can have", gpu_blit(&l, 0x7ffffff8u, 0, 0, 16, 16, -1));
    CASE("a texture in the kernel", gpu_tri(&l, GPU_TRI_TEX, &t0, &t1, &t2, 0, 0, KERNEL, 6, 6));
    CASE("a texture across two pages", gpu_tri(&l, GPU_TRI_TEX, &t0, &t1, &t2, 0, 0, (uint32_t)tex + 1, 6, 6));
    CASE("a texture of two pages", gpu_tri(&l, GPU_TRI_TEX, &t0, &t1, &t2, 0, 0, (uint32_t)tex, 7, 6));
    CASE("a texture nowhere", gpu_tri(&l, GPU_TRI_TEX, &t0, &t1, &t2, 0, 0, 0x2000, 2, 2));
    CASE("command 5", (gpu_fill(&l, GPU_FILL_COLOUR, 0, 0, 9, 9, 3, 0), words[start_] += 4));
    CASE("command 255", (gpu_fill(&l, GPU_FILL_COLOUR, 0, 0, 9, 9, 3, 0), words[start_] |= 0xff));
    CASE("a fill of three words", (gpu_fill(&l, GPU_FILL_COLOUR, 0, 0, 9, 9, 3, 0), l.n--));
    CASE("a triangle of 25 words", (gpu_tri(&l, 0, &t0, &t1, &t2, 3, 0, 0, 0, 0), l.n--));
    for (unsigned i = 0; i < n; i++) {
        int r = gpu(cases[i].list, cases[i].len);
        printf("%s: %s\n", cases[i].what, r == -1 && screen_sum() == before ? "refused" : "NOT REFUSED");
    }
    /* The list itself where the caller may not read. The third begins in
     * the last two words of the stack, with a FILL whose rest is missing. */
    uint32_t *last = (uint32_t *)(top - 8), keep[2] = { last[0], last[1] };
    /* The fourth is too long and otherwise harmless: fills of nothing. */
    uint32_t *lots = malloc(4 * (GPU_MAX_WORDS + 1));
    if (!lots) return 1;
    for (unsigned i = 0; i < GPU_MAX_WORDS; i += 4) {
        lots[i] = GPU_CMD_FILL | GPU_FILL_COLOUR; lots[i + 1] = 1; lots[i + 2] = 0; lots[i + 3] = 0;
    }
    lots[GPU_MAX_WORDS] = GPU_CMD_END;
    last[0] = GPU_CMD_FILL | GPU_FILL_COLOUR;
    last[1] = 0;
    struct { const char *what; uint32_t addr; unsigned len; } lists[] = {
        { "a list in the kernel", KERNEL, 4 },
        { "a list nowhere", 0x1000, 4 },
        { "a list that runs past the stack", top - 8, 4 },
        { "a list of 65537 words", (uint32_t)lots, GPU_MAX_WORDS + 1 },
        { "a list of -1 words", (uint32_t)words, -1u },
    };
    for (unsigned i = 0; i < sizeof lists / sizeof lists[0]; i++) {
        int r = gpu((const void *)lists[i].addr, lists[i].len);
        if (i == 2) { last[0] = keep[0]; last[1] = keep[1]; }
        printf("%s: %s\n", lists[i].what, r == -1 && screen_sum() == before ? "refused" : "NOT REFUSED");
    }
    /* And what is not refused: nothing, and a picture that is all off the
     * screen, whose bytes nobody reads. */
    free(lots);
    l.n = 0;
    gpu_blit(&l, KERNEL, 160, 0, 16, 16, -1);
    gpu_blit(&l, 0x1000, 0, 120, 16, 16, -1);
    gpu_blit(&l, 0x1000, 0, 0, 0, 16, -1);                  /* and one of no width */
    gpu_blit(&l, KERNEL, 0, 0, 16, 0, -1);                  /* or no height */
    printf("an empty list: %d; pictures off the screen: %d; the screen %s\n", gpu(words, 0), gpu(words, l.n),
           screen_sum() == before ? "as it was" : "CHANGED");
    return 0;
}

int main(int argc, char **argv) {
    const char *what = argc > 1 ? argv[1] : "";
    if (gpu(words, 0) != 0) { printf("gputest: no GPU\n"); return 1; }
    if (!*what) { printf("gputest: there is a GPU\n"); return 0; }
    pix = fbmap();
    if (pix == (void *)-1) { printf("gputest: no video device\n"); return 1; }
    volatile unsigned *reg = (volatile unsigned *)FB_UREG;
    if (strcmp(what, "refuse") == 0) return refuse();
    int v2 = strcmp(what, "v2") == 0;
    if (v2 || strcmp(what, "refuse2") == 0) {
        /* Whether the GPU has the commands: a fill of the whole screen and a
         * triangle without area. GPU v2 draws the fill (here: the colour
         * that is there, asked for nowhere); on G1 the kernel answers -2
         * and must have drawn nothing. */
        gpu_list l = { words, 0, 8192 };
        gpu_vertex o = { 0, 0, 0, 0, 0, 0 };
        unsigned before = screen_sum();
        gpu_fill(&l, GPU_FILL_COLOUR, 0, 0, W - 1, H - 1, ~pix[0] & 15, 0);
        gpu_tri_verts(&l, 0, &o, &o, &o, 0, 0, 0, 0, 0);
        int r = gpu(words, l.n);
        if (r == -2) {
            printf("gputest: the GPU here is G1's, it has no triangles by their corners (the screen %s)\n",
                   screen_sum() == before ? "as it was" : "CHANGED");
            return 1;
        }
        if (r != W * H) { printf("gputest: a fill and a triangle without area: %d\n", r); return 1; }
        if (!v2) return refuse2();
    } else if (strcmp(what, "draw") != 0) {
        fprintf(stderr, "usage: gputest [draw|refuse|v2|refuse2]\n");
        return 2;
    }

    int was = consctl(CONS_FB, 0), mode = consctl(CONS_GETMODE, 0);
    consctl(CONS_SETMODE, CONS_RAW);
    /* A ramp from dark blue to white, which is what shading walks along. */
    for (unsigned i = 0; i < 16; i++) reg[16 + i] = (i << 8) | (i << 4) | (i < 8 ? 2 * i + 1 : 15);
    int r = v2 ? v2draw() : draw();
    putchar('\f'); fflush(stdout);
    key();
    consctl(CONS_SETMODE, mode);
    if (was == 1) consctl(CONS_FB, 1);
    return r;
}
