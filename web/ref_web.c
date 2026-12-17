/* ref_web.c - the reference model (ref/rv32_ref.c) built for a web page.
 *
 * This file does not copy or change the model: it includes ref/rv32_ref.c
 * as it is and adds three things around it, for Emscripten:
 *
 *  - Bytes the machine sends on the UART go to the page one at a time
 *    (the model's putchar, renamed below), not through line-buffered stdout.
 *  - Keys typed on the page reach the UART's receiver. The model has its
 *    own way of typing (+uart_in, a script fixed before the run); a person
 *    at a page cannot be scripted, so here a key is put in the receiver the
 *    same way the model's own typing does it (uart_rx, which the model's
 *    receiver register and interrupt read), never over a byte that is
 *    waiting, and no sooner than KEY_GAP instructions after the last one,
 *    as a real UART paces bytes.
 *  - A copy of the framebuffer and its palette is kept at each form feed
 *    the machine sends (the system's "this picture is complete", where the
 *    model's +frames takes its picture). The page shows that copy, not the
 *    framebuffer as it is, while the form feed is the last byte sent and
 *    less than WHOLE_MS old: a program that draws picture after picture
 *    (the racer: sky and grass first, the road after) is then seen in whole
 *    pictures only (ROADMAP G2d, 2). Whatever draws without form feeds, or
 *    prints anything after one, is seen as it is. On a board there is one
 *    framebuffer and the half-drawn picture can be seen (docs/GPU.md).
 *  - Every SLICE instructions the run gives the browser a turn (Asyncify:
 *    emscripten_sleep), so the page can draw the framebuffer and take keys.
 *
 * The hook is the model's uart_tick(), which it calls before every
 * instruction when it models the SoC. The macro below renames the model's
 * definition to uart_tick_void (the parameter list is "void") and its one
 * call to uart_tick_ (an empty argument), so the call lands here first and
 * the model's own uart_tick runs right after, unchanged.
 *
 * What runs is therefore exactly the model that `make check` compares the
 * RTL against, in a different host. With several harts (web_start's second
 * argument; ROADMAP W3, part 5: Linux on four cores) the model is started
 * with +harts=<n> as the command line starts it: the harts take turns, a
 * step each, and the model's clock counts one for every n steps, so a typed
 * byte's time is n times KEY_GAP steps. The model does not skip the time a
 * waiting hart waits when there are several (WFI is a no-op there), so an
 * idle system goes on executing its idle loops: the page then gives the
 * browser most of the time (see uart_tick_ below), which changes how fast
 * the wall clock goes for the machine and nothing that it computes. Two things differ from the command
 * line, both outside the model: what is typed comes from a person, and
 * time (mtime counts instructions in the model) is not wall-clock time.
 */
#include <stdio.h>
#include <stdint.h>
#include <emscripten.h>

static void web_putchar(int c);
#undef putchar
#define putchar(c) web_putchar(c)

#define uart_tick(x) uart_tick_##x(x)
static void uart_tick_(void);

#define main ref_main
#include "../ref/rv32_ref.c"
#undef main

#define SLICE   200000u     /* instructions between two turns of the browser */
#define KEY_GAP 2340u       /* instructions between two typed bytes (a byte's time on the RTL's UART) */

EM_JS(void, js_uart_out, (int c), { Module.onUartByte(c); });
EM_JS(void, js_frame, (void), { Module.onSlice(); });

static double   last_out;            /* the wall clock (ms) at the last byte sent */
static void whole_take(int c);
static void web_putchar(int c) { last_out = emscripten_get_now(); whole_take(c & 0xff); js_uart_out(c & 0xff); }

static unsigned char keys[4096];
static unsigned key_head, key_tail;
static uint64_t key_last;
static uint32_t slice_left = SLICE;
static uint64_t slice_time;          /* mtime when the slice began */
static uint64_t executed;
static uint32_t user_steps;          /* steps in user mode in this slice */
#define QUIET_MS 2000.0              /* several harts: idle is this long without output, and no user-mode step */

EMSCRIPTEN_KEEPALIVE void web_key(int c) {
    if (key_tail - key_head < sizeof keys) keys[key_tail++ % sizeof keys] = (unsigned char)c;
}
/* The whole picture: the framebuffer and the palette at the last form
 * feed, shown in place of the framebuffer while nothing else has been
 * sent since and it is not older than WHOLE_MS (a program that sends a
 * form feed and then draws for ever without another is seen again after
 * that long). */
