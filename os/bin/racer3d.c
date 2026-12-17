/* racer3d - a 3D arcade racer drawn by GPU v2 (ROADMAP G2c, docs/OS.md
 * "The racer").
 *
 *   racer3d                 play: the race waits on the grid for the first
 *                           key and then runs by itself, one step of the
 *                           physics (an eighth of a second of the race)
 *                           for each picture, as fast as the machine
 *                           draws them, whether a key comes or not
 *   racer3d --step          one key, one step, one picture, as lamps: the
 *                           race stands still between two keys. This is
 *                           what the stored sessions type (a race that runs
 *                           by itself meets its keys at a picture that
 *                           depends on how long a picture takes)
 *   racer3d --demo <n>      it drives itself for n pictures, always the
 *                           same way, and reads no key
 * After each picture a form feed is sent ("this picture is complete").
 *
 *   w, up     gas               a, left    steer left
 *   s, down   brake             d, right   steer right
 *   p         textures affine or perspective-correct
 *   c         the camera behind the car or on its bumper
 *   r         start again       q          leave
 * With --step any other key lets the car roll for a step. After the finish
 * only r and q count; every other key is thrown away.
 *
 * A terminal sends no "key let go", so in the race that runs by itself a
 * key holds for a few pictures after its last byte (HOLD_GAS, HOLD_BRAKE,
 * HOLD_WHEEL): the gas long enough to bridge the pause before a keyboard
 * begins to repeat, the wheel shorter, so that a tap is a nudge. Who does
 * know when a key is let go (the web page) may say so with the key's
 * capital letter (W, S, A, D): the key then counts for one picture more
 * and no longer. So that it knows whom to tell, the program sends ESC [ ? 7 7 h
 * when it begins to take keys this way and ESC [ ? 7 7 l when it leaves (a
 * terminal ignores a private mode it does not know).
 *
 * Everything is integers. The world is in 1/256 m, x east, y up, z north.
 * The track is a closed curve through TRACK's points (a Catmull-Rom
 * spline, cut into NSEG pieces of 3 to 7 m), with a height at each. A car
 * is a place along it (piece, distance into the piece) and a distance to
 * the right of its middle; steering moves it sideways, a curve pushes it
 * outwards with its speed, the grass slows it. So a lap is a lap whatever
 * is steered, and the camera looks along the road.
 *
 * Three rivals start ahead on the grid, each with a lane and a top speed
 * below the player's; the player's place among the four is shown, and a
 * rival close ahead in the player's lane holds the player back. Arches
 * stand over the line and half way round, trees and pylons on the grass,
 * and mountains on the horizon turn with the camera.
 *
 * A picture: the pieces from the one the camera is over to DRAW further
 * on, the farthest first (the GPU's depth buffer is not used: what is
 * nearer is drawn later), each as five strips of two triangles: grass,
 * curb, asphalt, curb, grass. Corners are turned into the camera's space
 * here, every polygon is cut at the near plane and at a guard band three
 * screens wide (so that no corner leaves the sixteen bits the GPU takes,
 * and nothing wraps when the road passes under the camera), and what is
 * left goes to the GPU as triangles by their corners: TRI_VERTS, or for
 * the asphalt with `p` TRI_PERSP with 1/w at each corner. The GPU does the
 * set-up and the pixels (gpu/rtl/gpu2.v).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "font3x5.h"
#include "gpu_cmd.h"

#define W 160
#define H 120

/* Colours. */
enum { C_BLACK, C_SKY, C_ROAD, C_ROAD2, C_WHITE, C_RED, C_GRASS, C_GRASS2, C_YELLOW, C_CAR, C_CAR2,
       C_RIVAL, C_RIVAL2, C_HILL, C_TREE, C_GREY };
static const unsigned short palette[16] = {
    0x000, 0x6bf, 0x444, 0x555, 0xfff, 0xd22, 0x282, 0x3a3, 0xfd2, 0xf70, 0xa40,
    0x36f, 0x13a, 0x768, 0x152, 0xbbb,
};

/* ------------------------------------------------------------------ */
/* The track. */

#define NCTRL 16
#define SUB   16                    /* pieces between two of TRACK's points */
#define NSEG  (NCTRL * SUB)
#define M     256                   /* a metre */

/* x, z and height in metres. A closed circuit of 1,141 m, clockwise: north
 * along the start straight and up a hill, a long right-hander over its
 * top, down through an S into the valley, over a second rise with another
 * S, and back. No curve is tighter than 30 m (the grass's inner edge is 25
 * m from the middle: it must not fold), and no two stretches come
 * within 60 m of each other (pieces are drawn in the road's order, without
 * a depth buffer): scripts/racer_track.py checks this table, in `make
 * gfx-test`. */
static const short TRACK[NCTRL][3] = {
    {    0,    0,  0 }, {    0,   70,  1 }, {   11,  149,  6 }, {   78,  217, 11 },
    {  173,  225,  9 }, {  251,  170,  3 }, {  275,   79,  0 }, {  257,   27, -3 },
    {  273,  -66, -4 }, {  258, -123,  0 }, {  213, -155,  5 }, {  158, -150,  6 },
    {  106, -169,  3 }, {   53, -155,  0 }, {   18, -113, -1 }, {    8,  -58,  0 },
};

