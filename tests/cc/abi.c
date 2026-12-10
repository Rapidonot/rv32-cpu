/* The calling convention against gcc's: tests/cc/helpers/abi.c is always
 * compiled by gcc. 64-bit arguments in register pairs, split between a7
 * and the stack, on the stack 8-byte aligned; through '...' in even
 * register pairs; each way round (gcc calling rcc's code through function
 * pointers, rcc calling gcc's). */
#include "cctest.h"

typedef __builtin_va_list va_list;
#define va_start(ap, last) __builtin_va_start(ap, last)
#define va_arg(ap, t) __builtin_va_arg(ap, t)
#define va_end(ap)

typedef long long (*nine_fn)(int, long long, int, long long, int, long long, int, long long, int);
typedef long long (*vfn)(const char *, ...);
long long g_nine(int a, long long b, int c, long long d, int e, long long f, int g, long long h, int i);
long long g_call_nine(nine_fn f);
long long g_vsum(const char *fmt, ...);
long long g_call_v(vfn f);
unsigned long long g_mix(unsigned a, long long b, unsigned char c, short d, long long e, int f, int g);

static long long r_nine(int a, long long b, int c, long long d, int e, long long f, int g, long long h, int i) {
    return a + 3 * b + 5 * c + 7 * d + 11 * e + 13 * f + 17 * g + 19 * h + 23 * i;
}

static long long r_vsum(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    long long s = 0;
    for (; *fmt; fmt++) {
        if (*fmt == 'i') s = s * 3 + va_arg(ap, int);
        else if (*fmt == 'l') s = s * 3 + va_arg(ap, long long);
        else {
            const char *p = va_arg(ap, const char *);
            while (*p++) s++;
        }
    }
    va_end(ap);
    return s;
}

static void show(const char *what, long long v) {
    printf("%s %x %x\n", what, (unsigned)(v >> 32), (unsigned)v);
}

int main(void) {
    show("g_nine", g_nine(1, 0x100000002LL, 3, -4, 5, 0x700000006LL, 7, -0x800000009LL, 10));
    show("r_nine", r_nine(1, 0x100000002LL, 3, -4, 5, 0x700000006LL, 7, -0x800000009LL, 10));
    show("g_call_nine(r)", g_call_nine(r_nine));
    show("g_call_nine(g)", g_call_nine(g_nine));
    show("g_vsum", g_vsum("ilili", 1, 0x200000000LL, 3, -5LL, 7));
    show("g_vsum2", g_vsum("iiiiiiiil", 1, 2, 3, 4, 5, 6, 7, 8, -9LL));
    show("g_vsum3", g_vsum("lllll", 1LL, 2LL, 3LL, 4LL, 0x123456789LL));
    show("r_vsum", r_vsum("ilili", 1, 0x200000000LL, 3, -5LL, 7));
    show("r_vsum2", r_vsum("iiiiiiiil", 1, 2, 3, 4, 5, 6, 7, 8, -9LL));
    show("g_call_v(r)", g_call_v(r_vsum));
    show("g_call_v(g)", g_call_v(g_vsum));
    show("g_mix", (long long)g_mix(0xdeadbeef, -0x123456789LL, 200, -3, 0x1000000001LL, -7, 9));
    return 0;
}
