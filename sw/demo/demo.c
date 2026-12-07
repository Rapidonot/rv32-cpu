/* demo.c - the showpiece: a zoom into the Mandelbrot set, then a spinning
 * shaded cube, on the SoC's 160 x 120 framebuffer of sixteen colours.
 *
 * Written for this project. Integer arithmetic only, and nothing that
 * depends on the machine, so that the same source compiled on a computer
 * (host/plat_host.c) must produce exactly the pictures the simulated SoC
 * shows; scripts/demo.py checks that.
 *
 * DEMO_FOREVER (compile-time): repeat without end, for the board. Without
 * it the program shows MANDEL_FRAMES + CUBE_FRAMES pictures and exits. */
#include "plat.h"

#ifndef MANDEL_FRAMES
#define MANDEL_FRAMES 16
#endif
#ifndef CUBE_FRAMES
#define CUBE_FRAMES 32
#endif

/* ------------------------------------------------------------ Mandelbrot */

/* Fixed point with 25 fraction bits: numbers up to 64, which the squares
 * of an escaping point stay below. A product is the high word of the
 * 64-bit product (one MULH instruction) shifted into place. */
#define FRAC 25
static inline int32_t fmul(int32_t a, int32_t b) {
    return (int32_t)((uint32_t)(((int64_t)a * b) >> 32) << (32 - FRAC));
}

/* Fifteen colours in a ring, for iteration counts; colour 0 is the set. */
static const uint16_t ring[15] = {
    0x015, 0x029, 0x04c, 0x17e, 0x4af, 0x8df, 0xcff, 0xffd,
    0xfd8, 0xfa3, 0xe70, 0xb40, 0x720, 0x402, 0x104,
};

static void mandel_palette(int shift) {
    plat_palette(0, 0x000);
    for (int i = 0; i < 15; i++)
        plat_palette(1 + (i + shift) % 15, ring[i]);
}

static void mandelbrot(int frame) {
    /* The point zoomed into, -0.74364 + 0.13183i, and the distance between
     * two pixels: 0.02 at first, 0.72 times the previous for every
     * frame. */
    const int32_t centre_r = -24952554, centre_i = 4423470;
    int32_t step = 671089;
    for (int i = 0; i < frame; i++)
        step = (int32_t)(((int64_t)step * 184) >> 8);
    int limit = 48 + 6 * frame;

    mandel_palette(frame);
    int32_t ci = centre_i - (H / 2) * step;
    for (int y = 0; y < H; y++, ci += step) {
        int32_t cr = centre_r - (W / 2) * step;
        for (int x = 0; x < W; x++, cr += step) {
            int32_t zr = 0, zi = 0;
            int n = 0;
            for (; n < limit; n++) {
                int32_t r2 = fmul(zr, zr), i2 = fmul(zi, zi);
                if ((uint32_t)r2 + (uint32_t)i2 > (4u << FRAC))
                    break;
                zi = 2 * fmul(zr, zi) + ci;
                zr = r2 - i2 + cr;
            }
            plat_pixel(y * W + x, n == limit ? 0 : 1 + n % 15);
        }
    }
}

/* ------------------------------------------------------------------ cube */

/* sin(2 pi i / 256) * 16384 for the first quarter. */
static const int16_t quarter[65] = {
    0, 402, 804, 1205, 1606, 2006, 2404, 2801,
    3196, 3590, 3981, 4370, 4756, 5139, 5520, 5897,
    6270, 6639, 7005, 7366, 7723, 8076, 8423, 8765,
    9102, 9434, 9760, 10080, 10394, 10702, 11003, 11297,
    11585, 11866, 12140, 12406, 12665, 12916, 13160, 13395,
    13623, 13842, 14053, 14256, 14449, 14635, 14811, 14978,
    15137, 15286, 15426, 15557, 15679, 15791, 15893, 15986,
    16069, 16143, 16207, 16261, 16305, 16340, 16364, 16379,
    16384,
};

static int isin(int a) {
    a &= 255;
    if (a < 64)  return quarter[a];
    if (a < 128) return quarter[128 - a];
    if (a < 192) return -quarter[a - 128];
    return -quarter[256 - a];
}
static int icos(int a) { return isin(a + 64); }

static uint8_t back[W * H];         /* the picture being drawn */
static int16_t span_lo[H], span_hi[H];

/* Division that rounds toward minus infinity, so that an edge is the same
 * whichever end it is walked from. */
static int floor_div(int a, int b) {
    int q = a / b;
    return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q;
}

