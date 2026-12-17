/* gpu.c - the GPU's driver: command lists from programs (docs/GPU.md,
 * docs/OS.md "The GPU").
 *
 * The GPU reads physical memory and checks nothing: a list is wherever
 * its LIST register points, and a BLIT or a textured triangle reads bytes
 * at whatever address the list names and turns them into pixels, which
 * any program can read back (fbmap). So a program never gives the GPU a
 * list. It gives one to the kernel (the system call gpu), and the kernel
 * writes the list the GPU sees:
 *
 *   - The words are copied, a command at a time, into a page of the
 *     kernel's. What the GPU runs cannot be changed after it was checked.
 *   - FILL and COPY name no memory and go through as they are.
 *   - BLIT names a picture in the caller's memory. Its pages need not be
 *     next to each other in physical memory, so the BLIT becomes one BLIT
 *     for each run of whole rows in one page, and one for each part of a
 *     row that straddles two; every address is looked up in the caller's
 *     page table (uva2ka) and must be memory the caller may read. Only
 *     the bytes of pixels that reach the screen are asked for, as the GPU
 *     reads only those.
 *   - TRI with a texture: the texture must lie in one page (so at most
 *     4096 texels, 64 x 64), for the same reason and because a texel's
 *     address cannot be split up as a picture's rows can. Without a
 *     texture the address word is not passed on.
 *   - TRI_VERTS and TRI_PERSP (GPU v2, gpu/rtl/gpu2.v: a triangle by its
 *     corners): the texture as TRI's. Their corners may lie anywhere in
 *     their sixteen bits; what they cost is counted from the box the GPU
 *     will visit, which is at most the screen. The machine's GPU may be
 *     G1, which does not know them: the first time a list has one, the
 *     GPU is asked (a TRI_VERTS without area, which GPU v2 reads and draws
 *     nothing for, and G1 answers with its error bit), and on G1 such a
 *     list is refused with -2 where the command stands, with nothing of
 *     what the page then held drawn. A machine whose programs use only
 *     G1's commands is never asked.
 *   - A command number the GPU does not know, or a command cut off by the
 *     end of the list, is refused.
 *
 * The page is run whenever it is full or holds about a time slice of
 * drawing, and the kernel waits for the GPU before it does anything else:
 * while the GPU is busy the processor's access to the pixels is held
 * (docs/SOC.md), and the console must not walk into that. Addresses are
 * looked up just before the page they are in is run, and nothing else
 * runs in between, so the memory they name is still the caller's. Between
 * two pages the processor is given up if the drawing was long, so one
 * program's list cannot keep the others out for more than a few slices
 * (a single COPY may take a million cycles: ten).
 *
 * If a command is refused, those before it have been drawn or not,
 * depending on where the pages ended: as with the GPU's own errors,
 * nothing is promised about the picture.
 */
#include "kernel.h"

#define GPU_KVA     (DEV_BASE + 2 * MEGA + 0x40000)     /* physical 0x2004_0000 */
#define GPU_REG     ((volatile uint32_t *)GPU_KVA)
#define GPU_CTRL    0
#define GPU_LIST    1
#define GPU_COUNT   3
#define CTRL_BUSY   1u
#define CTRL_ERROR  2u

#define CMD_END   0u
#define CMD_FILL  1u
#define CMD_COPY  2u
#define CMD_BLIT  3u
#define CMD_TRI   4u
#define CMD_VERTS 5u                /* GPU v2 */
#define CMD_PERSP 6u
#define TRI_WORDS 26u
#define TRI_TEX   (1u << 9)
#define SETUP_COST 1400u            /* clock cycles GPU v2 takes to set a triangle up (docs/GPU.md: 1,367) */

#define PAGE_WORDS  (PGSIZE / 4)
#define SLICE_COST  100000u         /* pixels (about clock cycles) before the page is run */

static int present = -1;

static int gpu_present(void) {
    if (present < 0) {
        uint32_t v;
        present = fb_present() && kprobe(&GPU_REG[GPU_CTRL], &v);
    }
    return present;
}

/* Whether the GPU has TRI_VERTS and TRI_PERSP: asked once, when a program
 * first uses one. The GPU is idle here (run waits for it). */
static int v2 = -1;

