/* fbcon.c - the console as a terminal drawn in pixels, and the video
 * device for programs.
 *
 * The SoC's video device (docs/SOC.md) is a framebuffer of 160 x 120
 * pixels of four bits behind a palette. With the font of
 * os/include/font3x5.h, whose cells are 4 x 6 pixels, that is a terminal
 * of 20 lines of 40 characters. When it is switched on (consctl CONS_FB;
 * `fbcon on` at the shell, or the file /etc/fbcon when the system starts)
 * everything the console prints is drawn there as well as sent to the
 * UART. It understands what the system's own programs send: printing
 * characters, newline, carriage return, backspace, tab, and the escape
 * sequences of os/bin/edit.c (clear, cursor position, erase to end of
 * line, reverse video on and off). Anything else is not drawn.
 *
 * The kernel keeps the text (cell[][]) and draws from it, so that
 * scrolling redraws only the cells that change, and the whole screen can
 * be painted again (control-L at the console) after a program that drew
 * on the framebuffer itself.
 *
 * A program gets the device with fbmap(): the pixels and the registers
 * appear in its address space at FB_UVA, as in physical memory. The pages
 * are the device's, not memory: fork passes them on as they are and
 * nothing is ever freed for them (vm.c). The last page of pixels is not
 * full; touching the rest of it is a bus error and ends the program.
 *
 * Whether the machine has the device is found out by reading its SIZE
 * register with the kernel's trap handler told to expect a failure
 * (kprobe). Only the 160 x 120 device is used.
 */
#include "kernel.h"
#include "font3x5.h"

#define VID_KVA     (DEV_BASE + 2 * MEGA)               /* physical 0x2000_0000 */
#define VID_PIX     ((volatile uint32_t *)VID_KVA)
#define VID_REG     ((volatile uint32_t *)(VID_KVA + 0x20000))
#define VID_PHYS    0x20000000u

#define COLS ((int)(FB_W / FONT_W))
#define ROWS ((int)(FB_H / FONT_H))
#define ATTR_REV 0x80

/* The console's colours: 0 is the paper and 7 the ink; the others are the
 * sixteen colours of an old PC, so that a program which only wants "red"
 * need not bring a palette. */
static const uint16_t palette[16] = {
    0x000, 0x00a, 0x0a0, 0x0aa, 0xa00, 0xa0a, 0xa50, 0xaaa,
    0x555, 0x55f, 0x5f5, 0x5ff, 0xf55, 0xf5f, 0xff5, 0xfff,
};

static int     present = -1;                /* -1: not looked for yet */
static int     on;
static uint8_t cell[ROWS][COLS];            /* the character, ATTR_REV for reverse video */
static int     row, col;                    /* the cursor; col == COLS: the line is full */
static uint8_t attr;
static int     esc;                         /* 0, 1 after ESC, 2 in ESC [ ... */
static int     arg[2], narg;

int fb_present(void) {
    if (present < 0) {
        uint32_t size;
        present = kprobe(&VID_REG[2], &size) && size == (FB_H << 16 | FB_W);
    }
    return present;
}

/* Where the cursor is shown: a full line keeps it on its last cell. */
static int cursor_col(void) { return col < COLS ? col : COLS - 1; }

/* The cursor is the bottom line of its cell, which no character uses.
 * Drawing is kept cheap, because it happens while bytes arrive: a
 * character costs 24 pixels and moving the cursor 8. */
static void underline(int r, int c) {
    uint32_t ink = cell[r][c] & ATTR_REV ? 0 : 7;
    uint32_t v = r == row && c == cursor_col() ? ink : 7 - ink;
    volatile uint32_t *p = VID_PIX + ((uint32_t)r * FONT_H + FONT_H - 1) * FB_W + (uint32_t)c * FONT_W;
    p[0] = v; p[1] = v; p[2] = v; p[3] = v;
}

static void draw(int r, int c) {
    uint8_t ch = cell[r][c] & 0x7f;
    uint32_t ink = cell[r][c] & ATTR_REV ? 0 : 7, paper = 7 - ink;
    uint32_t bits = ch >= 32 && ch < 127 ? font3x5[ch - 32] : 0;
    volatile uint32_t *p = VID_PIX + (uint32_t)r * FONT_H * FB_W + (uint32_t)c * FONT_W;
    for (int y = 0; y < FONT_H - 1; y++, p += FB_W, bits <<= 3) {
        p[0] = bits & 0x4000 ? ink : paper;
        p[1] = bits & 0x2000 ? ink : paper;
        p[2] = bits & 0x1000 ? ink : paper;
        p[3] = paper;
    }
    underline(r, c);
}

