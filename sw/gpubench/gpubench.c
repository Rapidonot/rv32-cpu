/* gpubench.c - the same scenes drawn by the GPU and by the processor alone,
 * and how long each takes (roadmap G1; docs/GPU.md, "How fast").
 *
 * A scene is a command list of 84 triangles: a lit cube turning over a
 * textured floor, sorted by the depth buffer. Each frame is drawn twice:
 *   - by the GPU (gpu/rtl/gpu.v);
 *   - by the processor running the GPU's reference model
 *     (gpu/model/gpu_model.c, compiled for it) on the same list into a
 *     picture in RAM, which is then copied to the screen.
 * Both pictures are shown (scripts/gpu_bench.py compares them) and the
 * program itself compares the screen after the GPU with the model's
 * picture. Times are clock cycles from the SoC's timer; on the reference
 * model of the machine they are counts of instructions and mean nothing.
 *
 * The processor's side is the model as it is written, for clarity and not
 * for speed: it visits every pixel of a triangle's box as the GPU does. A
 * rasteriser written for the processor would be faster; nobody has written
 * one for these commands.
 */
#include "video.h"
#include "gpu_cmd.h"
#include "gpu_model.h"

/* sw/gpubench2 is this file compiled with GPU_V2 (ROADMAP G2a): every
 * triangle goes into the list as TRI_VERTS, its three corners, and the GPU
 * sets it up; "setup" is then what is left to the processor, the scene's
 * own arithmetic. Needs GPU v2 (gpu/rtl/gpu2.v) and a model with v2.
 *
 * sw/gpubench3 is it with GPU_V2=2 (G2a step 2): the floor besides is
 * twelve large triangles given as TRI_PERSP, 1/w at each corner, where the
 * other two cut it into 72 small ones to hide that their textures are
 * affine. Its floor is therefore not the same picture: the pattern is
 * where the plane has it, at every pixel. */
#ifdef GPU_V2
#define gpu_tri gpu_tri_verts
#else
#define GPU_V2 0
#endif

#define GPU_CTRL   REG32(0x20040000u)
#define GPU_LIST   REG32(0x20040004u)
#define GPU_COUNT  REG32(0x2004000cu)

#define W 160
#define H 120
#define FRAMES 4

static uint32_t words[2200];
static gpu_list list = {words, 0, 2200};
static gpu_model model;
static uint8_t texture[16 * 16];

/* 16384 * sin(6 degrees * i) */
static const int16_t sin6[16] = {0, 1713, 3406, 5063, 6664, 8192, 9630, 10963, 12176, 13255, 14189, 14968,
                                 15582, 16026, 16294, 16384};
static int isin(int i) {                /* i in units of 6 degrees */
    i %= 60;
    if (i < 0) i += 60;
    if (i < 15) return sin6[i];
    if (i < 30) return sin6[30 - i];
    if (i < 45) return -sin6[i - 30];
    return -sin6[60 - i];
}
static int icos(int i) { return isin(i + 15); }

static int model_read(void *ctx, uint32_t addr, uint32_t *data) {
    (void)ctx;
    *data = *(const uint32_t *)addr;    /* the lists and textures of this program are in RAM */
    return 0;
}

/* A point in space (units: 1/64) to the screen: x, y in sixteenths of a
 * pixel, depth 0 (near) to 65535. The eye is 400 in front of the origin. */
static gpu_vertex project(int x, int y, int z, unsigned shade, int u, int v) {
    int d = z + 400;
    gpu_vertex r = {W * 8 + x * 16 * 150 / d, H * 8 + 40 - y * 16 * 150 / d, (uint32_t)(d * 40), shade,
                    u << 16, v << 16};
    return r;
}

static int sa, ca, sb, cb;              /* the frame's rotation */

/* About the y axis, then about the x axis. */
static void turn(int x, int y, int z, int *xr, int *yr, int *zr) {
    int z1 = (-x * sa + z * ca) >> 14;
    *xr = (x * ca + z * sa) >> 14;
    *yr = (y * cb - z1 * sb) >> 14;
    *zr = (y * sb + z1 * cb) >> 14;
}