static int px[NSEG], py[NSEG], pz[NSEG];    /* the middle of the road where piece i begins */
static int tx[NSEG], tz[NSEG];              /* the road's direction there, length 1 << 14 */
static int seglen[NSEG];                    /* from point i to point i + 1 */
static int curve[NSEG];                     /* how far the direction turns at point i: its sine << 14, left positive */
static int track_len;
static int cum[NSEG];                       /* along the road from the line to point i */

#define HALF   (5 * M)              /* the asphalt's half width */
#define CURB   (HALF + M)           /* the curb's outer edge */
#define VERGE  (HALF + 20 * M)      /* the grass's */
#define OFFMAX (HALF + 7 * M)       /* as far out as a car gets */

static unsigned isqrt(unsigned v) {
    unsigned r = 0, bit = 1u << 30;
    while (bit > v) bit >>= 2;
    for (; bit; bit >>= 2) {
        if (v >= r + bit) { v -= r + bit; r = (r >> 1) + bit; }
        else r >>= 1;
    }
    return r;
}

static void track_build(void) {
    for (int c = 0; c < NCTRL; c++) {
        const short *p0 = TRACK[(c + NCTRL - 1) % NCTRL], *p1 = TRACK[c], *p2 = TRACK[(c + 1) % NCTRL],
                    *p3 = TRACK[(c + 2) % NCTRL];
        for (int j = 0; j < SUB; j++) {
            /* Catmull-Rom's weights at j / SUB, times 2 SUB^3 = 8192. */
            int j2 = j * j, j3 = j2 * j;
            int w0 = -j3 + 2 * SUB * j2 - SUB * SUB * j, w1 = 3 * j3 - 5 * SUB * j2 + 2 * SUB * SUB * SUB,
                w2 = -3 * j3 + 4 * SUB * j2 + SUB * SUB * j, w3 = j3 - SUB * j2;
            int i = c * SUB + j;
            px[i] = (w0 * p0[0] + w1 * p1[0] + w2 * p2[0] + w3 * p3[0]) / 32;
            pz[i] = (w0 * p0[1] + w1 * p1[1] + w2 * p2[1] + w3 * p3[1]) / 32;
            py[i] = (w0 * p0[2] + w1 * p1[2] + w2 * p2[2] + w3 * p3[2]) / 32;
        }
    }
    track_len = 0;
    for (int i = 0; i < NSEG; i++) {
        int n = (i + 1) % NSEG, b = (i + NSEG - 1) % NSEG;
        int dx = px[n] - px[i], dz = pz[n] - pz[i];
        seglen[i] = (int)isqrt((unsigned)(dx * dx + dz * dz));
        cum[i] = track_len;
        track_len += seglen[i];
        dx = px[n] - px[b]; dz = pz[n] - pz[b];
        int len = (int)isqrt((unsigned)(dx * dx + dz * dz));
        tx[i] = dx * 16384 / len;
        tz[i] = dz * 16384 / len;
    }
    for (int i = 0; i < NSEG; i++) {
        int b = (i + NSEG - 1) % NSEG;
        curve[i] = (tx[b] * tz[i] - tz[b] * tx[i]) >> 14;
    }
}

/* ------------------------------------------------------------------ */
/* Cars. */

#define LAPS   3
#define VMAX   1600                 /* 1/256 m a step: 50 m/s, 180 km/h */
#define VGRASS 500

struct car {
    int seg, off;                   /* the piece, and how far into it */
    int side;                       /* to the right of the road's middle */
    int v;                          /* a step */
    int lap;                        /* whole laps done */
    int dist;                       /* driven in all */
    int steer;                      /* -1, 0, 1: what the last key did, for the picture */
};

/* The rivals: each keeps to a lane and to a speed of its own, below the
 * player's best, and is pushed about by the curves as the player is. They
 * do not see each other or the player. */
#define NRIVAL 3
#define NCAR   (NRIVAL + 1)
static const short rival_lane[NRIVAL] = { -760, 760, -760 };
static const short rival_top[NRIVAL] = { 1150, 1250, 1350 };

static struct car me, rival[NRIVAL];
static int steps, finished;
static int persp = 1, bumper;

static void restart(void) {
    memset(&me, 0, sizeof me);
    me.seg = NSEG - 5;              /* the last on the grid, five pieces before the line */
    me.lap = -1;                    /* crossing it the first time begins lap 1 */
    for (int r = 0; r < NRIVAL; r++) {
        memset(&rival[r], 0, sizeof rival[r]);
        rival[r].seg = NSEG - 4 + r;
        rival[r].side = rival_lane[r];
        rival[r].lap = -1;
    }
    steps = 0;
    finished = 0;
}

/* How far a car has come since the line was first crossed (less than 0
 * before that), and the player's place among the four. */
static int progress(const struct car *c) { return c->lap * track_len + cum[c->seg] + c->off; }

