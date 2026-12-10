/* abi.c's other half, always compiled by gcc (scripts/cc_test.py): calls
 * between it and abi.c cross between the two compilers when abi.c is
 * rcc's. */
typedef __builtin_va_list va_list;
#define va_start(ap, last) __builtin_va_start(ap, last)
#define va_arg(ap, t) __builtin_va_arg(ap, t)
#define va_end(ap) __builtin_va_end(ap)

typedef long long (*nine_fn)(int, long long, int, long long, int, long long, int, long long, int);

long long g_nine(int a, long long b, int c, long long d, int e, long long f, int g, long long h, int i) {
    return a + 3 * b + 5 * c + 7 * d + 11 * e + 13 * f + 17 * g + 19 * h + 23 * i;
}

long long g_call_nine(nine_fn f) {
    return f(1, 0x100000002LL, 3, -4, 5, 0x700000006LL, 7, -0x800000009LL, 10);
}

/* fmt: i an int, l a long long, s a string (its length counts) */
long long g_vsum(const char *fmt, ...) {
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

typedef long long (*vfn)(const char *, ...);

long long g_call_v(vfn f) {
    return f("ilili", 1, 0x200000000LL, 3, -5LL, 7) * 2 + f("lllll", 1LL, 2LL, 3LL, 4LL, 0x123456789LL) +
           f("iiiiiiiil", 1, 2, 3, 4, 5, 6, 7, 8, -9LL) + f("is", 4, "four");
}

unsigned long long g_mix(unsigned a, long long b, unsigned char c, short d, long long e, int f, int g) {
    return a ^ (unsigned long long)b ^ c ^ (unsigned long long)(long long)d ^ (unsigned long long)e ^ f ^
           ((unsigned long long)g << 40);
}
