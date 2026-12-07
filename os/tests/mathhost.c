/* mathhost.c - os/libc/math.c compiled for the host and compared, bit for
 * bit, with the host's own library (`make fp-host`). These functions are
 * exact or correctly rounded, so there is one right answer for every
 * input and the two must agree on all of them: random doubles of every
 * kind (any exponent, subnormal, whole, near whole, huge, tiny, zeros,
 * infinities, not-a-numbers), a few hundred thousand per function.
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

double rv_fabs(double), rv_floor(double), rv_ceil(double), rv_trunc(double), rv_sqrt(double);
double rv_modf(double, double *), rv_frexp(double, int *), rv_ldexp(double, int), rv_fmod(double, double);

static uint64_t seed = 88172645463325252ull;
static uint64_t rnd(void) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed; }

static double from_bits(uint64_t u) { double d; memcpy(&d, &u, 8); return d; }
static uint64_t bits_of(double d) { uint64_t u; memcpy(&u, &d, 8); return u; }

static double pick(void) {
    static const double special[] = { 0.0, -0.0, 1.0, -1.0, 0.5, -0.5, 1.5, 2.5, -2.5, 4503599627370496.0,
                                      9007199254740992.0, 1e308, 5e-324, 2.2250738585072014e-308, 3.0, 1e-300 };
    uint64_t r = rnd();
    switch (r % 8) {
    case 0: return from_bits(rnd());                                            /* anything at all */
    case 1: return from_bits(rnd() & ~(0x7ffull << 52));                        /* subnormal */
    case 2: return (double)(int64_t)(rnd() % 2000001) - 1000000.0;              /* a whole number */
    case 3: return ((double)(int64_t)(rnd() % 2000001) - 1000000.0) / 16.0;     /* sixteenths */
    case 4: return from_bits((rnd() & ~(0x7ffull << 52)) | (uint64_t)(1023 + rnd() % 60) << 52);   /* around the point */
    case 5: return from_bits((rnd() & ~(0x7ffull << 52)) | (uint64_t)(1023 - rnd() % 60) << 52);
    case 6: return r >> 8 & 1 ? INFINITY : r >> 9 & 1 ? -INFINITY : from_bits(0x7ff8ull << 48 | (rnd() & 0xffff));
    default: return special[rnd() % (sizeof special / sizeof special[0])] * (r >> 8 & 1 ? 1 : -1);
    }
}

static long bad;
static void same(const char *what, double x, double y, double got, double want) {
    if (bits_of(got) == bits_of(want) || (isnan(got) && isnan(want))) return;
    if (bad++ < 20) printf("%s(%a, %a): got %a, the host has %a\n", what, x, y, got, want);
}

int main(void) {
    long n = 300000;
    for (long i = 0; i < n; i++) {
        double x = pick(), y = pick(), w1, w2;
        int e1, e2, k = (int)(rnd() % 4400) - 2200;
        same("fabs", x, 0, rv_fabs(x), fabs(x));
        same("floor", x, 0, rv_floor(x), floor(x));
        same("ceil", x, 0, rv_ceil(x), ceil(x));
        same("trunc", x, 0, rv_trunc(x), trunc(x));
        same("sqrt", x, 0, rv_sqrt(x), sqrt(x));
        same("fmod", x, y, rv_fmod(x, y), fmod(x, y));
        same("ldexp", x, k, rv_ldexp(x, k), ldexp(x, k));
        double f1 = rv_modf(x, &w1), f2 = modf(x, &w2);
        same("modf", x, 0, f1, f2);
        same("modf's whole part", x, 0, w1, w2);
        double m1 = rv_frexp(x, &e1), m2 = frexp(x, &e2);
        same("frexp", x, 0, m1, m2);
        if (isfinite(x) && x != 0 && e1 != e2 && bad++ < 20) printf("frexp(%a): exponent %d, the host has %d\n", x, e1, e2);
    }
    printf("math.c on the host: 9 functions, %ld inputs each, %ld results that differ from the host's\n", n, bad);
    return bad != 0;
}