static int place_now(void) {
    int p = 1;
    for (int r = 0; r < NRIVAL; r++)
        if (progress(&rival[r]) > progress(&me)) p++;
    return p;
}

/* One step for a car: forward by its speed, outwards in the curves. */
static void car_move(struct car *c) {
    int turned = 0;
    c->off += c->v;
    c->dist += c->v;
    while (c->off >= seglen[c->seg]) {
        c->off -= seglen[c->seg];
        if (++c->seg == NSEG) { c->seg = 0; c->lap++; }
        turned += curve[c->seg];
    }
    c->side += turned * c->v / 25600;
    if (c->side > OFFMAX) c->side = OFFMAX;
    if (c->side < -OFFMAX) c->side = -OFFMAX;
    int out = c->side < 0 ? -c->side : c->side;
    if (out > CURB && c->v > VGRASS) c->v -= (c->v - VGRASS) / 4 + 1;
}

/* key: w (gas), s (brake) or anything else (roll); wheel: a, d or anything else. */
static void step(int key, int wheel) {
    me.steer = 0;
    if (key == 'w') me.v += 100;
    else if (key == 's') me.v -= 250;
    else me.v -= me.v / 40;
    if (wheel == 'a' || wheel == 'd') {
        me.steer = wheel == 'a' ? -1 : 1;
        if (me.v) me.side += me.steer * (60 + me.v / 12);
    }
    if (me.v > VMAX) me.v = VMAX;
    if (me.v < 0) me.v = 0;
    for (int r = 0; r < NRIVAL; r++) {
        struct car *c = &rival[r];
        c->v += 90;
        if (c->v > rival_top[r]) c->v = rival_top[r];
        /* Back to its lane, with the wheel the player has. */
        int d = rival_lane[r] - c->side, reach = 60 + c->v / 12;
        c->steer = 0;
        if (d > 40) { c->side += d > reach ? reach : d; c->steer = 1; }
        if (d < -40) { c->side += -d > reach ? -reach : d; c->steer = -1; }
        car_move(c);
    }
    car_move(&me);
    /* Close behind a rival (4.5 m from middle to middle; a car is 3.6 m
     * long and 1.6 wide): no faster than it, and a little less. The
     * fastest the player closes on a rival is 1.8 m a step. */
    for (int r = 0; r < NRIVAL; r++) {
        int gap = progress(&rival[r]) - progress(&me), apart = rival[r].side - me.side;
        if (gap > 0 && gap < 1150 && apart > -420 && apart < 420 && me.v > rival[r].v - 60)
            me.v = rival[r].v > 60 ? rival[r].v - 60 : 0;
    }
    steps++;
    if (me.lap >= LAPS) finished = 1;
}

/* ------------------------------------------------------------------ */
/* Pictures: textures and letters in this program's memory. A texture must
 * lie in one page (the kernel's driver asks that), so each is put at the
 * start of a page of a block that has room for it wherever it begins. */

static uint8_t  tex_block[3 * 4096];
static uint8_t *tex_road, *tex_line;        /* 64 x 64 each */
static uint8_t  letter[95][15];

static void pictures(void) {
    tex_road = (uint8_t *)(((uint32_t)tex_block + 4095) & ~4095u);
    tex_line = tex_road + 4096;
    unsigned r = 12345;
    for (int y = 0; y < 64; y++)
        for (int x = 0; x < 64; x++) {
            r = r * 1103515245u + 12345u;
            int c = (r >> 16) % 7 == 0 ? C_ROAD2 : C_ROAD;          /* a grain in the asphalt */
            if (x == 3 || x == 4 || x == 59 || x == 60) c = C_WHITE; /* the lines at its edges */
            if ((x == 31 || x == 32) && y >= 16 && y < 48) c = C_YELLOW; /* and the dashes in the middle */
            tex_road[y * 64 + x] = (uint8_t)c;
            tex_line[y * 64 + x] = (uint8_t)(((x >> 3) + (y >> 4)) & 1 ? C_WHITE : C_BLACK);   /* start and finish */
        }
    for (int ch = 0; ch < 95; ch++)
        for (int i = 0; i < 15; i++) letter[ch][i] = (uint8_t)((font3x5[ch] >> (14 - i)) & 1 ? C_WHITE : 0);
}

/* ------------------------------------------------------------------ */
/* From the world to the GPU's list. */

#define LIST_WORDS 20000
static uint32_t list_words[LIST_WORDS];
static gpu_list list = { list_words, 0, LIST_WORDS };
static int      list_full;

#define NEAR  192                   /* the near plane: 0.75 m */
#define GUARD 3                     /* corners are kept within GUARD times the distance, sideways and up and down */
#define FOCAL 120                   /* pixels: a point 1 m to the side at 1 m is 120 pixels from the middle */
#define CX    80
static int cy;                      /* the horizon's row */
#define DRAW  34                    /* pieces drawn */
#define TEXTURED 14                 /* of them, with the asphalt's texture: beyond, its pixels are smaller than its dashes */

/* A corner in the camera's space: x right, y up, z forward (1/256 m), and
 * its place in a texture (1/256 texel). */
struct vtx { int x, y, z, u, v; };