static int gpu_v2(void) {
    if (v2 < 0) {
        static uint32_t trial[16];                      /* corners all 0: no area; then END */
        trial[0] = CMD_VERTS;
        GPU_REG[GPU_LIST] = (uint32_t)trial;
        GPU_REG[GPU_CTRL] = 1;
        while (GPU_REG[GPU_CTRL] & CTRL_BUSY) { }
        v2 = !(GPU_REG[GPU_CTRL] & CTRL_ERROR);
    }
    return v2;
}

struct job {
    struct proc *p;
    uint32_t    *page;              /* the list the GPU is given */
    uint32_t     n;                 /* words in it */
    uint32_t     cost;              /* pixels its commands may visit */
    uint32_t     pixels;            /* written so far, by the pages already run */
};

/* Run what is in the page. 0, or -1 if the GPU reports an error. */
static int run(struct job *j) {
    if (!j->n) return 0;
    j->page[j->n] = CMD_END;
    GPU_REG[GPU_LIST] = (uint32_t)j->page;
    GPU_REG[GPU_CTRL] = 1;
    while (GPU_REG[GPU_CTRL] & CTRL_BUSY) { }
    j->pixels += GPU_REG[GPU_COUNT];
    j->n = 0;
    if (GPU_REG[GPU_CTRL] & CTRL_ERROR) return -1;
    if (j->cost >= SLICE_COST) {
        j->cost = 0;
        yield();
        if (j->p->killed) return -1;
    }
    return 0;
}

/* Room for a command of n words (and the END after it), with cost added. */
static uint32_t *room(struct job *j, uint32_t n, uint32_t cost) {
    if ((j->n + n + 1 > PAGE_WORDS || j->cost >= SLICE_COST) && run(j) < 0) return 0;
    uint32_t *w = j->page + j->n;
    j->n += n;
    j->cost += cost;
    return w;
}

/* The physical address of n bytes at uva, which must be in one page of
 * memory that the caller may read; 0 if they are not. */
static uint32_t readable(struct proc *p, uint32_t uva, uint32_t n) {
    if (n > PGSIZE - (uva & (PGSIZE - 1))) return 0;
    uint32_t pa = (uint32_t)uva2ka(p, uva, 0);
    return pa >= RAM_BASE ? pa : 0;                     /* not a device's page either */
}

static int blit(struct job *j, const uint32_t *c) {
    uint32_t addr = c[1], dx = c[2] & 0xffff, dy = c[2] >> 16;
    uint32_t w = c[3] & 0x3ff, h = (c[3] >> 16) & 0x3ff;
    if (!w || !h || dx >= FB_W || dy >= FB_H) return 0; /* no pixel reaches the screen */
    uint32_t vw = w < FB_W - dx ? w : FB_W - dx;        /* of each row, what does */
    if (h > FB_H - dy) h = FB_H - dy;
    for (uint32_t row = 0; row < h; ) {
        uint32_t a = addr + row * w, left = PGSIZE - (a & (PGSIZE - 1));
        uint32_t rows = 1;
        if (vw == w && left >= w) {
            /* Whole rows, as many as this page has. */
            rows = left / w;
            if (rows > h - row) rows = h - row;
            uint32_t pa = readable(j->p, a, rows * w), *o;
            if (!pa || !(o = room(j, 4, rows * w))) return -1;
            o[0] = c[0]; o[1] = pa; o[2] = dx | (dy + row) << 16; o[3] = w | rows << 16;
        } else {
            /* One row, in the pieces the pages cut it into. */
            for (uint32_t i = 0; i < vw; ) {
                uint32_t n = PGSIZE - ((a + i) & (PGSIZE - 1));
                if (n > vw - i) n = vw - i;
                uint32_t pa = readable(j->p, a + i, n), *o;
                if (!pa || !(o = room(j, 4, n))) return -1;
                o[0] = c[0]; o[1] = pa; o[2] = (dx + i) | (dy + row) << 16; o[3] = n | 1u << 16;
                i += n;
            }
        }
        row += rows;
    }
    return 0;
}

/* The pixels of the box from the corner in word a to the one in word b. */
static uint32_t box(uint32_t a, uint32_t b) {
    uint32_t x0 = a & 0xffff, y0 = a >> 16, x1 = b & 0xffff, y1 = b >> 16;
    if (x1 >= FB_W) x1 = FB_W - 1;
    if (y1 >= FB_H) y1 = FB_H - 1;
    return x0 > x1 || y0 > y1 ? 0 : (x1 - x0 + 1) * (y1 - y0 + 1);
}

