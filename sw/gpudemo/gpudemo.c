/* gpudemo.c - the demo's cube (sw/demo) drawn by the GPU, beside its
 * processor-drawn selves (roadmap G1; docs/GPU.md, "The demo's cube").
 *
 * Four of the demo's cube pictures, each drawn three times:
 *   1. by the GPU, from a command list: the background as one picture
 *      (BLIT), each face that is seen as two flat triangles;
 *   2. by the processor from the same list, with a rasteriser written for
 *      the processor (draw_list below): it works out each row's span from
 *      the triangle's three edge values and fills it. It must give the
 *      GPU's picture pixel for pixel, and the program checks that it does;
 *   3. by the demo's own code, untouched (demo.c is compiled into this
 *      program): its cube() into a picture in memory, then copied to the
 *      screen. Its faces are a pixel fatter along their edges than the
 *      GPU's, because its rule for an edge is another one (it rounds each
 *      edge to the nearest pixel on both sides; the GPU fills the pixels
 *      whose centres are inside). The program counts the pixels that
 *      differ, by kind: a face where the GPU has background; one face's
 *      colour where the GPU has another face's (the edge between two
 *      faces); anything else, of which there must be none. The test fixes
 *      those numbers.
 * Times are clock cycles from the SoC's timer; on the reference model of
 * the machine they are counts of instructions and mean nothing.
 */
#include "video.h"
#include "gpu_cmd.h"

/* The demo, as it is: its tables, its palette, its cube(). Its main
 * function comes along and is not called. */
#include "demo.c"

void plat_palette(int index, unsigned rgb444) { VIDEO_PALETTE(index) = rgb444; }
void plat_pixel(int index, int colour) { VIDEO_PIXEL(index) = (uint32_t)colour; }
void plat_blit(const uint8_t *pixels) { for (int i = 0; i < W * H; i++) VIDEO_PIXEL(i) = pixels[i]; }
void plat_present(void) { }
void plat_puts(const char *s) { (void)s; }

#define GPU_CTRL   REG32(0x20040000u)
#define GPU_LIST   REG32(0x20040004u)
#define GPU_COUNT  REG32(0x2004000cu)

#define FRAMES 4
static const uint8_t which[FRAMES] = {5, 11, 13, 27};    /* of the demo's 32: one face, three, two, three */    /* of the demo's 32 */

static uint32_t words[1 + 4 + 6 * 2 * GPU_TRI_WORDS];
static gpu_list list = {words, 0, sizeof words / sizeof words[0]};
static uint8_t  ground[W * H];          /* the demo's background, worked out once */
static uint8_t  gpu_shot[W * H];        /* the screen after the GPU */

/* The cube of the demo's frame as a list: this is cube() of demo.c with
 * its last line changed, from "fill this quadrilateral in memory" to "two
 * triangles for the GPU". A corner at pixel (x, y) is the centre of that
 * pixel. */
static void scene(int frame) {
    int a = frame * 8, b = frame * 8 + 24;
    int sa = isin(a), ca = icos(a), sb = isin(b), cb = icos(b);
    int m[3][3] = {
        { ca,                 0,   sa                },
        { (sb * sa) >> 14,    cb,  -((sb * ca) >> 14) },
        { -((cb * sa) >> 14), sb,  (cb * ca) >> 14   },
    };
    int sx[8], sy[8];
    for (int i = 0; i < 8; i++) {
        int vx = (i & 1) ? 1 : -1, vy = (i & 2) ? 1 : -1, vz = (i & 4) ? 1 : -1;
        int x = m[0][0] * vx + m[0][1] * vy + m[0][2] * vz;
        int y = m[1][0] * vx + m[1][1] * vy + m[1][2] * vz;
        int z = m[2][0] * vx + m[2][1] * vy + m[2][2] * vz;
        int depth = (9 << 13) + z;
        sx[i] = W / 2 + floor_div(x * 130, depth);
        sy[i] = H / 2 + floor_div(y * 130, depth);
    }
    list.n = 0;
    gpu_blit(&list, (uint32_t)ground, 0, 0, W, H, -1);
    for (int f = 0; f < 6; f++) {
        gpu_vertex c[4];
        for (int i = 0; i < 4; i++) {
            c[i].x = 16 * sx[face_corner[f][i]] + 8;
            c[i].y = 16 * sy[face_corner[f][i]] + 8;
            c[i].z = c[i].shade = 0;
            c[i].u = c[i].v = 0;
        }
        int turn = (c[1].x - c[0].x) * (c[2].y - c[0].y) - (c[2].x - c[0].x) * (c[1].y - c[0].y);
        if (turn <= 0)
            continue;
        int axis = f >> 1, sign = (f & 1) ? 1 : -1;
        int nx = sign * m[0][axis], ny = sign * m[1][axis], nz = sign * m[2][axis];
        int light = (-6 * nx - 9 * ny - 12 * nz) / 16;
        int shade = light <= 0 ? 0 : light >> 11;
        if (shade > 7) shade = 7;
        gpu_tri(&list, 0, &c[0], &c[1], &c[2], (unsigned)(8 + shade), 0, 0, 0, 0);
        gpu_tri(&list, 0, &c[0], &c[2], &c[3], (unsigned)(8 + shade), 0, 0, 0, 0);
    }
    gpu_end(&list);
}