static int cam_x, cam_y, cam_z;     /* where the camera is */
static int cam_tx, cam_tz;          /* and looks: length 1 << 14 */

/* Where plane p has a corner: 0 or more is inside. */
static int inside(const struct vtx *a, int p) {
    switch (p) {
    case 0:  return a->z - NEAR;
    case 1:  return GUARD * a->z + a->x;
    case 2:  return GUARD * a->z - a->x;
    case 3:  return GUARD * a->z + a->y;
    default: return GUARD * a->z - a->y;
    }
}

/* The polygon in[0..n) cut by plane p into out. A corner made on an edge
 * is worked out from the edge's inner end to its outer one, whichever way
 * round the polygon has them, so that two polygons with an edge in common
 * get the same new corner and no gap. */
static int cut(const struct vtx *in, int n, struct vtx *out, int p) {
    int m = 0;
    for (int i = 0; i < n; i++) {
        const struct vtx *a = &in[i], *b = &in[i + 1 == n ? 0 : i + 1];
        int ga = inside(a, p), gb = inside(b, p);
        if (ga >= 0) out[m++] = *a;
        if ((ga >= 0) != (gb >= 0)) {
            if (ga < 0) { const struct vtx *t = a; a = b; b = t; int g = ga; ga = gb; gb = g; }
            int t = (int)(((unsigned)ga << 12) / (unsigned)(ga - gb));     /* 0 to 4095 of 4096, from the inner end */
            struct vtx *o = &out[m++];
            o->x = a->x + (b->x - a->x) * t / 4096;
            o->y = a->y + (b->y - a->y) * t / 4096;
            o->z = a->z + (b->z - a->z) * t / 4096;
            o->u = a->u + (b->u - a->u) * t / 4096;
            o->v = a->v + (b->v - a->v) * t / 4096;
            if (p == 0) o->z = NEAR;                                /* exactly, whatever the rounding */
        }
    }
    return m;
}

/* A polygon (convex, 3 or 4 corners, in the camera's space) to the list:
 * flat in a colour, or with a texture (64 x 64) if tex is not 0. With cull, only if its
 * corners are clockwise on the screen (what is seen from outside, of a
 * box whose faces are given that way round). */
static void polygon(const struct vtx *corner, int n, int colour, const uint8_t *tex, int cull) {
    struct vtx a[12], b[12];
    const struct vtx *p = corner;
    int all = 1;
    for (int i = 0; i < n; i++)
        for (int k = 0; k < 5; k++) all &= inside(&corner[i], k) >= 0;
    if (!all) {
        memcpy(a, corner, (unsigned)n * sizeof *corner);
        for (int k = 0; k < 5 && n; k++) {
            n = cut(k & 1 ? b : a, n, k & 1 ? a : b, k);
        }
        if (n < 3) return;
        p = b;                      /* five cuts: a to b, b to a, a to b, b to a, a to b */
    }
    int sx[12], sy[12];
    unsigned q[12];
    for (int i = 0; i < n; i++) {
        sx[i] = 16 * CX + p[i].x * (16 * FOCAL) / p[i].z;
        sy[i] = 16 * cy - p[i].y * (16 * FOCAL) / p[i].z;
        q[i] = (unsigned)(65536 * NEAR) / (unsigned)p[i].z;        /* 65536 / w, with w 1 at the near plane */
    }
    if (cull) {
        int area = (sx[1] - sx[0]) * (sy[2] - sy[0]) - (sy[1] - sy[0]) * (sx[2] - sx[0]);
        for (int i = 2; area == 0 && i + 1 < n; i++)
            area = (sx[i] - sx[0]) * (sy[i + 1] - sy[0]) - (sy[i] - sy[0]) * (sx[i + 1] - sx[0]);
        if (area <= 0) return;
    }
    for (int i = 1; i + 1 < n; i++) {
        int c[3];
        c[0] = 0; c[1] = i; c[2] = i + 1;
        int with_q = tex && persp;
        int cw = with_q ? 5 : 4;
        uint32_t *o = gpu_room(&list, with_q ? GPU_TRI_PERSP_WORDS : GPU_TRI_VERTS_WORDS);
        if (!o) { list_full = 1; return; }
        o[0] = (with_q ? GPU_CMD_TRI_PERSP : GPU_CMD_TRI_VERTS) | (tex ? GPU_TRI_TEX : 0) | (uint32_t)colour << 16;
        for (int k = 0; k < 3; k++) {
            int j = c[k];
            o[1 + cw * k] = gpu_xy((unsigned)sx[j], (unsigned)sy[j]);
            o[2 + cw * k] = 0;
            if (with_q) {
                /* u / w and v / w, 16.16: u is in 1/256 texel and q is 65536 / w. */
                o[3 + cw * k] = (uint32_t)((p[j].u * (int)(q[j] >> 3)) >> 5);
                o[4 + cw * k] = (uint32_t)((p[j].v * (int)(q[j] >> 3)) >> 5);
                o[5 + cw * k] = q[j];
            } else {
                o[3 + cw * k] = tex ? (uint32_t)p[j].u << 8 : 0;
                o[4 + cw * k] = tex ? (uint32_t)p[j].v << 8 : 0;
            }
        }
        o[1 + cw * 3] = (uint32_t)tex;
        o[2 + cw * 3] = tex ? 6 | 6 << 4 : 0;
    }
}

