/* lamps - LAMPLIGHTER, a game for the framebuffer.
 *
 * The rules are in lamps_logic.h. This file is the screen and the keys.
 *
 *   h j k l, or the arrow keys    walk left, down, up, right
 *   x or space                    set down a lamp
 *   r                             start the level again
 *   q                             leave
 *
 * The town is 20 x 13 cells of 8 x 8 pixels; below it two lines of text in
 * the system's font. The picture is built in memory and only the pixels
 * that changed are written to the device (fbmap). After every key the
 * game sends a form feed on the console, "this picture is complete": a
 * terminal ignores it, and the tests take their pictures then. There is no
 * clock in the game, so the same keys always give the same pictures.
 *
 * The console's drawing on the framebuffer is switched off while the game
 * has the screen and back on (an empty screen) when it leaves.
 */
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "font3x5.h"
#include "lamps_logic.h"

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

static void fill(int x0, int y0, int w, int h, int c) {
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

static void picture(int cx, int cy, const char *const rows[8]) {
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
    for (int i = 0; i < W * H; i++)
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
            fill(x * CELL, y * CELL, CELL, CELL, g->lit[y][x] ? C_LIT : C_DARK);
            /* Cobbles: two stones a cell. */
            next[(y * CELL + 2) * W + x * CELL + 5] = next[(y * CELL + 6) * W + x * CELL + 1] =
                g->lit[y][x] ? C_LIT2 : C_DARK2;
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

int main(void) {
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
    volatile unsigned *reg = (volatile unsigned *)FB_UREG;
    int was = consctl(CONS_FB, 0), mode = consctl(CONS_GETMODE, 0);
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
