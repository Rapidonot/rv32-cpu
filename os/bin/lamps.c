/* lamps - LAMPLIGHTER, a game for the framebuffer.
 *
 * The rules are in lamps_logic.h. This file is the screen and the keys.
 *
 *   h j k l, or the arrow keys    walk left, down, up, right
 *   x or space                    set down a lamp
 *   r                             start the level again
 *   q                             leave
 *
 *   lamps -g                      the same game, drawn by the GPU
 *
 * The town is 20 x 13 cells of 8 x 8 pixels; below it two lines of text in
 * the system's font. The picture is built in memory and only the pixels
 * that changed are written to the device (fbmap). After every key the
 * game sends a form feed on the console, "this picture is complete": a
 * terminal ignores it, and the tests take their pictures then. There is no
 * clock in the game, so the same keys always give the same pictures.
 *
 * With -g nothing is built in memory: every picture is a command list for
 * the GPU (the system call gpu; gpu_cmd.h), drawn from scratch: a fill for
 * the night, a picture of 8 x 8 for every cell of ground or wall, pictures
 * with a key colour for the lamps and the people, and one of 3 x 5 with a
 * key for every letter. The pictures must be the same, pixel for pixel,
 * as without -g: the tests type the same keys at both and compare.
 *
 * The console's drawing on the framebuffer is switched off while the game
 * has the screen and back on (an empty screen) when it leaves.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "font3x5.h"
#include "lamps_logic.h"
#include "gpu_cmd.h"

#define W 160
#define H 120
#define CELL 8

/* Colours (palette indices). */
enum { C_VOID, C_DARK, C_LIT, C_WALL, C_WALL2, C_FLAME, C_POST, C_TEXT, C_COAT, C_FACE, C_SHADE, C_EYE,
       C_LIT2, C_DARK2, C_TITLE, C_WHITE };
static const unsigned short palette[16] = {
    0x000, 0x113, 0xb95, 0x446, 0x557, 0xfe4, 0x741, 0xccc, 0x29c, 0xfca, 0x516, 0xf33,
    0xa84, 0x224, 0xfd5, 0xfff,
};

/* 8 x 8 pictures: a letter per pixel, '.' is the ground showing through. */
static const char *const pic_lamp[8] = {
    "...yy...",
    "..yyyy..",
    "..yyyy..",
    "...yy...",
    "...pp...",
    "...pp...",
    "...pp...",
    "..pppp..",
};
static const char *const pic_you[8] = {
    "..cccc..",
    "...ff...",
    "...ff...",
    "..cccc..",
    ".cccccc.",
    "..cccc..",
    "..c..c..",
    "..c..c..",
};
static const char *const pic_shade[8] = {
    "..ssss..",
    ".ssssss.",
    ".sesses.",
    ".ssssss.",
    ".ssssss.",
    ".ssssss.",
    ".s.ss.s.",
    "........",
};
static const char *const pic_wall[8] = {
    "wwwWwwww",
    "wwwWwwww",
    "WWWWWWWW",
    "wwwwwwWw",
    "wwwwwwWw",
    "WWWWWWWW",
    "wwwWwwww",
    "wwwWwwww",
};

static unsigned char next[W * H], shown[W * H];
static volatile unsigned *pix;

/* With -g: the list being built, and what its pictures are made from.
 * Colour 0 is the key: no picture and no letter has it. */
static int      with_gpu;
static int      fb_was, mode_was;       /* the console as the game found it */
static uint32_t list_words[6000];
static gpu_list list = { list_words, 0, 6000 };
static int      list_full;
static uint8_t  tile[4][64];            /* lamp, you, shade, wall */
static uint8_t  ground[2][64];          /* dark, lit: with their cobbles */
static uint8_t  letter[2][95][15];      /* in C_TEXT and in C_TITLE */

static void fill(int x0, int y0, int w, int h, int c) {
    if (with_gpu) {
        list_full |= !gpu_fill(&list, GPU_FILL_COLOUR, (unsigned)x0, (unsigned)y0, (unsigned)(x0 + w - 1),
                               (unsigned)(y0 + h - 1), (unsigned)c, 0);
        return;
    }
    for (int y = y0; y < y0 + h; y++) memset(next + y * W + x0, c, (size_t)w);
}

static int colour_of(char c) {
    switch (c) {
    case 'y': return C_FLAME;
    case 'p': return C_POST;
    case 'c': return C_COAT;
    case 'f': return C_FACE;
    case 's': return C_SHADE;
    case 'e': return C_EYE;
    case 'w': return C_WALL;
    case 'W': return C_WALL2;
    }
    return -1;
}