static void repaint(void) {
    for (int i = 0; i < 16; i++) VID_REG[16 + i] = palette[i];
    for (int r = 0; r < ROWS; r++)
        for (int c = 0; c < COLS; c++) draw(r, c);
}

static void clear(void) {
    memset(cell, ' ', sizeof cell);
    row = col = 0;
    attr = 0;
    esc = 0;
    repaint();
}

/* Move the cursor. */
static void move(int r, int c) {
    int r0 = row, c0 = cursor_col();
    row = r; col = c;
    underline(r0, c0);
    underline(row, cursor_col());
}

static void newline(void) {
    if (row + 1 < ROWS) { move(row + 1, col); return; }
    for (int r = 0; r < ROWS; r++)
        for (int c = 0; c < COLS; c++) {
            uint8_t v = r + 1 < ROWS ? cell[r + 1][c] : ' ';
            if (v != cell[r][c]) { cell[r][c] = v; draw(r, c); }
        }
    underline(row, cursor_col());
}

static void escape(int c) {
    if (esc == 1) {
        esc = c == '[' ? 2 : 0;
        arg[0] = arg[1] = narg = 0;
        return;
    }
    if (c >= '0' && c <= '9') {
        if (narg < 2) arg[narg] = arg[narg] * 10 + (c - '0');
        if (arg[narg < 2 ? narg : 1] > 999) arg[narg < 2 ? narg : 1] = 999;
        return;
    }
    if (c == ';') { if (narg < 2) narg++; return; }
    esc = 0;
    switch (c) {
    case 'H': {
        int r = arg[0] ? arg[0] - 1 : 0, cc = arg[1] ? arg[1] - 1 : 0;
        move(r < ROWS ? r : ROWS - 1, cc < COLS ? cc : COLS - 1);
        break;
    }
    case 'J':
        if (arg[0] == 2)
            for (int r = 0; r < ROWS; r++)
                for (int cc = 0; cc < COLS; cc++)
                    if (cell[r][cc] != ' ') { cell[r][cc] = ' '; draw(r, cc); }
        break;
    case 'K':
        for (int cc = col; cc < COLS; cc++)
            if (cell[row][cc] != ' ') { cell[row][cc] = ' '; draw(row, cc); }
        break;
    case 'm':
        attr = arg[0] == 7 ? ATTR_REV : 0;
        break;
    }
}

void fbcon_putc(int c) {
    if (!on) return;
    c &= 0xff;
    if (esc) { escape(c); return; }
    switch (c) {
    case 0x1b: esc = 1; break;
    case '\n': move(row, 0); newline(); break;  /* the UART's terminal is given no CR either */
    case '\r': move(row, 0); break;
    case '\b': if (col > 0) move(row, col - 1); break;
    case '\t':
        do fbcon_putc(' '); while (col < COLS && (col & 7));
        break;
    default:
        if (c < 32 || c > 126) break;
        if (col == COLS) { move(row, 0); newline(); }
        cell[row][col] = (uint8_t)c | attr;
        col++;
        draw(row, col - 1);
        underline(row, cursor_col());
    }
}

/* consctl(CONS_FB, v): 1 switches the terminal on with an empty screen, 0
 * off (what is on the screen stays), 2 asks. The state before, or -1
 * without the device. */
int fbcon_ctl(uint32_t v) {
    if (!fb_present() || v > 2) return -1;
    int was = on;
    if (v == 1) { on = 1; clear(); }
    if (v == 0) on = 0;
    return was;
}

/* Control-L: paint everything again, colours too. */
void fbcon_repaint(void) { if (on) repaint(); }

int fbcon_size(void) { return on ? ROWS << 8 | COLS : 24 << 8 | 80; }

/* fbmap(): the device in the calling process's address space. */
int fb_map(struct proc *p) {
    if (!fb_present()) return -1;
    uint32_t pix = PGROUNDUP(FB_W * FB_H * 4);
    for (uint32_t off = 0; off < pix; off += PGSIZE)
        if (uvm_map_dev(p->pagetable, FB_UVA + off, VID_PHYS + off) < 0) return -1;
    if (uvm_map_dev(p->pagetable, FB_UVA + 0x20000, VID_PHYS + 0x20000) < 0) return -1;
    return (int)FB_UVA;
}