/* Record where the edge (x0,y0)-(x1,y1) crosses each row. */
static void edge(int x0, int y0, int x1, int y1) {
    if (y0 > y1) { int t = x0; x0 = x1; x1 = t; t = y0; y0 = y1; y1 = t; }
    for (int y = y0; y <= y1; y++) {
        if (y < 0 || y >= H) continue;
        int x = (y1 == y0) ? x0 : x0 + floor_div((x1 - x0) * (y - y0) * 2 + (y1 - y0), 2 * (y1 - y0));
        if (x < span_lo[y]) span_lo[y] = (int16_t)x;
        if (x > span_hi[y]) span_hi[y] = (int16_t)x;
        if (y1 == y0) {
            if (x1 < span_lo[y]) span_lo[y] = (int16_t)x1;
            if (x1 > span_hi[y]) span_hi[y] = (int16_t)x1;
        }
    }
}

static void quad(const int px[4], const int py[4], int colour) {
    int top = py[0], bottom = py[0];
    for (int i = 1; i < 4; i++) {
        if (py[i] < top) top = py[i];
        if (py[i] > bottom) bottom = py[i];
    }
    if (top < 0) top = 0;
    if (bottom >= H) bottom = H - 1;
    for (int y = top; y <= bottom; y++) { span_lo[y] = W; span_hi[y] = -1; }
    for (int i = 0; i < 4; i++)
        edge(px[i], py[i], px[(i + 1) & 3], py[(i + 1) & 3]);
    for (int y = top; y <= bottom; y++) {
        int lo = span_lo[y] < 0 ? 0 : span_lo[y];
        int hi = span_hi[y] >= W ? W - 1 : span_hi[y];
        for (int x = lo; x <= hi; x++)
            back[y * W + x] = (uint8_t)colour;
    }
}

/* Corners (bit 0: x, bit 1: y, bit 2: z; 0 = -1, 1 = +1) of each face,
 * counter-clockwise seen from outside, and the axis and sign of its
 * normal. */
static const uint8_t face_corner[6][4] = {
    {0, 2, 6, 4}, {1, 5, 7, 3},     /* x = -1, x = +1 */
    {0, 4, 5, 1}, {2, 3, 7, 6},     /* y = -1, y = +1 */
    {0, 1, 3, 2}, {4, 6, 7, 5},     /* z = -1, z = +1 */
};

static void cube_palette(void) {
    static const uint16_t colours[16] = {
        0x000,
        0x013, 0x124, 0x135, 0x146, 0x257, 0x368, 0x479,    /* background, top to bottom */
        0x310, 0x520, 0x730, 0x940, 0xb50, 0xd71, 0xf93, 0xfc6, /* faces, dark to light */
    };
    for (int i = 0; i < 16; i++)
        plat_palette(i, colours[i]);
}

static void cube(int frame) {
    /* Background: seven bands blended by a 2 x 2 dither. */
    static const uint8_t dither[4] = {0, 2, 3, 1};
    for (int y = 0; y < H; y++) {
        int v = y * 24 / (H - 1);
        for (int x = 0; x < W; x++)
            back[y * W + x] = (uint8_t)(1 + (v + dither[(x & 1) | ((y & 1) << 1)]) / 4);
    }

    /* Rotation: first about the y axis by a, then about the x axis by b.
     * The columns of the matrix are where the three axes go; 2.14 fixed
     * point. */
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
        /* The eye is 4.5 away on the z axis. */
        int depth = (9 << 13) + z;
        sx[i] = W / 2 + floor_div(x * 130, depth);
        sy[i] = H / 2 + floor_div(y * 130, depth);
    }

    for (int f = 0; f < 6; f++) {
        int px[4], py[4];
        for (int i = 0; i < 4; i++) {
            px[i] = sx[face_corner[f][i]];
            py[i] = sy[face_corner[f][i]];
        }
        /* A face seen from behind goes round the other way: skip it. */
        int turn = (px[1] - px[0]) * (py[2] - py[0]) - (px[2] - px[0]) * (py[1] - py[0]);
        if (turn <= 0)
            continue;
        /* Brightness: the normal against a light from the upper left, in
         * front. */
        int axis = f >> 1, sign = (f & 1) ? 1 : -1;
        int nx = sign * m[0][axis], ny = sign * m[1][axis], nz = sign * m[2][axis];
        int light = (-6 * nx - 9 * ny - 12 * nz) / 16;      /* up to about 16384 */
        int shade = light <= 0 ? 0 : light >> 11;
        if (shade > 7) shade = 7;
        quad(px, py, 8 + shade);
    }
}

/* ------------------------------------------------------------------ main */

int demo_main(void) {
    int frames = 0;
    do {
        plat_puts("demo: Mandelbrot");
        for (int f = 0; f < MANDEL_FRAMES; f++, frames++) {
            mandelbrot(f);
            plat_present();
        }
        plat_puts("demo: cube");
        cube_palette();
        for (int f = 0; f < CUBE_FRAMES; f++, frames++) {
            cube(f);
            plat_blit(back);
            plat_present();
        }
#ifdef DEMO_FOREVER
    } while (1);
#else
    } while (0);
#endif
    plat_puts("demo: done");
    return frames == MANDEL_FRAMES + CUBE_FRAMES ? 0 : 1;
}