static const char *const *const tiles[4] = { pic_lamp, pic_you, pic_shade, pic_wall };

/* What the GPU's pictures are: the same letters-per-pixel and the same
 * font, as bytes, with the key colour where nothing is drawn. */
static void gpu_pictures(void) {
    for (int t = 0; t < 4; t++)
        for (int i = 0; i < 64; i++) {
            int c = colour_of(tiles[t][i / 8][i % 8]);
            tile[t][i] = (uint8_t)(c < 0 ? 0 : c);
        }
    memset(ground[0], C_DARK, 64);
    memset(ground[1], C_LIT, 64);
    ground[0][2 * 8 + 5] = ground[0][6 * 8 + 1] = C_DARK2;
    ground[1][2 * 8 + 5] = ground[1][6 * 8 + 1] = C_LIT2;
    for (int ch = 0; ch < 95; ch++)
        for (int i = 0; i < 15; i++) {
            int on = font3x5[ch] >> (14 - i) & 1;
            letter[0][ch][i] = (uint8_t)(on ? C_TEXT : 0);
            letter[1][ch][i] = (uint8_t)(on ? C_TITLE : 0);
        }
}

static void picture(int cx, int cy, const char *const rows[8]) {
    if (with_gpu) {
        int t = 0;
        while (tiles[t] != rows) t++;
        list_full |= !gpu_blit(&list, (uint32_t)tile[t], (unsigned)(cx * CELL), (unsigned)(cy * CELL), 8, 8, 0);
        return;
    }
    for (int y = 0; y < 8; y++)
        for (int x = 0; x < 8; x++) {
            int c = colour_of(rows[y][x]);
            if (c >= 0) next[(cy * CELL + y) * W + cx * CELL + x] = (unsigned char)c;
        }
}

static void text(int x, int y, const char *s, int colour) {
    if (y < 0 || y + 5 > H) return;
    for (; *s && x + 3 <= W; s++, x += FONT_W) {
        if (*s < 32 || *s > 126 || x < 0) continue;
        if (with_gpu) {
            if (*s != ' ')
                list_full |= !gpu_blit(&list, (uint32_t)letter[colour == C_TITLE][*s - 32], (unsigned)x, (unsigned)y,
                                       3, 5, 0);
            continue;
        }
        unsigned bits = font3x5[*s - 32];
        for (int r = 0; r < 5; r++)
            for (int c = 0; c < 3; c++)
                if (bits >> (14 - 3 * r - c) & 1) next[(y + r) * W + x + c] = (unsigned char)colour;
    }
}

static void centred(int y, const char *s, int colour) {
    text((W - (int)strlen(s) * FONT_W) / 2, y, s, colour);
}

/* Write what changed, then say the picture is complete. */
static void show(void) {
    if (with_gpu) {
        if (list_full || gpu(list_words, list.n) < 0) {
            consctl(CONS_SETMODE, mode_was);
            if (fb_was == 1) consctl(CONS_FB, 1);
            fprintf(stderr, "lamps: the GPU did not take the picture\n");
            exit(1);
        }
        list.n = 0;
    }
    for (int i = 0; with_gpu == 0 && i < W * H; i++)
        if (next[i] != shown[i]) { pix[i] = next[i]; shown[i] = next[i]; }
    putchar('\f');
    fflush(stdout);
}

static void draw_town(const struct lamps *g, const char *message) {
    char line[48];
    fill(0, 0, W, H, C_VOID);
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) {
            if (g->wall[y][x] == 2) continue;
            if (g->wall[y][x]) { picture(x, y, pic_wall); continue; }
            if (with_gpu) {
                list_full |= !gpu_blit(&list, (uint32_t)ground[g->lit[y][x] != 0], (unsigned)(x * CELL),
                                       (unsigned)(y * CELL), 8, 8, -1);
            } else {
                fill(x * CELL, y * CELL, CELL, CELL, g->lit[y][x] ? C_LIT : C_DARK);
                /* Cobbles: two stones a cell. */
                next[(y * CELL + 2) * W + x * CELL + 5] = next[(y * CELL + 6) * W + x * CELL + 1] =
                    g->lit[y][x] ? C_LIT2 : C_DARK2;
            }
            if (g->lamp[y][x]) picture(x, y, pic_lamp);
        }
    for (int i = 0; i < g->nshades; i++)
        if (g->alive[i]) picture(g->sx[i], g->sy[i], pic_shade);
    picture(g->px, g->py, pic_you);
    snprintf(line, sizeof line, "LEVEL %d  LAMPS %d  DARK %d  MOVES %d", g->level + 1, g->left, g->dark, g->moves);
    text(2, 106, line, C_TEXT);
    text(2, 113, message, C_TITLE);
}