/* The processor's rasteriser for what such a list holds: pictures without
 * a key and flat triangles without depth. Straight to the screen, as the
 * GPU draws. Returns 0 for a list it cannot draw.
 *
 * A triangle is the pixels of its box where none of the three edge values
 * is negative (docs/GPU.md). An edge value changes by the same amount for
 * every step to the right, so in a row each edge allows either the pixels
 * from some column on, or those up to some column, or all, or none: a
 * division gives the column, and the row's pixels are what all three
 * allow. */
static int draw_list(const uint32_t *p) {
    for (;;) {
        unsigned cmd = p[0] & 0xff;
        if (cmd == GPU_CMD_END)
            return 1;
        if (cmd == GPU_CMD_BLIT && !(p[0] & GPU_KEY)) {
            const uint8_t *src = (const uint8_t *)p[1];
            unsigned dx = p[2] & 0xffff, dy = p[2] >> 16, w = p[3] & 0x3ff, h = (p[3] >> 16) & 0x3ff;
            for (unsigned y = 0; y < h && dy + y < H; y++)
                for (unsigned x = 0; x < w && dx + x < W; x++)
                    VIDEO_PIXEL((dy + y) * W + dx + x) = src[y * w + x];
            p += 4;
        } else if (cmd == GPU_CMD_TRI && !(p[0] & 0xff00)) {
            int x0 = (int)(p[1] & 0xffff), y0 = (int)(p[1] >> 16);
            int x1 = (int)(p[2] & 0xffff), y1 = (int)(p[2] >> 16);
            uint32_t colour = (p[0] >> 16) & 15;
            int32_t e[3] = {(int32_t)p[3], (int32_t)p[6], (int32_t)p[9]};
            if (x1 > W - 1) x1 = W - 1;
            if (y1 > H - 1) y1 = H - 1;
            for (int y = y0; y <= y1; y++) {
                int lo = 0, hi = x1 - x0;
                for (int i = 0; i < 3; i++) {
                    int32_t v = e[i], right = (int32_t)p[4 + 3 * i];
                    if (right > 0) {
                        if (v < 0) {
                            int k = (int)((-v + right - 1) / right);    /* the first column where it is not negative */
                            if (k > lo) lo = k;
                        }
                    } else if (v < 0) {
                        hi = -1;                                        /* negative and not growing: none */
                    } else if (right < 0) {
                        int k = (int)(v / -right);                      /* the last column where it is not negative */
                        if (k < hi) hi = k;
                    }
                    e[i] = v + (int32_t)p[5 + 3 * i];
                }
                for (int x = lo; x <= hi; x++)
                    VIDEO_PIXEL(y * W + x0 + x) = colour;
            }
            p += GPU_TRI_WORDS;
        } else {
            return 0;
        }
    }
}

static void show(void) {
    putchar('\f');                          /* "picture complete" */
    while (UART_TXDATA & 0x80000000u) ;
    uint32_t f = VIDEO_FRAME;
    while (VIDEO_FRAME - f < 2) ;
}

static void wipe(void) {                    /* so that each way is seen to do all the work */
    for (unsigned i = 0; i < W * H; i++)
        VIDEO_PIXEL(i) = 0;
}

int main(void) {
    cube_palette();
    /* The background of the demo's cube pictures: what cube() computes
     * before it draws a face. */
    static const uint8_t dither[4] = {0, 2, 3, 1};
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            ground[y * W + x] = (uint8_t)(1 + (y * 24 / (H - 1) + dither[(x & 1) | ((y & 1) << 1)]) / 4);

    for (int n = 0; n < FRAMES; n++) {
        int frame = which[n];
        wipe();
        uint32_t t0 = MTIME_LO;
        scene(frame);
        uint32_t t1 = MTIME_LO;

        /* 1. The GPU. */
        GPU_LIST = (uint32_t)words;
        GPU_CTRL = 1;
        while (GPU_CTRL & 1) ;
        uint32_t t2 = MTIME_LO;
        uint32_t ctrl = GPU_CTRL, count = GPU_COUNT;
        show();
        for (unsigned i = 0; i < W * H; i++)
            gpu_shot[i] = (uint8_t)VIDEO_PIXEL(i);

        /* 2. The processor, the same list. */
        wipe();
        uint32_t t3 = MTIME_LO;
        int drawn = draw_list(words);
        uint32_t t4 = MTIME_LO;
        show();
        unsigned differ = 0;
        for (unsigned i = 0; i < W * H; i++)
            differ += VIDEO_PIXEL(i) != gpu_shot[i];

        /* 3. The demo's own cube. */
        wipe();
        uint32_t t5 = MTIME_LO;
        cube(frame);
        uint32_t t6 = MTIME_LO;
        plat_blit(back);
        uint32_t t7 = MTIME_LO;
        show();
        unsigned fatter = 0, between = 0, other = 0;
        for (unsigned i = 0; i < W * H; i++)
            if (back[i] != gpu_shot[i]) {
                if (back[i] >= 8 && gpu_shot[i] == ground[i]) fatter++;     /* a face where the GPU left the background */
                else if (back[i] >= 8 && gpu_shot[i] >= 8) between++;       /* two faces: whose pixel the edge is */
                else other++;
            }

        printf("frame %d: %d words, gpu ctrl %x, %d pixels drawn; the processor from the list: %s, %d pixels differ; "
               "the demo's own: %d pixels of faces more, %d of another face, %d others differ\n",
               frame, list.n, ctrl, count, drawn ? "drawn" : "NOT DRAWN", differ, fatter, between, other);
        printf("frame %d cycles: list %d, gpu %d, cpu %d, demo %d, demo copy %d\n", frame, t1 - t0, t2 - t1, t4 - t3,
               t6 - t5, t7 - t6);
    }
    return 0;
}