#define WHOLE_MS 2000.0
static uint8_t  whole_pix[sizeof fb_pix];
static uint32_t whole_palette[sizeof fb_palette / sizeof fb_palette[0]];
static int      whole_fresh;
static double   whole_at;
static void whole_take(int c) {
    whole_fresh = c == 12;
    if (!whole_fresh) return;
    memcpy(whole_pix, fb_pix, sizeof whole_pix);
    memcpy(whole_palette, fb_palette, sizeof whole_palette);
    whole_at = emscripten_get_now();
}
static int whole_shown(void) { return whole_fresh && emscripten_get_now() - whole_at < WHOLE_MS; }
EMSCRIPTEN_KEEPALIVE uint8_t *web_fb(void) { return whole_shown() ? whole_pix : fb_pix; }
EMSCRIPTEN_KEEPALIVE uint32_t *web_palette(void) { return whole_shown() ? whole_palette : fb_palette; }
EMSCRIPTEN_KEEPALIVE double web_executed(void) { return (double)executed; }
EMSCRIPTEN_KEEPALIVE double web_mtime(void) { return (double)mtime64(); }
/* The page says when the system has booted (its shell's first prompt):
 * only from then on may a machine of several harts be taken to be idle.
 * The boot too is all in the kernel and has silent stretches; resting in
 * those made it 64 s where it is 38 (PROGRESS.md, fifty-ninth run). */
static int may_rest;
EMSCRIPTEN_KEEPALIVE void web_rest(int on) { may_rest = on; }

static void uart_tick_(void) {
    executed++;
    if (priv == PRV_U) user_steps++;
    if (key_head != key_tail && uart_rx < 0 && executed - key_last >= KEY_GAP * (uint64_t)nharts) {
        uart_rx = keys[key_head++ % sizeof keys];
        key_last = executed;
    }
    if (--slice_left == 0) {
        slice_left = SLICE;
        js_frame();
        /* A machine waiting in WFI moves mtime far ahead of the count of
         * instructions: it is idle, so give the browser a frame's time
         * instead of spinning a processor for nothing. */
        int idle = mtime64() - slice_time > 4ull * SLICE && key_head == key_tail;
        /* Several harts: the model's time does not jump. The system is
         * taken to be idle when no step of this slice was in user mode
         * (all harts in the kernel: its idle loops, when nothing else is
         * to do), nothing is typed and nothing was printed for a while,
         * once the page has said that the system has booted. */
        if (nharts > 1)
            idle = may_rest && user_steps == 0 && key_head == key_tail &&
                   emscripten_get_now() - last_out > QUIET_MS;
        user_steps = 0;
        /* One hart: a frame's time. Several: the idle loops go on executing,
         * so a longer rest, or the page would keep a processor busy for
         * nothing (a slice takes some tens of milliseconds). */
        emscripten_sleep(idle ? (nharts > 1 ? 100 : 16) : 0);
        slice_time = mtime64();
    }
    uart_tick_void();
}

/* Started by the page once it has put the image and the disk in Emscripten's
 * file system (this Emscripten cannot export main for callMain). With
 * Asyncify the call returns to the page at the first turn it gives the
 * browser; the run continues from there. */
EMSCRIPTEN_KEEPALIVE void web_start(int ram, int harts, int gpu2) {
    static char ram_arg[32], harts_arg[32];
    snprintf(ram_arg, sizeof ram_arg, "+ram=%d", ram);
    snprintf(harts_arg, sizeof harts_arg, "+harts=%d", harts);
    char *argv[] = { "rv32_ref", "+soc=1", "+smode=1", ram_arg, "+hex=/os.hex", "+disk=/disk.img",
                     "+max_cycles=1000000000000000", NULL, NULL, NULL };
    int argc = 7;
    if (harts > 1) argv[argc++] = harts_arg;
    /* The operating system's page: the machine's GPU is GPU v2 (ROADMAP
     * G2c; ref/rv32_ref.c, +gpu2=1), which draws all that G1 draws. */
    if (gpu2) argv[argc++] = "+gpu2=1";
    last_out = emscripten_get_now();
    ref_main(argc, argv);
}
