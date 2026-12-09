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
 * RTL against, in a different host. Two things differ from the command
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

static void web_putchar(int c) { js_uart_out(c & 0xff); }

static unsigned char keys[4096];
static unsigned key_head, key_tail;
static uint64_t key_last;
static uint32_t slice_left = SLICE;
static uint64_t slice_time;          /* mtime when the slice began */
static uint64_t executed;

EMSCRIPTEN_KEEPALIVE void web_key(int c) {
    if (key_tail - key_head < sizeof keys) keys[key_tail++ % sizeof keys] = (unsigned char)c;
}
EMSCRIPTEN_KEEPALIVE uint8_t *web_fb(void) { return fb_pix; }
EMSCRIPTEN_KEEPALIVE uint32_t *web_palette(void) { return fb_palette; }
EMSCRIPTEN_KEEPALIVE double web_executed(void) { return (double)executed; }
EMSCRIPTEN_KEEPALIVE double web_mtime(void) { return (double)mtime64(); }

static void uart_tick_(void) {
    executed++;
    if (key_head != key_tail && uart_rx < 0 && executed - key_last >= KEY_GAP) {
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
        emscripten_sleep(idle ? 16 : 0);
        slice_time = mtime64();
    }
    uart_tick_void();
}

/* Started by the page once it has put the image and the disk in Emscripten's
 * file system (this Emscripten cannot export main for callMain). With
 * Asyncify the call returns to the page at the first turn it gives the
 * browser; the run continues from there. */
EMSCRIPTEN_KEEPALIVE void web_start(int ram) {
    static char ram_arg[32];
    snprintf(ram_arg, sizeof ram_arg, "+ram=%d", ram);
    char *argv[] = { "rv32_ref", "+soc=1", "+smode=1", ram_arg, "+hex=/os.hex", "+disk=/disk.img",
                     "+max_cycles=1000000000000000", NULL };
    ref_main(7, argv);
}