/* A point of the world in the camera's space. */
static void to_camera(int x, int y, int z, struct vtx *o) {
    int dx = x - cam_x, dz = z - cam_z;
    o->x = (dx * cam_tz - dz * cam_tx) >> 14;       /* the camera's right is (tz, -tx) */
    o->z = (dx * cam_tx + dz * cam_tz) >> 14;
    o->y = y - cam_y;
    o->u = o->v = 0;
}

/* Where a car is in the world: its place, the road's direction there and
 * how steeply the road climbs (<< 14). */
static void place(int seg, int off, int side, int *x, int *y, int *z, int *dx, int *dz, int *slope) {
    int n = (seg + 1) % NSEG, f = off * 256 / seglen[seg];          /* 0 to 255 of 256 along the piece */
    int ax = tx[seg] + (tx[n] - tx[seg]) * f / 256, az = tz[seg] + (tz[n] - tz[seg]) * f / 256;
    int len = (int)isqrt((unsigned)(ax * ax + az * az));
    ax = ax * 16384 / len;
    az = az * 16384 / len;
    *x = px[seg] + (px[n] - px[seg]) * f / 256 + ((side * az) >> 14);
    *z = pz[seg] + (pz[n] - pz[seg]) * f / 256 - ((side * ax) >> 14);
    *y = py[seg] + (py[n] - py[seg]) * f / 256;
    *dx = ax;
    *dz = az;
    *slope = (py[n] - py[seg]) * 16384 / seglen[seg];
}

/* The six corners across the road at point i, in the camera's space. */
static const int across[6] = { -VERGE, -CURB, -HALF, HALF, CURB, VERGE };
static void section(int i, struct vtx *o) {
    struct vtx mid;
    to_camera(px[i], py[i], pz[i], &mid);
    /* The road's right there, (tz, -tx), in the camera's space. */
    int rx = (tz[i] * cam_tz + tx[i] * cam_tx) >> 14, rz = (tz[i] * cam_tx - tx[i] * cam_tz) >> 14;
    for (int j = 0; j < 6; j++) {
        o[j].x = mid.x + ((across[j] * rx) >> 14);
        o[j].z = mid.z + ((across[j] * rz) >> 14);
        o[j].y = mid.y;
        o[j].u = o[j].v = 0;
    }
    o[0].y -= M / 2;                /* the grass falls away a little from the road */
    o[5].y -= M / 2;
}

/* A box of a car: from (x0, y0, z0) to (x1, y1, z1) in the car's own
 * space (right, up, forward), its top, back and sides in three colours.
 * The car is at (wx, wy, wz) and points along (fx, fz), climbing slope. */
static void box(int wx, int wy, int wz, int fx, int fz, int slope, int x0, int y0, int z0, int x1, int y1, int z1,
                int top, int back, int flank) {
    struct vtx c[8], f[4];
    for (int i = 0; i < 8; i++) {
        int lx = i & 1 ? x1 : x0, ly = i & 2 ? y1 : y0, lz = i & 4 ? z1 : z0;
        to_camera(wx + ((lx * fz + lz * fx) >> 14), wy + ly + ((lz * slope) >> 14), wz + ((-lx * fx + lz * fz) >> 14), &c[i]);
    }
    /* Each face clockwise seen from outside: front, left, right, top,
     * back, and the underside (of a car never seen, of an arch's beam it is). */
    static const unsigned char face[6][4] = {
        { 7, 6, 4, 5 }, { 6, 2, 0, 4 }, { 3, 7, 5, 1 }, { 6, 7, 3, 2 }, { 2, 3, 1, 0 }, { 0, 1, 5, 4 },
    };
    for (int k = 0; k < 6; k++) {
        for (int i = 0; i < 4; i++) f[i] = c[face[k][i]];
        polygon(f, 4, k == 3 ? top : k == 4 ? back : flank, 0, 1);
    }
}

static void car_draw(const struct car *c, int body, int dark) {
    int x, y, z, fx, fz, slope;
    place(c->seg, c->off, c->side, &x, &y, &z, &fx, &fz, &slope);
    /* The nose turned a little the way it is steered. */
    int rx = fz, rz = -fx;
    fx += c->steer * rx / 6;
    fz += c->steer * rz / 6;
    struct vtx s[4];
    static const short shadow[4][2] = { { -230, -480 }, { -230, 480 }, { 230, 480 }, { 230, -480 } };
    for (int i = 0; i < 4; i++) {
        int lx = shadow[i][0], lz = shadow[i][1];
        to_camera(x + ((lx * fz + lz * fx) >> 14), y + 8 + ((lz * slope) >> 14), z + ((-lx * fx + lz * fz) >> 14), &s[i]);
    }
    polygon(s, 4, C_BLACK, 0, 0);
    box(x, y, z, fx, fz, slope, -205, 50, -460, 205, 180, 460, body, dark, dark);
    box(x, y, z, fx, fz, slope, -165, 180, -300, 165, 300, 90, body, C_GREY, C_BLACK);
    /* The rear lights, a hand's breadth behind the body. */
    box(x, y, z, fx, fz, slope, -190, 120, -466, -110, 160, -460, C_RED, C_RED, C_RED);
    box(x, y, z, fx, fz, slope, 110, 120, -466, 190, 160, -460, C_RED, C_RED, C_RED);
}