static void draw_page(const char *title, const char *const lines[], int n) {
    fill(0, 0, W, H, C_VOID);
    centred(14, title, C_TITLE);
    fill(40, 22, 80, 1, C_FLAME);
    for (int i = 0; i < n; i++) centred(32 + 8 * i, lines[i], C_TEXT);
}

static int key(void) {
    unsigned char c;
    if (read(0, &c, 1) != 1) return 'q';
    if (c != 27) return c;
    /* An arrow key: ESC [ A, B, C or D. */
    if (read(0, &c, 1) != 1 || c != '[' || read(0, &c, 1) != 1) return 0;
    return c == 'A' ? 'k' : c == 'B' ? 'j' : c == 'C' ? 'l' : c == 'D' ? 'h' : 0;
}

int main(int argc, char **argv) {
    static struct lamps g;
    static const char *const title[] = {
        "The town is dark. Light it.",
        "",
        "A lamp lights the street around",
        "it. Shades come for you through",
        "the dark; light is the end of them.",
        "",
        "h j k l or arrows: walk",
        "x or space: set down a lamp",
        "r: start the level again   q: leave",
        "",
        "Press a key.",
    };
    pix = fbmap();
    if (pix == (void *)-1) { fprintf(stderr, "lamps: this machine has no video device\n"); return 1; }
    if (!isatty(0)) { fprintf(stderr, "lamps: needs the console\n"); return 1; }
    if (argc > 1) {
        if (strcmp(argv[1], "-g") != 0) { fprintf(stderr, "usage: lamps [-g]\n"); return 2; }
        if (gpu(list_words, 0) != 0) { fprintf(stderr, "lamps: this machine has no GPU\n"); return 1; }
        with_gpu = 1;
        gpu_pictures();
    }
    volatile unsigned *reg = (volatile unsigned *)FB_UREG;
    int was = fb_was = consctl(CONS_FB, 0), mode = mode_was = consctl(CONS_GETMODE, 0);
    consctl(CONS_SETMODE, CONS_RAW);
    for (int i = 0; i < 16; i++) reg[16 + i] = palette[i];
    memset(shown, 0xff, sizeof shown);

    int all_lit = 0, c;
    lamps_start(&g);
    draw_page("LAMPLIGHTER", title, 11);
    show();
    c = key();
    while (c != 'q') {
        const char *message = "h j k l walk  x lamp  r again  q leave";
        if (g.state == L_CAUGHT) message = "A shade has you. Press a key.";
        else if (g.state == L_CLEAR) message = "Every street is lit. Press a key.";
        else if (!g.left && g.dark) message = "No lamps left: r starts again.";
        draw_town(&g, message);
        show();
        c = key();
        if (c == 'q') break;
        if (g.state == L_CAUGHT || c == 'r') {
            lamps_load(&g, g.level);
        } else if (g.state == L_CLEAR) {
            if (g.level + 1 == NLEVELS) { all_lit = 1; break; }
            lamps_load(&g, g.level + 1);
        } else {
            lamps_key(&g, c == 'k' ? K_UP : c == 'h' ? K_LEFT : c == 'l' ? K_RIGHT : c == 'j' ? K_DOWN :
                          c == 'x' || c == ' ' ? K_LAMP : K_NONE);
        }
    }
    if (all_lit) {
        char l1[48], l2[48];
        snprintf(l1, sizeof l1, "%d moves.", g.moves);
        snprintf(l2, sizeof l2, "Caught %d time%s.", g.caught, g.caught == 1 ? "" : "s");
        const char *const end[] = { "Every street of the town is lit.", "", l1, l2, "", "Press a key." };
        draw_page("GOOD NIGHT", end, 6);
        show();
        key();
    }
    consctl(CONS_SETMODE, mode);
    if (was == 1) consctl(CONS_FB, 1);
    printf("lamps: %s level %d of %d, %d moves, caught %d time%s\n", all_lit ? "all lit after" : "left in",
           g.level + 1, NLEVELS, g.moves, g.caught, g.caught == 1 ? "" : "s");
    return 0;
}
