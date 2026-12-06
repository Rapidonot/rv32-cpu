/* libc.c - the few library functions the programs here need, on the UART. */
#include "soc.h"

int putchar(int c) {
    while (UART_TXDATA & 0x80000000u)       /* transmitter busy */
        ;
    UART_TXDATA = (uint32_t)(unsigned char)c;
    return c;
}

int puts(const char *s) {
    while (*s) putchar(*s++);
    putchar('\n');
    return 0;
}

static int print_num(uint32_t v, unsigned base, int width, char pad, int negative) {
    char buf[12];
    int n = 0, count = 0;
    do {
        unsigned d = v % base;
        buf[n++] = (char)(d < 10 ? '0' + d : 'a' + d - 10);
        v /= base;
    } while (v);
    if (negative && pad == '0') { putchar('-'); count++; width--; }
    else if (negative) buf[n++] = '-';
    for (int i = n; i < width; i++) { putchar(pad); count++; }
    while (n) { putchar(buf[--n]); count++; }
    return count;
}

/* Supports %d %u %x %c %s %%, with an optional width and zero padding
 * (%5d, %08x) and an optional l (long is 32 bits here). Nothing else. */
int vprintf(const char *fmt, va_list ap) {
    int count = 0;
    for (; *fmt; fmt++) {
        if (*fmt != '%') { putchar(*fmt); count++; continue; }
        char pad = ' ';
        int width = 0;
        fmt++;
        if (*fmt == '0') { pad = '0'; fmt++; }
        while (*fmt >= '0' && *fmt <= '9') width = width * 10 + (*fmt++ - '0');
        if (*fmt == 'l') fmt++;
        switch (*fmt) {
        case 'd': {
            int32_t v = va_arg(ap, int32_t);
            count += print_num(v < 0 ? 0u - (uint32_t)v : (uint32_t)v, 10, width, pad, v < 0);
            break;
        }
        case 'u': count += print_num(va_arg(ap, uint32_t), 10, width, pad, 0); break;
        case 'x': count += print_num(va_arg(ap, uint32_t), 16, width, pad, 0); break;
        case 'c': putchar(va_arg(ap, int)); count++; break;
        case 's': {
            const char *s = va_arg(ap, const char *);
            int len = (int)strlen(s);
            for (int i = len; i < width; i++) { putchar(' '); count++; }
            while (*s) { putchar(*s++); count++; }
            break;
        }
        case '%': putchar('%'); count++; break;
        case 0:   fmt--; break;             /* a lone % at the end */
        default:  putchar('%'); putchar(*fmt); count += 2; break;
        }
    }
    return count;
}

int printf(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int count = vprintf(fmt, ap);
    va_end(ap);
    return count;
}

/* The string and memory functions work a word at a time where they can:
 * a byte loop costs four to five instructions per byte on this core, and
 * programs like Dhrystone spend most of their time in strcpy and strcmp.
 * Word access to memory of any type goes through word_t (may_alias). A
 * whole aligned word is read even if the string ends inside it; an aligned
 * word never reaches into the next one, so this cannot touch memory that a
 * byte loop would not also have been allowed to read on this machine.
 *
 * NOLOOPLIB: without it the compiler may recognise these loops and replace
 * them with calls to memcpy and memset, that is, to themselves. */
typedef uint32_t __attribute__((may_alias)) word_t;
#define NOLOOPLIB   __attribute__((optimize("no-tree-loop-distribute-patterns")))
#define ALIGNED(p)  ((((uintptr_t)(p)) & 3) == 0)
/* Non-zero if some byte of w is zero. */
#define HAS_ZERO(w) (((w) - 0x01010101u) & ~(w) & 0x80808080u)

NOLOOPLIB void *memcpy(void *dst, const void *src, size_t n) {
    unsigned char *d = dst;
    const unsigned char *s = src;
    if (n >= 8 && (((uintptr_t)d ^ (uintptr_t)s) & 3) == 0) {
        while (!ALIGNED(d)) { *d++ = *s++; n--; }       /* both become aligned together */
        word_t *dw = (word_t *)d;
        const word_t *sw = (const word_t *)s;
        for (; n >= 4; n -= 4) *dw++ = *sw++;
        d = (unsigned char *)dw;
        s = (const unsigned char *)sw;
    }
    while (n--) *d++ = *s++;
    return dst;
}

NOLOOPLIB void *memset(void *dst, int c, size_t n) {
    unsigned char *d = dst;
    if (n >= 8) {
        uint32_t w = (unsigned char)c * 0x01010101u;
        while (!ALIGNED(d)) { *d++ = (unsigned char)c; n--; }
        word_t *dw = (word_t *)d;
        for (; n >= 4; n -= 4) *dw++ = w;
        d = (unsigned char *)dw;
    }
    while (n--) *d++ = (unsigned char)c;
    return dst;
}

size_t strlen(const char *s) {
    const char *p = s;
    while (!ALIGNED(p)) {
        if (!*p) return (size_t)(p - s);
        p++;
    }
    const word_t *w = (const word_t *)p;
    while (!HAS_ZERO(*w)) w++;
    p = (const char *)w;
    while (*p) p++;
    return (size_t)(p - s);
}

char *strcpy(char *dst, const char *src) {
    char *d = dst;
    if (ALIGNED((uintptr_t)d | (uintptr_t)src)) {
        word_t *dw = (word_t *)d;
        const word_t *sw = (const word_t *)src;
        uint32_t w = *sw;
        while (!HAS_ZERO(w)) { *dw++ = w; w = *++sw; }
        d = (char *)dw;
        src = (const char *)sw;
    }
    while ((*d++ = *src++))
        ;
    return dst;
}

int strcmp(const char *a, const char *b) {
    if (ALIGNED((uintptr_t)a | (uintptr_t)b)) {
        const word_t *x = (const word_t *)a, *y = (const word_t *)b;
        uint32_t w = *x;
        while (w == *y && !HAS_ZERO(w)) { y++; w = *++x; }
        a = (const char *)x;
        b = (const char *)y;
    }
    while (*a && *a == *b) { a++; b++; }
    return (unsigned char)*a - (unsigned char)*b;
}

/* End of the program: say so, then send EOT (0x04). The simulation
 * testbench stops at that byte; on the board a terminal ignores it and the
 * core idles. */
void exit(int code) {
    printf("[exit %d]\n", code);
    putchar(0x04);
    for (;;)
        __asm__ volatile("wfi");
}

/* Default: a trap nobody expected. Report it and stop. */
__attribute__((weak)) uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    clear_csr(mie, 0xfff);
    printf("\n[trap mcause=%08x mepc=%08x mtval=%08x]\n", mcause, mepc, mtval);
    exit(255);
}