/* The cars whose back end is in piece i, the farthest first. */
static const unsigned char car_body[NCAR] = { C_CAR, C_RIVAL, C_WHITE, C_YELLOW };
static const unsigned char car_dark[NCAR] = { C_CAR2, C_RIVAL2, C_GREY, C_CAR2 };
static void cars_draw(int i) {
    int drawn = 0;
    for (;;) {
        int best = -1, far = -1;
        for (int n = 0; n < NCAR; n++) {
            const struct car *c = n ? &rival[n - 1] : &me;
            if (((drawn >> n) & 1) || (n == 0 && bumper)) continue;
            if ((c->off < 470 ? (c->seg + NSEG - 1) % NSEG : c->seg) != i) continue;
            int d = c->seg == i ? c->off : seglen[i] + c->off;
            if (d > far) { far = d; best = n; }
        }
        if (best < 0) return;
        drawn |= 1 << best;
        car_draw(best ? &rival[best - 1] : &me, car_body[best], car_dark[best]);
    }
}

/* What stands at point i of the track: an arch over the road at the line
 * and half way round, a tree or a pylon on the grass at some others.
 * Everything is boxes along the road's direction there, and a tree's crown
 * a pyramid. `side` is to the right of the road's middle. */
static void pyramid(int wx, int wy, int wz, int fx, int fz, int half, int y0, int y1, int light, int dark) {
    struct vtx b[4], apex, f[3];
    for (int k = 0; k < 4; k++) {
        int lx = k == 1 || k == 2 ? half : -half, lz = k >= 2 ? half : -half;
        to_camera(wx + ((lx * fz + lz * fx) >> 14), wy + y0, wz + ((-lx * fx + lz * fz) >> 14), &b[k]);
    }
    to_camera(wx, wy + y1, wz, &apex);
    for (int k = 0; k < 4; k++) {
        f[0] = b[(k + 1) & 3]; f[1] = b[k]; f[2] = apex;      /* clockwise seen from outside */
        polygon(f, 3, k & 1 ? light : dark, 0, 1);
    }
}

static void scenery(int i) {
    int fx = tx[i], fz = tz[i], m = i & 15;
    if (i == 0 || i == NSEG / 2) {
        int beam = i == 0 ? C_RED : C_YELLOW;
        box(px[i], py[i], pz[i], fx, fz, 0, -CURB - 130, 0, -50, -CURB - 50, 1300, 50, C_GREY, C_GREY, C_WHITE);
        box(px[i], py[i], pz[i], fx, fz, 0, CURB + 50, 0, -50, CURB + 130, 1300, 50, C_GREY, C_GREY, C_WHITE);
        box(px[i], py[i], pz[i], fx, fz, 0, -CURB - 130, 1100, -50, CURB + 130, 1300, 50, C_WHITE, beam, C_BLACK);
    }
    if (m != 2 && m != 6 && m != 10 && m != 14) return;
    int side = m == 2 ? -10 * M : m == 10 ? 11 * M : m == 6 ? 8 * M : -8 * M;
    int x = px[i] + ((side * fz) >> 14), z = pz[i] - ((side * fx) >> 14), y = py[i] - M / 8;
    if (m == 2 || m == 10) {
        box(x, y, z, fx, fz, 0, -50, 0, -50, 50, 400, 50, C_CAR2, C_CAR2, C_BLACK);
        pyramid(x, y, z, fx, fz, 330, 330, 1250, C_GRASS2, C_TREE);
    } else {
        box(x, y, z, fx, fz, 0, -40, 0, -40, 40, 1500, 40, C_GREY, C_GREY, C_WHITE);
        box(x, y, z, fx, fz, 0, -70, 1500, -70, 70, 1620, 70, C_RED, C_RED, C_RED);
    }
}

/* Mountains on the horizon: sixteen peaks at the points of the compass,
 * infinitely far (they turn with the camera and do not come nearer), each
 * a triangle from its neighbours' feet to its top, so that they make a
 * range. A direction in the camera's space takes the place of a corner. */
