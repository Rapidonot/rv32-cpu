/* fbtest - the video device from a program (fbmap), for the tests.
 *
 *   fbtest size     print the device's size as its register gives it, and
 *                   whether mapping it changed the pages of memory `ps`
 *                   would count for this process (it must not)
 *   fbtest paint    take the screen from the console, set a palette, draw
 *                   a picture (a formula scripts/os_gfx.py has too), say
 *                   "this picture is complete" (form feed), wait for a
 *                   key; then a child made by fork draws a diagonal, form
 *                   feed, a key; then the console gets the screen back
 *   fbtest scribble draw on the screen and change a colour without telling
 *                   the console, as a careless program would
 *   fbtest past     read the word after the last pixel: a bus error
 *   fbtest between  write between the registers: a bus error
 *   fbtest heap     map the device, then use the heap and the stack and
 *                   exec this program again without it: the device's
 *                   pages are not memory and none is lost (the caller
 *                   compares `free` before and after)
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define W 160
#define H 120

static int key(void) {
    char c;
    return read(0, &c, 1) == 1 ? c : -1;
}

static int pages(void) {
    struct procinfo pi;
    for (int slot = 0, r; (r = procinfo(slot, &pi)) >= 0; slot++)
        if (r == 1 && pi.pid == getpid()) return pi.pages;
    return -1;
}

int main(int argc, char **argv) {
    const char *what = argc > 1 ? argv[1] : "";
    if (strcmp(what, "nofb") == 0) {
        /* After exec: the mapping is gone, the address is nobody's. */
        printf("after exec: fbmap is gone unless this faults\n");
        return *(volatile unsigned *)FB_UVA == 99;
    }
    int before = pages();
    volatile unsigned *pix = fbmap();
    if (pix == (void *)-1) { printf("fbtest: no video device\n"); return 1; }
    volatile unsigned *reg = (volatile unsigned *)FB_UREG;
    if (pix != (void *)FB_UVA || fbmap() != (void *)pix) { printf("fbtest: fbmap twice differs\n"); return 1; }

    if (strcmp(what, "size") == 0) {
        printf("%u x %u, %s\n", reg[2] & 0xffff, reg[2] >> 16,
               before > 0 && pages() == before ? "no more pages of memory than before" : "the pages are COUNTED AS MEMORY");
        return 0;
    }
    if (strcmp(what, "scribble") == 0) {
        for (unsigned i = 0; i < 100; i++) pix[(10 + i) * W + 30 + i] = pix[(10 + i) * W + 130 - i] = 12;
        reg[16 + 7] = 0x0f0;
        return 0;
    }
    if (strcmp(what, "past") == 0) {
        printf("last pixel reads %u\n", pix[W * H - 1] & ~15u);
        return (int)pix[W * H];
    }
    if (strcmp(what, "between") == 0) {
        reg[3] = 1;
        return 0;
    }
    if (strcmp(what, "heap") == 0) {
        char *m = malloc(300000);
        if (!m) return 1;
        memset(m, 7, 300000);
        pix[0] = pix[0];
        char *args[] = { "fbtest", "nofb", 0 };
        execv("/bin/fbtest", args);
        return 1;
    }
    if (strcmp(what, "paint") != 0) { fprintf(stderr, "usage: fbtest size|paint|scribble|past|between|heap\n"); return 2; }

    int was = consctl(CONS_FB, 0), mode = consctl(CONS_GETMODE, 0);
    consctl(CONS_SETMODE, CONS_RAW);
    for (unsigned i = 0; i < 16; i++) reg[16 + i] = (i << 8) | ((15 - i) << 4) | (i ^ 5);
    for (unsigned y = 0; y < H; y++)
        for (unsigned x = 0; x < W; x++)
            pix[y * W + x] = (x == 0 || y == 0 || x == W - 1 || y == H - 1) ? 15 : (x + 3 * y + ((x * y) >> 5)) & 15;
    /* What was written can be read back, four bits of it. */
    pix[5 * W + 5] = 0xffffffa5;
    int ok = pix[5 * W + 5] == 5 && pix[W + 1] == ((1 + 3) & 15);
    pix[5 * W + 5] = (5 + 15) & 15;
    putchar('\f'); fflush(stdout);
    key();
    int pid = fork();
    if (pid == 0) {
        for (unsigned i = 0; i < H; i++) pix[i * W + i] = 9;
        _exit(0);
    }
    int st = -1;
    waitpid(pid, &st, 0);
    putchar('\f'); fflush(stdout);
    key();
    consctl(CONS_SETMODE, mode);
    if (was == 1) consctl(CONS_FB, 1);
    printf("paint: read back %s, child %d\n", ok ? "ok" : "WRONG", st);
    return 0;
}
