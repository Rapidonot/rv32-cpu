/* console.c - the console (the UART, through the firmware) and kprintf.
 *
 * Output goes out byte by byte through the firmware. Input arrives as the
 * supervisor external interrupt; console_intr collects it into lines, as a
 * terminal driver does: the bytes are echoed, backspace removes the last
 * one, and a reader gets nothing until the line is complete (Enter) or
 * ended with control-D, which on an empty line means end of file.
 * Control-C drops the line and sends SIGINT to the foreground process
 * group, if a shell has named one. In raw mode (consctl) none of this
 * happens: every byte goes to the reader as it is, which is what a
 * full-screen program wants.
 */
#include "kernel.h"

long sbi_call(int fn, uint32_t arg0, uint32_t arg1) {
    register uint32_t a0 __asm__("a0") = arg0;
    register uint32_t a1 __asm__("a1") = arg1;
    register uint32_t a7 __asm__("a7") = (uint32_t)fn;
    __asm__ volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a7) : "memory");
    return (long)a0;
}

void console_putc(int c) {
    sbi_call(SBI_PUTCHAR, (uint32_t)c, 0);
    fbcon_putc(c);
}

/* The input buffer. r, w and e count bytes: r the next to be read, w the
 * end of the complete lines, e the end of the line being typed. */
#define IN_SIZE 256
static struct {
    char     buf[IN_SIZE];
    uint32_t r, w, e;
    int      eof;                           /* control-D pending at w */
    uint32_t mode;                          /* CONS_RAW or 0 */
    int      fg;                            /* the process group control-C goes to, 0: nobody */
    int      intr;                          /* control-C was typed (for those who ignore the signal) */
} in;

int console_ctl(uint32_t op, uint32_t arg) {
    switch (op) {
    case CONS_GETMODE: return (int)in.mode;
    case CONS_SETMODE:
        if (arg & ~(uint32_t)CONS_RAW) return -1;
        in.mode = arg;
        in.r = in.w = in.e;                 /* what was typed for the other mode is not for this one */
        in.eof = 0;
        return 0;
    case CONS_SETFG: in.fg = (int)arg; return 0;
    case CONS_GETFG: return in.fg;
    case CONS_FB:   return fbcon_ctl(arg);
    case CONS_SIZE: return fbcon_size();
    case CONS_AVAIL:
        /* For a program that must not wait for a key (a game that goes on
         * by itself): what console_read would hand over at once. */
        if (arg) return -1;
        return (int)(in.w - in.r);
    case CONS_INTR: {
        int was = in.intr;
        in.intr = 0;
        return was;
    }
    }
    return -1;
}

void console_intr(void) {
    for (;;) {
        long c = sbi_call(SBI_GETCHAR, 0, 0);
        if (c < 0) break;
        if (in.mode & CONS_RAW) {
            if (in.e - in.r < IN_SIZE) in.buf[in.e++ % IN_SIZE] = (char)c;
            in.w = in.e;
            wakeup(&in);
            continue;
        }
        if (c == '\r') c = '\n';
        if (c == 3) {                       /* control-C: the line is dropped, the job in front ends */
            in.e = in.w;
            console_putc('^'); console_putc('C'); console_putc('\n');
            in.intr = 1;
            if (in.fg) proc_killpg(in.fg, SIGINT);
            /* Whoever reads next and is still there (a shell that
             * ignores the signal) gets an empty line, and so its turn. */
            if (in.e - in.r < IN_SIZE) in.buf[in.e++ % IN_SIZE] = '\n';
            in.w = in.e;
            wakeup(&in);
            continue;
        }
        if (c == 12) {
            /* Control-L: the framebuffer's terminal is painted again, and
             * a form feed goes out. A terminal on the UART ignores it;
             * the testbenches take it as "this picture is complete". */
            fbcon_repaint();
            console_putc(12);
        } else if (c == 0x7f || c == '\b') {
            if (in.e != in.w) {
                in.e--;
                console_putc('\b'); console_putc(' '); console_putc('\b');
            }
        } else if (c == 4) {                /* control-D */
            if (in.e == in.w) in.eof = 1;   /* on an empty line: end of file */
            in.w = in.e;
            wakeup(&in);
        } else if (in.e - in.r < IN_SIZE && (c == '\n' || c == '\t' || c >= ' ')) {
            in.buf[in.e++ % IN_SIZE] = (char)c;
            console_putc((int)c);
            if (c == '\n' || in.e - in.r == IN_SIZE) {
                in.w = in.e;
                wakeup(&in);
            }
        }
    }
}

/* One line, or as much of it as fits in n bytes. */
int console_read(uint32_t uva, int n) {
    while (in.r == in.w && !in.eof) {
        if (cur->killed) return -1;
        sleep_on(&in);
    }
    int done = 0;
    while (done < n && in.r != in.w) {
        char c = in.buf[in.r % IN_SIZE];
        if (copyout(cur, uva + (uint32_t)done, &c, 1) < 0) return done ? done : -1;
        in.r++;
        done++;
        if (c == '\n' && !(in.mode & CONS_RAW)) break;
    }
    if (in.r == in.w && done == 0) in.eof = 0;     /* the reader has seen the end of file */
    return done;
}

int console_write(uint32_t uva, int n) {
    for (int i = 0; i < n; i++) {
        const char *ka = uva2ka(cur, uva + (uint32_t)i, 0);
        if (!ka) return i ? i : -1;
        console_putc(*ka);
    }
    return n;
}

static void print_num(uint32_t v, uint32_t base, int is_signed) {
    char buf[12];
    int n = 0;
    if (is_signed && (int32_t)v < 0) { console_putc('-'); v = -v; }
    do { buf[n++] = "0123456789abcdef"[v % base]; v /= base; } while (v);
    while (n) console_putc(buf[--n]);
}

/* %d %u %x %p (eight hex digits) %s %c %% */
void kprintf(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    for (; *fmt; fmt++) {
        if (*fmt != '%') { console_putc(*fmt); continue; }
        switch (*++fmt) {
        case 'd': print_num(va_arg(ap, uint32_t), 10, 1); break;
        case 'u': print_num(va_arg(ap, uint32_t), 10, 0); break;
        case 'x': print_num(va_arg(ap, uint32_t), 16, 0); break;
        case 'p': {
            uint32_t v = va_arg(ap, uint32_t);
            for (int i = 28; i >= 0; i -= 4) console_putc("0123456789abcdef"[(v >> i) & 15]);
            break;
        }
        case 's': for (const char *s = va_arg(ap, const char *); *s; s++) console_putc(*s); break;
        case 'c': console_putc(va_arg(ap, int)); break;
        case 0: va_end(ap); return;
        default: console_putc(*fmt);
        }
    }
    va_end(ap);
}

void panic(const char *msg) {
    kprintf("\nKERNEL PANIC: %s\n", msg);
    sbi_call(SBI_SHUTDOWN, 0, 0);
    for (;;) { }
}
