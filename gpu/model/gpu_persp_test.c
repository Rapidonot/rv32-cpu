/* gpu_persp_test.c - TRI_PERSP in the reference model (ROADMAP G2a, step 2;
 * make gpu-persp-test). The model only: gpu/rtl/gpu2.v does not have the
 * command yet.
 *
 *   gpu_persp_test [triangles] [seed]
 *
 * Two things, neither of them the model against itself alone:
 *   1. With q = 1 at every corner TRI_PERSP must draw exactly what
 *      TRI_VERTS draws (framebuffer, depth buffer, COUNT, CTRL).
 *   2. With a different w at each corner, on a texture whose texel is its
 *      own column (then its own row), every pixel drawn must show the
 *      texel that the exact perspective-correct formula gives at the
 *      pixel's centre, computed here in floating point from the corners
 *      (sum of b u q over sum of b q, b the barycentric weights), within a
 *      quarter of a texel. And the check must be able to fail: the same
 *      triangles drawn by TRI_VERTS, which is affine, must miss it often.
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "gpu_model.h"
#include "../driver/gpu_cmd.h"

#define MEM_WORDS 4096
#define TEX_U     0x2000u               /* 16 x 16: the texel is its column */
#define TEX_V     0x2400u               /* 16 x 16: the texel is its row */
static uint32_t mem[MEM_WORDS];

static int rd(void *ctx, uint32_t addr, uint32_t *data)
{
    (void)ctx;
    if (addr >= 4 * MEM_WORDS)
        return 1;
    *data = mem[addr / 4];
    return 0;
}

static uint64_t state;
static uint32_t rnd(void)
{
    state ^= state << 13; state ^= state >> 7; state ^= state << 17;
    return (uint32_t)(state >> 24);
}
static int32_t between(int32_t lo, int32_t hi) { return lo + (int32_t)(rnd() % (uint32_t)(hi - lo + 1)); }

static void run(gpu_model *g, const gpu_model *from, uint32_t list)
{
    *g = *from;
    g->read = rd;
    g->list = list;
    g->v2 = 2;
    gpu_model_run(g);
}

/* Pixels of g drawn (depth 0 over a background of 0xffff) whose colour is
 * not the exact texel's, of all drawn; which: 0 the column, 1 the row. */
static void compare(const gpu_model *g, const gpu_vertex *v, const uint32_t *q, int which, long *drawn, long *wrong)
{
    double x[3], y[3], t[3], w[3];
    for (int i = 0; i < 3; i++) {
        x[i] = v[i].x; y[i] = v[i].y;
        t[i] = (which ? v[i].v : v[i].u) / 65536.0;
        w[i] = q[i] / 65536.0;
    }
    double area = (x[1] - x[0]) * (y[2] - y[0]) - (y[1] - y[0]) * (x[2] - x[0]);
    for (int py = 0; py < GPU_H; py++)
        for (int px = 0; px < GPU_W; px++) {
            if (g->zb[py * GPU_W + px] != 0)
                continue;
            double cx = 16 * px + 8, cy = 16 * py + 8;
            double b1 = ((cx - x[0]) * (y[2] - y[0]) - (cy - y[0]) * (x[2] - x[0])) / area;
            double b2 = ((x[1] - x[0]) * (cy - y[0]) - (y[1] - y[0]) * (cx - x[0])) / area;
            double b0 = 1 - b1 - b2;
            double exact = (b0 * t[0] * w[0] + b1 * t[1] * w[1] + b2 * t[2] * w[2]) /
                           (b0 * w[0] + b1 * w[1] + b2 * w[2]);
            /* The nearest number to exact - 0.5 that is the drawn texel mod 16. */
            double c = g->fb[py * GPU_W + px];
            double d = fmod(exact - 0.5 - c, 16.0);
            if (d < 0) d += 16;
            if (d > 8) d = 16 - d;
            (*drawn)++;
            if (d > 0.75)
                (*wrong)++;
        }
}