/* The pixels GPU v2 visits for a triangle with its corners at c[1],
 * c[1 + cw] and c[1 + 2 cw] (x and y, signed sixteenths of a pixel,
 * anywhere): the box of the pixels whose centres can be inside, cut to
 * the screen, as tri_setup of gpu/model/gpu_model.c has it. */
static uint32_t corners_box(const uint32_t *c, uint32_t cw) {
    int32_t x0 = 32767, y0 = 32767, x1 = -32768, y1 = -32768;
    for (uint32_t i = 0; i < 3; i++) {
        int32_t x = (int32_t)(c[1 + cw * i] << 16) >> 16, y = (int32_t)c[1 + cw * i] >> 16;
        if (x < x0) x0 = x;
        if (x > x1) x1 = x;
        if (y < y0) y0 = y;
        if (y > y1) y1 = y;
    }
    x0 = (x0 + 7) >> 4; y0 = (y0 + 7) >> 4;             /* rounded down, also below 0 */
    x1 = (x1 - 8) >> 4; y1 = (y1 - 8) >> 4;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > (int32_t)FB_W - 1) x1 = (int32_t)FB_W - 1;
    if (y1 > (int32_t)FB_H - 1) y1 = (int32_t)FB_H - 1;
    return x0 > x1 || y0 > y1 ? 0 : (uint32_t)((x1 - x0 + 1) * (y1 - y0 + 1));
}

/* The system call: draw the list of nwords words at ulist, up to its END
 * or its last word. Returns the number of pixels written, -1, or -2 for a
 * command of GPU v2 on a machine whose GPU is G1. */
int gpu_draw(struct proc *p, uint32_t ulist, uint32_t nwords) {
    static const uint8_t words[7] = { 1, 4, 4, 4, TRI_WORDS, 15, 18 };
    if (!gpu_present() || nwords > GPU_MAX_WORDS) return -1;
    struct job j = { p, kalloc(), 0, 0, 0 };
    if (!j.page) return -1;
    int r = -1;
    uint32_t c[TRI_WORDS], *o;
    for (uint32_t at = 0; ; ) {
        if (at == nwords) { r = 0; break; }
        if (copyin(p, c, ulist + 4 * at, 4) < 0) break;
        uint32_t cmd = c[0] & 0xff;
        if (cmd == CMD_END) { r = 0; break; }
        if (cmd > CMD_PERSP || words[cmd] > nwords - at) break;
        if (cmd >= CMD_VERTS && !gpu_v2()) { r = -2; break; }
        if (copyin(p, c + 1, ulist + 4 * at + 4, 4 * (words[cmd] - 1u)) < 0) break;
        at += words[cmd];
        if (cmd == CMD_BLIT) {
            if (blit(&j, c) < 0) break;
            continue;
        }
        uint32_t cost = cmd == CMD_COPY ? (c[3] & 0x3ff) * ((c[3] >> 16) & 0x3ff) :
                        cmd == CMD_VERTS ? corners_box(c, 4) : cmd == CMD_PERSP ? corners_box(c, 5) : box(c[1], c[2]);
        if (cmd >= CMD_TRI) {
            /* Three cycles a pixel; seventeen where a texel's place is divided for (docs/GPU.md). */
            cost *= cmd == CMD_PERSP && (c[0] & TRI_TEX) ? 17 : 3;
            if (cmd != CMD_TRI) cost += SETUP_COST;
            uint32_t t = words[cmd] - 2u;               /* the texture's address; its size is the word after */
            if (c[0] & TRI_TEX) {
                c[t] = readable(p, c[t], 1u << ((c[t + 1] & 15) + ((c[t + 1] >> 4) & 15)));
                if (!c[t]) break;
            } else {
                c[t] = 0;
            }
        }
        if (!(o = room(&j, words[cmd], cost))) break;
        memcpy(o, c, 4 * words[cmd]);
    }
    if (r == 0) r = run(&j);
    kfree(j.page);
    return r < 0 ? r : (int)(j.pixels & 0x7fffffffu);
}