static void scene(int frame) {
    /* Corners (bit 0: x, bit 1: y, bit 2: z) of each face; face f looks
     * along axis f / 2, towards minus (even f) or plus (odd f). */
    static const uint8_t face[6][4] = {{0, 2, 6, 4}, {1, 5, 7, 3}, {0, 4, 5, 1}, {2, 3, 7, 6}, {0, 1, 3, 2},
                                       {4, 6, 7, 5}};
    unsigned zt = GPU_TRI_ZTEST | GPU_TRI_ZWRITE;
    int a = 3 + 4 * frame, b = 2 + frame;       /* in steps of 6 degrees */
    sa = isin(a); ca = icos(a); sb = isin(b); cb = icos(b);

    list.n = 0;
    gpu_fill(&list, GPU_FILL_COLOUR | GPU_FILL_DEPTH, 0, 0, W - 1, H - 1, 0, 0xffff);

    /* The floor: six strips whose depth grows by the same factor, each cut
     * into six. The GPU's textures are not perspective-correct, and large
     * triangles from near to far would bend the pattern. */
#if GPU_V2 == 2
    /* TRI_PERSP: one strip from the nearest edge to the farthest, six
     * wide; v goes evenly with the distance (96 texels over 1400), and each
     * corner's q is 65536 / w with w = 1 at the near edge (200 from the eye). */
    for (int j = 0; j < 6; j++) {
        int x0 = -600 + 200 * j, x1 = x0 + 200, u0 = 16 * j, u1 = u0 + 16;
        gpu_vertex f0 = project(x0, -75, -200, 0, u0, 0);
        gpu_vertex f1 = project(x1, -75, -200, 0, u1, 0);
        gpu_vertex f2 = project(x1, -75, 1200, 0, u1, 96);
        gpu_vertex f3 = project(x0, -75, 1200, 0, u0, 96);
        static const uint32_t qa[3] = {65536, 65536, 65536 * 200 / 1600};
        static const uint32_t qb[3] = {65536, 65536 * 200 / 1600, 65536 * 200 / 1600};
        gpu_tri_persp(&list, GPU_TRI_TEX | zt, &f0, &f1, &f2, qa, 0, 0, (uint32_t)texture, 4, 4);
        gpu_tri_persp(&list, GPU_TRI_TEX | zt, &f0, &f2, &f3, qb, 0, 0, (uint32_t)texture, 4, 4);
    }
#else
    static const int16_t strip_z[7] = {-200, -117, 0, 166, 400, 731, 1200};
    static const uint8_t strip_v[7] = {0, 6, 14, 25, 41, 64, 96};
    for (int i = 0; i < 6; i++)
        for (int j = 0; j < 6; j++) {
            int x0 = -600 + 200 * j, x1 = x0 + 200, u0 = 16 * j, u1 = u0 + 16;
            gpu_vertex f0 = project(x0, -75, strip_z[i], 0, u0, strip_v[i]);
            gpu_vertex f1 = project(x1, -75, strip_z[i], 0, u1, strip_v[i]);
            gpu_vertex f2 = project(x1, -75, strip_z[i + 1], 0, u1, strip_v[i + 1]);
            gpu_vertex f3 = project(x0, -75, strip_z[i + 1], 0, u0, strip_v[i + 1]);
            gpu_tri(&list, GPU_TRI_TEX | zt, &f0, &f1, &f2, 0, 0, (uint32_t)texture, 4, 4);
            gpu_tri(&list, GPU_TRI_TEX | zt, &f0, &f2, &f3, 0, 0, (uint32_t)texture, 4, 4);
        }
#endif

    /* The cube: all six faces, the depth buffer hides the far ones. A face
     * is lit by its normal against a light from the upper left in front,
     * and is a little brighter towards its upper corners. */
    for (int f = 0; f < 6; f++) {
        gpu_vertex c[4];
        int n[3] = {0, 0, 0}, nx, ny, nz;
        n[f >> 1] = (f & 1) ? 64 : -64;
        turn(n[0], n[1], n[2], &nx, &ny, &nz);
        int lum = (-nx * 5 + ny * 7 - nz * 5) / 10;             /* about -64 to 64 */
        for (int i = 0; i < 4; i++) {
            int k = face[f][i], x, y, z;
            turn((k & 1) ? 60 : -60, (k & 2) ? 60 : -60, (k & 4) ? 60 : -60, &x, &y, &z);
            int shade = 8 * 16 + (lum < 0 ? 0 : lum * 7 * 16 / 64) + y / 5;
            c[i] = project(x, y + 5, z + 60, (unsigned)(shade < 112 ? 112 : shade > 255 ? 255 : shade), 0, 0);
        }
        gpu_tri(&list, GPU_TRI_GOURAUD | GPU_TRI_DITHER | zt, &c[0], &c[1], &c[2], 0, 0, 0, 0, 0);
        gpu_tri(&list, GPU_TRI_GOURAUD | GPU_TRI_DITHER | zt, &c[0], &c[2], &c[3], 0, 0, 0, 0, 0);
    }
    gpu_end(&list);
}

