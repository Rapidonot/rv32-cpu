/* gpu_verts_test.c - TRI_VERTS in the reference model against the driver's
 * set-up (ROADMAP G2a, step 1; make gpu-verts-test).
 *
 *   gpu_verts_test [triangles] [seed]
 *
 * The model's tri_setup and the driver's gpu_tri (gpu/driver/gpu_cmd.h)
 * are two writings of the same arithmetic. For each random triangle
 * (corners on and around the screen, both windings, without area, wholly
 * off the screen, every combination of the flags) two lists are made over
 * the same background: one with gpu_tri's TRI (or nothing, where gpu_tri
 * says there is nothing to draw), one with gpu_tri_verts's TRI_VERTS. The
 * model must leave the same framebuffer, depth buffer, COUNT and CTRL
 * after both. And without v2 the command must be an error, as in G1.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "gpu_model.h"
#include "../driver/gpu_cmd.h"

#define MEM_WORDS 4096
#define TEX_AT    0x2000u               /* a texture of 32 x 32 bytes */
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
    g->v2 = 1;
    gpu_model_run(g);
}

int main(int argc, char **argv)
{
    int n = argc > 1 ? atoi(argv[1]) : 20000, drawn = 0, empty = 0, pixels = 0;
    static gpu_model back, a, b;
    state = argc > 2 ? strtoull(argv[2], 0, 0) : 1;
    state = state * 0x9e3779b97f4a7c15ull + 1;
    for (unsigned i = TEX_AT / 4; i < TEX_AT / 4 + 256; i++)
        mem[i] = rnd();
    for (int t = 0; t < n; t++) {
        gpu_vertex v[3];
        int kind = (int)(rnd() % 16);
        for (int i = 0; i < 3; i++) {
            /* Mostly on the screen; some far around it; some on whole
             * pixels' centres, where the rule for shared edges decides. */
            int32_t span = kind == 0 ? 500 : kind == 1 ? 3 : 40;
            v[i].x = between(-16 * span, 16 * (GPU_SCREEN_W + span));
            v[i].y = between(-16 * span, 16 * (GPU_SCREEN_H + span));
            if (kind == 2 || kind == 3) {
                v[i].x = (v[i].x & ~15) + 8;
                v[i].y = (v[i].y & ~15) + 8;
            }
            v[i].z = rnd() & 0xffff;
            v[i].shade = rnd() & 0xff;
            v[i].u = between(-2048 * 65536, 2048 * 65536);
            v[i].v = between(-2048 * 65536, 2048 * 65536);
        }
        if (kind == 4) v[2] = v[0];                             /* no area */
        if (kind == 5) { v[1].y = v[0].y; v[2].y = v[0].y; }    /* no area */
        if (kind == 6) for (int i = 0; i < 3; i++) v[i].x += 16 * 400;  /* off the screen */
        unsigned flags = (rnd() & 0x3f) << 8, colour = rnd() & 15, key = rnd() & 15;
        /* The background: every pixel a colour and a depth. */
        for (int i = 0; i < GPU_W * GPU_H; i++) {
            back.fb[i] = (uint8_t)(rnd() & 15);
            back.zb[i] = (uint16_t)rnd();
        }
        gpu_list la = {mem, 0, 64}, lb = {mem + 64, 0, 64};
        unsigned words = gpu_tri(&la, flags, &v[0], &v[1], &v[2], colour, key, TEX_AT, 5, 5);
        gpu_end(&la);
        gpu_tri_verts(&lb, flags, &v[0], &v[1], &v[2], colour, key, TEX_AT, 5, 5);
        gpu_end(&lb);
        run(&a, &back, 0);
        run(&b, &back, 4 * 64);
        if (a.ctrl != b.ctrl || a.count != b.count || memcmp(a.fb, b.fb, sizeof a.fb) || memcmp(a.zb, b.zb, sizeof a.zb)) {
            int at = 0;
            while (at < GPU_W * GPU_H && a.fb[at] == b.fb[at] && a.zb[at] == b.zb[at]) at++;
            printf("gpu-verts-test: FAILED at triangle %d (seed %s): TRI ctrl=%x count=%u, TRI_VERTS ctrl=%x count=%u, "
                   "first difference at pixel (%d, %d)\n", t, argc > 2 ? argv[2] : "1", a.ctrl, a.count, b.ctrl,
                   b.count, at % GPU_W, at / GPU_W);
            printf("  corners (%d, %d) (%d, %d) (%d, %d) sixteenths, flags %x\n", v[0].x, v[0].y, v[1].x, v[1].y,
                   v[2].x, v[2].y, flags);
            return 1;
        }
        if (words) drawn++; else empty++;
        pixels += (int)a.count;
        /* Without v2 the command is not there. */
        if (t == 0) {
            b = back; b.read = rd; b.list = 4 * 64; b.v2 = 0;
            gpu_model_run(&b);
            if (b.ctrl != GPU_ERROR || memcmp(b.fb, back.fb, sizeof b.fb)) {
                printf("gpu-verts-test: FAILED: without v2 TRI_VERTS is not an error (ctrl=%x)\n", b.ctrl);
                return 1;
            }
        }
    }
    if (drawn < n / 2 || empty < n / 20 || pixels < n) {
        printf("gpu-verts-test: FAILED: the triangles do not try enough (%d with a command, %d without, %d pixels)\n",
               drawn, empty, pixels);
        return 1;
    }
    printf("gpu-verts-test: %d triangles, TRI_VERTS as gpu_tri's TRI in framebuffer, depth buffer, COUNT and CTRL "
           "(%d with a TRI command, %d where gpu_tri draws nothing, %d pixels written); an error without v2\n",
           n, drawn, empty, pixels);
    return 0;
}