static const short compass[16][2] = {
    { 16384, 0 }, { 15137, 6270 }, { 11585, 11585 }, { 6270, 15137 }, { 0, 16384 }, { -6270, 15137 },
    { -11585, 11585 }, { -15137, 6270 }, { -16384, 0 }, { -15137, -6270 }, { -11585, -11585 }, { -6270, -15137 },
    { 0, -16384 }, { 6270, -15137 }, { 11585, -11585 }, { 15137, -6270 },
};
static const unsigned char peak[16] = { 9, 14, 7, 12, 16, 8, 11, 15, 6, 13, 10, 17, 8, 12, 15, 7 };  /* height, % of the distance */
static void mountains(void) {
    for (int k = 0; k < 16; k++) {
        struct vtx t[3];
        for (int j = 0; j < 3; j++) {
            const short *d = compass[(k + 15 + j) & 15];
            t[j].x = (d[0] * cam_tz - d[1] * cam_tx) >> 14;
            t[j].z = (d[0] * cam_tx + d[1] * cam_tz) >> 14;
            t[j].y = j == 1 ? 164 * peak[k] : 0;
            t[j].u = t[j].v = 0;
        }
        polygon(t, 3, k & 1 ? C_TREE : C_HILL, 0, 0);
    }
}

static void text(int x, int y, const char *s) {
    for (; *s && x + 3 <= W; s++, x += FONT_W)
        if (*s > 32 && *s < 127) list_full |= !gpu_blit(&list, (uint32_t)letter[*s - 32], (unsigned)x, (unsigned)y, 3, 5, 0);
}

static void picture(void) {
    list.n = 0;
    list_full = 0;

    /* The camera: on the bumper, or 6.5 m behind the car and above it. */
    int seg = me.seg, off = me.off, up = 180, slope;
    if (!bumper) {
        up = 560;
        off -= 6 * M + M / 2;
        while (off < 0) { seg = (seg + NSEG - 1) % NSEG; off += seglen[seg]; }
    }
    place(seg, off, bumper ? me.side : me.side * 3 / 4, &cam_x, &cam_y, &cam_z, &cam_tx, &cam_tz, &slope);
    cam_y += up;
    cy = bumper ? 52 : 44;

    /* The sky, and the land as far as the eye reaches. */
    gpu_fill(&list, GPU_FILL_COLOUR, 0, 0, W - 1, (unsigned)cy - 1, C_SKY, 0);
    gpu_fill(&list, GPU_FILL_COLOUR, 0, (unsigned)cy, W - 1, H - 1, C_GRASS, 0);
    mountains();

    /* The road, the farthest piece first. */
    struct vtx far[6], near[6], quad[4];
    section((seg + DRAW) % NSEG, far);
    for (int k = DRAW - 1; k >= 0; k--) {
        int i = (seg + k) % NSEG;
        section(i, near);
        static const unsigned char strip[5] = { 0, 4, 1, 3, 2 };    /* grass, grass, curb, curb, asphalt */
        for (int n = 0; n < 5; n++) {
            int j = strip[n];
            quad[0] = near[j]; quad[1] = far[j]; quad[2] = far[j + 1]; quad[3] = near[j + 1];
            if (j == 2) {
                quad[1].v = quad[2].v = 64 * 256;
                quad[2].u = quad[3].u = 64 * 256;
                polygon(quad, 4, C_ROAD, i == 0 ? tex_line : k < TEXTURED ? tex_road : 0, 0);
            } else {
                polygon(quad, 4, j == 1 || j == 3 ? (i & 1 ? C_RED : C_WHITE) : ((i >> 1) & 1 ? C_GRASS2 : C_GRASS), 0, 0);
            }
        }
        /* A car after the piece its back end is in: a nearer piece, drawn
         * later, would cover it. Then what stands at the piece's near end. */
        cars_draw(i);
        scenery(i);
        memcpy(far, near, sizeof far);
    }

    /* Speed, lap, place among the cars, and the two modes. */
    char line[48];
    int lap = me.lap < 0 ? 1 : me.lap >= LAPS ? LAPS : me.lap + 1;
    gpu_fill(&list, GPU_FILL_COLOUR, 0, 0, W - 1, 6, C_BLACK, 0);
    snprintf(line, sizeof line, "%3dKM/H LAP %d/%d POS %d/%d %s %s", me.v * 9 / 80, lap, LAPS, place_now(), NCAR,
             persp ? "PERSP" : "AFFINE", bumper ? "BUMPER" : "CHASE");
    text(1, 1, line);
    if (finished) {
        gpu_fill(&list, GPU_FILL_COLOUR, 26, 28, 135, 36, C_BLACK, 0);
        text(30, 30, "FINISHED: R AGAIN, Q LEAVE");
    }
    gpu_end(&list);
}

static int fb_was, mode_was;

static void leave(void) {
    consctl(CONS_SETMODE, mode_was);
    if (fb_was == 1) consctl(CONS_FB, 1);
}

static void show(void) {
    picture();
    if (list_full || gpu(list_words, list.n) < 0) {
        leave();
        fprintf(stderr, "racer3d: the GPU did not take the picture\n");
        exit(1);
    }
    putchar('\f');
    fflush(stdout);
}

static int key(void) {
    unsigned char c;
    if (read(0, &c, 1) != 1) return 'q';
    if (c != 27) return c;
    /* An arrow key: ESC [ A, B, C or D. */
    if (read(0, &c, 1) != 1 || c != '[' || read(0, &c, 1) != 1) return 0;
    return c == 'A' ? 'w' : c == 'B' ? 's' : c == 'C' ? 'd' : c == 'D' ? 'a' : 0;
}

/* What the demo presses for its picture n of all: gas, and the wheel when
 * the car is off the middle; the two switches at fixed places. */