static void show(void) {
    putchar('\f');                          /* "picture complete" */
    while (UART_TXDATA & 0x80000000u) ;
    uint32_t f = VIDEO_FRAME;
    while (VIDEO_FRAME - f < 2) ;
}

int main(void) {
    /* Black, six colours, a grey ramp from 7 to 15. */
    static const uint16_t colours[7] = {0x000, 0xa00, 0x0a0, 0xa50, 0x00a, 0xa0a, 0x0aa};
    static const uint8_t grey[9] = {2, 3, 5, 6, 8, 9, 11, 13, 15};
    for (unsigned i = 0; i < 16; i++)
        VIDEO_PALETTE(i) = i < 7 ? colours[i] : 0x111u * grey[i - 7];
    for (unsigned y = 0; y < 16; y++)
        for (unsigned x = 0; x < 16; x++)
            texture[y * 16 + x] = ((x >> 2) ^ (y >> 2)) & 1 ? 4 : 6;
    model.read = model_read;
    model.v2 = GPU_V2;

    for (int frame = 0; frame < FRAMES; frame++) {
        uint32_t t0 = MTIME_LO;
        scene(frame);
        uint32_t t1 = MTIME_LO;

        /* The GPU. */
        GPU_LIST = (uint32_t)words;
        GPU_CTRL = 1;
        while (GPU_CTRL & 1) ;
        uint32_t t2 = MTIME_LO;
        uint32_t ctrl = GPU_CTRL, count = GPU_COUNT;
        show();

        /* The processor alone: the model, then its picture to the screen.
         * The model's depth buffer is its own; the screen it starts from
         * does not matter, since the list begins by clearing it. */
        uint32_t t3 = MTIME_LO;
        model.list = (uint32_t)words;
        gpu_model_run(&model);
        uint32_t t4 = MTIME_LO;
        unsigned differ = 0;
        for (unsigned i = 0; i < W * H; i++)
            if (VIDEO_PIXEL(i) != model.fb[i])
                differ++;
        for (unsigned i = 0; i < W * H; i++)        /* wipe, so that the copy is seen to do the work */
            VIDEO_PIXEL(i) = 1;
        uint32_t t5 = MTIME_LO;
        for (unsigned i = 0; i < W * H; i++)
            VIDEO_PIXEL(i) = model.fb[i];
        uint32_t t6 = MTIME_LO;
        show();

        printf("frame %d: %d words, gpu ctrl %x, %d pixels drawn (model %d), %d pixels differ\n", frame, list.n,
               ctrl, count, model.count, differ);
        printf("frame %d cycles: setup %d, gpu %d, cpu %d, cpu copy %d\n", frame, t1 - t0, t2 - t1, t4 - t3,
               t6 - t5);
    }
    return 0;
}