int main(int argc, char **argv)
{
    int n = argc > 1 ? atoi(argv[1]) : 4000;
    static gpu_model back, a, b;
    long same_pixels = 0, drawn = 0, wrong = 0, adrawn = 0, awrong = 0;
    state = argc > 2 ? strtoull(argv[2], 0, 0) : 1;
    state = state * 0x9e3779b97f4a7c15ull + 1;
    for (unsigned i = 0; i < 256; i++) {
        mem[TEX_U / 4 + i / 4] |= (i & 15) << (8 * (i & 3));
        mem[TEX_V / 4 + i / 4] |= (i >> 4) << (8 * (i & 3));
    }
    for (int t = 0; t < n; t++) {
        gpu_vertex v[3];
        uint32_t q[3], one[3] = {0x10000, 0x10000, 0x10000};
        for (int i = 0; i < 3; i++) {
            v[i].x = between(-16 * 30, 16 * (GPU_SCREEN_W + 30));
            v[i].y = between(-16 * 30, 16 * (GPU_SCREEN_H + 30));
            v[i].z = rnd() & 0xffff;
            v[i].shade = rnd() & 0xff;
            v[i].u = between(-300 * 65536, 300 * 65536);
            v[i].v = between(-300 * 65536, 300 * 65536);
            q[i] = 65536u * 16 / (uint32_t)between(16, 128);     /* w from 1 to 8 */
        }
        gpu_list la = {mem, 0, 64}, lb = {mem + 64, 0, 64};

        /* 1. q = 1 everywhere: as TRI_VERTS. Any flags, any background. */
        unsigned flags = (rnd() & 0x3f) << 8, colour = rnd() & 15, key = rnd() & 15;
        for (int i = 0; i < GPU_W * GPU_H; i++) {
            back.fb[i] = (uint8_t)(rnd() & 15);
            back.zb[i] = (uint16_t)rnd();
        }
        gpu_tri_verts(&la, flags, &v[0], &v[1], &v[2], colour, key, TEX_U, 4, 4);
        gpu_end(&la);
        gpu_tri_persp(&lb, flags, &v[0], &v[1], &v[2], one, colour, key, TEX_U, 4, 4);
        gpu_end(&lb);
        run(&a, &back, 0);
        run(&b, &back, 4 * 64);
        if (a.ctrl != b.ctrl || a.count != b.count || memcmp(a.fb, b.fb, sizeof a.fb) || memcmp(a.zb, b.zb, sizeof a.zb)) {
            printf("gpu-persp-test: FAILED at triangle %d: with q = 1 TRI_PERSP does not draw what TRI_VERTS draws "
                   "(count %u and %u)\n", t, a.count, b.count);
            return 1;
        }
        same_pixels += a.count;

        /* 2. A w at each corner: the exact texel. Depth 0 marks what is drawn. */
        for (int i = 0; i < 3; i++) {
            v[i].z = 0;
            v[i].u = between(0, 60 * 65536);
            v[i].v = between(0, 60 * 65536);
        }
        memset(back.fb, 0, sizeof back.fb);
        for (int i = 0; i < GPU_W * GPU_H; i++)
            back.zb[i] = 0xffff;
        for (int which = 0; which < 2; which++) {
            uint32_t tex = which ? TEX_V : TEX_U;
            la.n = lb.n = 0;
            gpu_tri_persp(&la, GPU_TRI_TEX | GPU_TRI_ZWRITE, &v[0], &v[1], &v[2], q, 0, 0, tex, 4, 4);
            gpu_end(&la);
            gpu_tri_verts(&lb, GPU_TRI_TEX | GPU_TRI_ZWRITE, &v[0], &v[1], &v[2], 0, 0, tex, 4, 4);
            gpu_end(&lb);
            run(&a, &back, 0);
            run(&b, &back, 4 * 64);
            if (a.ctrl || b.ctrl) {
                printf("gpu-persp-test: FAILED at triangle %d: ctrl %x and %x\n", t, a.ctrl, b.ctrl);
                return 1;
            }
            compare(&a, v, q, which, &drawn, &wrong);
            compare(&b, v, q, which, &adrawn, &awrong);
        }
    }
    if (drawn < 100 * (long)n || wrong != 0) {
        printf("gpu-persp-test: FAILED: %ld of %ld pixels of TRI_PERSP are not the exact perspective-correct texel "
               "(within a quarter of a texel)\n", wrong, drawn);
        return 1;
    }
    if (awrong * 4 < adrawn) {
        printf("gpu-persp-test: FAILED: the check cannot fail: only %ld of %ld pixels of the affine TRI_VERTS miss "
               "the exact texel\n", awrong, adrawn);
        return 1;
    }
    printf("gpu-persp-test: %d triangles: with q = 1 TRI_PERSP draws what TRI_VERTS draws (%ld pixels); with a w of 1 "
           "to 8 at each corner all %ld textured pixels show the exact perspective-correct texel within a quarter of "
           "one (the affine TRI_VERTS misses it in %ld of %ld)\n", n, same_pixels, drawn, awrong, adrawn);
    return 0;
}