static int demo_key(int n, int all) {
    if (n == all / 3 || n == all / 2) return 'p';
    if (n == 2 * all / 3 || n == 5 * all / 6) return 'c';
    int out = me.side < 0 ? -me.side : me.side;
    if (out > 2 * M || (out > M / 2 && (n & 1))) return me.side > 0 ? 'a' : 'd';
    return 'w';
}

/* The race that runs by itself (ROADMAP G2d). How many pictures a key
 * holds after its last byte; at the ten to twenty pictures a second this
 * machine draws, the gas bridges the half second before a keyboard begins
 * to repeat. */
#define HOLD_GAS   8
#define HOLD_BRAKE 6
#define HOLD_WHEEL 3
static int hold_gas, hold_brake, hold_wheel, wheel_way;

/* One key of the running race. Returns 'q' or 'r' for those, else 0. */
static int live_key(int c) {
    switch (c) {
    case 'w': hold_gas = HOLD_GAS; hold_brake = 0; break;
    case 's': hold_brake = HOLD_BRAKE; hold_gas = 0; break;
    case 'a': case 'd': wheel_way = c; hold_wheel = HOLD_WHEEL; break;
    /* Let go: the key counts for the next picture and no longer. */
    case 'W': if (hold_gas) hold_gas = 1; break;
    case 'S': if (hold_brake) hold_brake = 1; break;
    case 'A': case 'D': if (hold_wheel && wheel_way == (c | 32)) hold_wheel = 1; break;
    case 'p': persp = !persp; break;
    case 'c': bumper = !bumper; break;
    case 'q': case 'r': return c;
    }
    return 0;
}

static int live(void) {
    printf("\033[?77h");
    for (;;) {
        restart();
        hold_gas = hold_brake = hold_wheel = 0;
        show();
        /* On the grid until the first key; then a step for every picture,
         * with the keys that have come since the last one. */
        int c = live_key(key());
        while (!c) {
            if (finished) {
                /* Only r and q count now: anything else is thrown away. */
                do c = key(); while (c != 'r' && c != 'q');
                break;
            }
            step(hold_gas ? 'w' : hold_brake ? 's' : 0, hold_wheel ? wheel_way : 0);
            if (hold_gas) hold_gas--;
            if (hold_brake) hold_brake--;
            if (hold_wheel) hold_wheel--;
            show();
            while (!c && consctl(CONS_AVAIL, 0) > 0) c = live_key(key());
        }
        if (c != 'r') break;
    }
    printf("\033[?77l");
    return 0;
}

int main(int argc, char **argv) {
    int demo = 0, by_step = argc == 2 && strcmp(argv[1], "--step") == 0;
    if (argc == 3 && strcmp(argv[1], "--demo") == 0) demo = atoi(argv[2]);
    if (argc != 1 && !by_step && demo <= 0) { fprintf(stderr, "usage: racer3d [--step | --demo <pictures>]\n"); return 2; }
    volatile unsigned *pix = fbmap();
    if (pix == (void *)-1) { fprintf(stderr, "racer3d: this machine has no video device\n"); return 1; }
    if (!demo && !isatty(0)) { fprintf(stderr, "racer3d: needs the console\n"); return 1; }
    /* A triangle without area by its corners: GPU v2 draws nothing, and on
     * any other machine the kernel says no. */
    static const gpu_vertex nowhere = { 0, 0, 0, 0, 0, 0 };
    gpu_tri_verts(&list, 0, &nowhere, &nowhere, &nowhere, 0, 0, 0, 0, 0);
    if (gpu(list_words, list.n) != 0) {
        fprintf(stderr, "racer3d: this machine's GPU has no triangles by their corners (it needs GPU v2)\n");
        return 1;
    }
    track_build();
    pictures();
    volatile unsigned *reg = (volatile unsigned *)FB_UREG;
    fb_was = consctl(CONS_FB, 0);
    mode_was = consctl(CONS_GETMODE, 0);
    consctl(CONS_SETMODE, CONS_RAW);
    for (int i = 0; i < 16; i++) reg[16 + i] = palette[i];

    if (!demo && !by_step) live();
    else {
        restart();
        show();
        for (int n = 1; !demo || n < demo; n++) {
            int c = demo ? demo_key(n, demo) : key();
            if (c == 'q') break;
            if (c == 'r') restart();
            else if (!finished) {
                if (c == 'p') persp = !persp;
                if (c == 'c') bumper = !bumper;
                step(c, c);
            }
            /* After the finish a key that is neither r nor q is thrown away
             * (the picture is sent again: one key, one form feed). */
            show();
        }
    }
    leave();
    int lap = me.lap < 0 ? 0 : me.lap;
    if (finished) printf("racer3d: %d laps of %d m in %d steps, place %d of %d\n", LAPS, track_len / M, steps, place_now(), NCAR);
    else printf("racer3d: %d m in %d steps, %d lap%s of %d done, place %d of %d\n", me.dist / M, steps, lap,
                lap == 1 ? "" : "s", LAPS, place_now(), NCAR);
    return 0;
}
