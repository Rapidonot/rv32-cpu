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
double rv_exp(double), rv_log(double), rv_log2(double), rv_log10(double), rv_pow(double, double);
double rv_sin(double), rv_cos(double), rv_tan(double);
double rv_atan(double), rv_atan2(double, double), rv_asin(double), rv_acos(double);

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
static void near(int which, const char *what, double x, double got, double want, double bound);
static void same(const char *what, double x, double y, double got, double want) {
    if (bits_of(got) == bits_of(want) || (isnan(got) && isnan(want))) return;
    if (bad++ < 20) printf("%s(%a, %a): got %a, the host has %a\n", what, x, y, got, want);
}

/* For the approximate functions: how far apart, in units in the last place
 * of the host's result, and the worst seen for each function. */
static double worst[16];
#define POW_BOUND 1.0
static void near(int which, const char *what, double x, double got, double want, double bound) {
    if (bits_of(got) == bits_of(want) || (isnan(got) && isnan(want))) return;
    double err = 1e300;
    if (isfinite(got) && isfinite(want) && want != 0) {
        int e;
        frexp(want, &e);
        double ulp = ldexp(1.0, (e < -1021 ? -1021 : e) - 53);
        err = fabs(got - want) / ulp;
    }
    if (err > worst[which]) worst[which] = err;
    if (err > bound && bad++ < 20) printf("%s(%a): got %a, the host has %a: %.1f units apart, %.1f allowed\n", what, x, got, want, err, bound);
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
        /* exp over the whole range where it is finite and a little beyond;
         * the logarithms over everything. */
        double t = i % 3 == 0 ? x : ((double)(int64_t)(rnd() % 1500000001) - 750000000.0) / 1e6;
        near(0, "exp", t, rv_exp(t), exp(t), 1.0);
        near(1, "log", x, rv_log(x), log(x), 1.0);
        near(2, "log2", x, rv_log2(x), log2(x), 2.0);
        near(3, "log10", x, rv_log10(x), log10(x), 2.0);
        /* pow: anything to anything (mostly special cases and overflow),
         * then the ranges where the result is an ordinary number: bases
         * of every size with small exponents, bases near 1 with huge
         * ones, whole exponents, halves. Powers that are exact must be. */
        near(4, "pow", x, rv_pow(x, y), pow(x, y), POW_BOUND);
        double px = i % 2 ? fabs(x) : ldexp(1.0 + (double)(rnd() % 1000000) / 1e6, (int)(rnd() % 40) - 20);
        double py = ((double)(int64_t)(rnd() % 2000001) - 1000000.0) / (i % 4 == 0 ? 1e3 : 1e5);
        near(4, "pow", px, rv_pow(px, py), pow(px, py), POW_BOUND);
        double near1 = 1.0 + ((double)(int64_t)(rnd() % 2000001) - 1000000.0) / 1e9;
        double huge = ((double)(int64_t)(rnd() % 2000001) - 1000000.0) * 300.0;
        near(4, "pow", near1, rv_pow(near1, huge), pow(near1, huge), POW_BOUND);
        double wy = (double)((int)(rnd() % 129) - 64), wx = (double)((int)(rnd() % 41) - 20) / (i % 2 ? 1.0 : 4.0);
        near(4, "pow", wx, rv_pow(wx, wy), pow(wx, wy), POW_BOUND);
        near(4, "pow", fabs(x), rv_pow(fabs(x), 0.5), pow(fabs(x), 0.5), POW_BOUND);
        int k2 = (int)(rnd() % 2000) - 1000, k10 = (int)(rnd() % 23);
        same("pow(2, whole)", 2, k2, rv_pow(2.0, k2), pow(2.0, k2));
        same("pow(10, 0..22)", 10, k10, rv_pow(10.0, k10), pow(10.0, k10));
        /* sin, cos, tan: anything at all (mostly huge), then arguments of
         * ordinary size, and multiples of pi/2 as nearly as doubles get,
         * where everything hangs on the reduction. */
        double tx = i % 3 == 0 ? x : i % 3 == 1 ? ((double)(int64_t)(rnd() % 2000001) - 1000000.0) / 1e4
                                               : (double)(rnd() % 100000) * 1.5707963267948966;
        near(5, "sin", tx, rv_sin(tx), sin(tx), 1.0);
        near(6, "cos", tx, rv_cos(tx), cos(tx), 1.0);
        near(7, "tan", tx, rv_tan(tx), tan(tx), 2.0);
        /* The inverse functions: anything, then the unit interval, its
         * ends, and points of the plane of every kind. */
        double u = i % 4 == 0 ? x : i % 4 == 1 ? ((double)(int64_t)(rnd() % 2000001) - 1000000.0) / 1e6
                 : i % 4 == 2 ? 1.0 - ldexp((double)(rnd() % 1000 + 1), -(int)(rnd() % 50) - 10)
                              : ldexp((double)(rnd() % 1000 + 1), -(int)(rnd() % 60) - 10);
        near(8, "atan", tx, rv_atan(tx), atan(tx), 1.0);
        near(8, "atan", u, rv_atan(u), atan(u), 1.0);
        near(9, "asin", u, rv_asin(u), asin(u), 2.0);
        near(10, "acos", u, rv_acos(u), acos(u), 2.0);
        near(9, "asin", -u, rv_asin(-u), asin(-u), 2.0);
        near(10, "acos", -u, rv_acos(-u), acos(-u), 2.0);
        near(11, "atan2", x, rv_atan2(x, y), atan2(x, y), 2.0);
        near(11, "atan2", px, rv_atan2(py, px), atan2(py, px), 2.0);
        near(11, "atan2", wx, rv_atan2(wx, wy), atan2(wx, wy), 2.0);
        double p2 = ldexp(1.0, (int)(rnd() % 2098) - 1074);
        same("log2 of a power of two", p2, 0, rv_log2(p2), log2(p2));
    }
    printf("math.c on the host, approximations: worst distance from the host's result in units in the last place: "
           "exp %.2f, log %.2f, log2 %.2f, log10 %.2f, pow %.2f, sin %.2f, cos %.2f, tan %.2f, atan %.2f, asin %.2f, acos %.2f, atan2 %.2f\n",
           worst[0], worst[1], worst[2], worst[3], worst[4], worst[5], worst[6], worst[7], worst[8], worst[9], worst[10],
           worst[11]);
    printf("math.c on the host: %ld rounds; the 9 exact functions equal the host's bit for bit, the 12 approximate "
           "ones are within their bounds: %ld results that are not\n", n, bad);
    return bad != 0;
}
