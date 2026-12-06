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

void *memcpy(void *dst, const void *src, size_t n) {
    unsigned char *d = dst;
    const unsigned char *s = src;
    while (n--) *d++ = *s++;
    return dst;
}

void *memset(void *dst, int c, size_t n) {
    unsigned char *d = dst;
    while (n--) *d++ = (unsigned char)c;
    return dst;
}

size_t strlen(const char *s) {
    size_t n = 0;
    while (s[n]) n++;
    return n;
}

char *strcpy(char *dst, const char *src) {
    char *d = dst;
    while ((*d++ = *src++))
        ;
    return dst;
}

int strcmp(const char *a, const char *b) {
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
