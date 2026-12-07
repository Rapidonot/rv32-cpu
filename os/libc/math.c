/* math.c - the part of math.h that is exact.
 *
 * fabs, floor, ceil, trunc, modf, frexp and fmod have exact results, and
 * ldexp and sqrt are rounded correctly (to nearest, ties to even). All of
 * them work on the 64 bits of the double with whole-number arithmetic and
 * never call libgcc's floating-point routines, so they cost tens of
 * instructions, not thousands. The functions that need approximation (exp,
 * log, pow, the trigonometric ones) are not here yet.
 */
#include <math.h>
#include <stdint.h>

double __make_double(int neg, uint64_t m, int e2, int sticky);     /* float.c: the nearest double to m * 2^e2 */

static uint64_t bits_of(double d) { union { double d; uint64_t u; } x; x.d = d; return x.u; }
static double from_bits(uint64_t u) { union { double d; uint64_t u; } x; x.u = u; return x.d; }
#define SIGN   (1ull << 63)
#define EXP(b) ((int)((b) >> 52 & 0x7ff))
#define FRAC   ((1ull << 52) - 1)

double fabs(double x) { return from_bits(bits_of(x) & ~SIGN); }

/* Rounding to a whole number: toward zero, or away from it when up says
 * so and something was cut off. */
static double to_whole(double x, int away) {
    uint64_t b = bits_of(x);
    int e = EXP(b) - 1023;
    if (e >= 52) return x;                              /* whole already, or infinite, or not a number */
    if (e < 0) {
        if (!(b << 1)) return x;                        /* zero keeps its sign */
        return from_bits((b & SIGN) | (away ? 0x3ffull << 52 : 0));
    }
    uint64_t cut = FRAC >> e;
    if (!(b & cut)) return x;
    b &= ~cut;
    if (away) b += cut + 1;                             /* the carry may move the exponent: that is right */
    return from_bits(b);
}

double trunc(double x) { return to_whole(x, 0); }
double floor(double x) { return to_whole(x, (int)(bits_of(x) >> 63)); }
double ceil(double x) { return to_whole(x, !(bits_of(x) >> 63)); }

double modf(double x, double *whole) {
    uint64_t b = bits_of(x);
    *whole = trunc(x);
    if (EXP(b) == 0x7ff) return b & FRAC ? x : from_bits(b & SIGN);     /* an infinity has no fraction */
    uint64_t wb = bits_of(*whole);
    if (wb == b) return from_bits(b & SIGN);
    /* x - whole is exact: the bits below the point, moved up. */
    int e = EXP(b) - 1023;
    if (e < 0) return x;
    uint64_t f = (b & FRAC) & (FRAC >> e);
    return __make_double((int)(b >> 63), f, EXP(b) - 1075, 0);
}

double frexp(double x, int *exp) {
    uint64_t b = bits_of(x);
    int e = EXP(b);
    *exp = 0;
    if (e == 0x7ff || !(b << 1)) return x;
    if (e == 0) {                                       /* subnormal: bring the leading bit up first */
        uint64_t m = b & FRAC;
        int shift = 0;
        while (!(m >> 52)) { m <<= 1; shift++; }
        b = (b & SIGN) | (m & FRAC);
        e = 1 - shift;
    }
    *exp = e - 1022;
    return from_bits((b & ~(0x7ffull << 52)) | 0x3feull << 52);
}

double ldexp(double x, int n) {
    uint64_t b = bits_of(x);
    int e = EXP(b);
    if (e == 0x7ff || !(b << 1)) return x;
    uint64_t m = b & FRAC;
    if (e) m |= 1ull << 52; else e = 1;
    if (n > 5000) n = 5000;
    if (n < -5000) n = -5000;
    return __make_double((int)(b >> 63), m, e - 1075 + n, 0);
}

/* The remainder of x / y with the sign of x: exact, by long division on
 * the two mantissas, a bit of quotient at a time. */
double fmod(double x, double y) {
    uint64_t bx = bits_of(x), by = bits_of(y);
    int ex = EXP(bx), ey = EXP(by), neg = (int)(bx >> 63);
    if (ex == 0x7ff || !(by << 1) || (ey == 0x7ff && (by & FRAC)))
        return from_bits(0x7ff8ull << 48);              /* x not finite, y zero, or y not a number */
    if (ey == 0x7ff || !(bx << 1)) return x;
    uint64_t mx = bx & FRAC, my = by & FRAC;
    if (ex) mx |= 1ull << 52; else ex = 1;
    if (ey) my |= 1ull << 52; else ey = 1;
    while (!(mx >> 52)) { mx <<= 1; ex--; }             /* subnormals: line the leading bits up */
    while (!(my >> 52)) { my <<= 1; ey--; }
    if (ex < ey) return x;
    for (; ex > ey; ex--) {
        if (mx >= my) mx -= my;
        mx <<= 1;
    }
    if (mx >= my) mx -= my;
    return __make_double(neg, mx, ey - 1075, 0);
}

/* The square root, a bit at a time: 54 bits of root and whether there is a
 * remainder are what correct rounding needs. */
double sqrt(double x) {
    uint64_t b = bits_of(x);
    int e = EXP(b);
    if (!(b << 1)) return x;                            /* zero, with its sign */
    if (e == 0x7ff) return b & FRAC ? x : (b >> 63 ? from_bits(0x7ff8ull << 48) : x);
    if (b >> 63) return from_bits(0x7ff8ull << 48);     /* negative */
    uint64_t m = b & FRAC;
    if (e) m |= 1ull << 52; else e = 1;
    while (!(m >> 52)) { m <<= 1; e--; }
    int e2 = e - 1075;                                  /* x = m * 2^e2, m in [2^52, 2^53) */
    if (e2 & 1) { m <<= 1; e2--; }                      /* an even exponent: m in [2^52, 2^54) */
    /* The radicand is m * 2^54: 108 bits, the 54 of m and 54 zeros, taken
     * two at a time from the top. */
    uint64_t root = 0, rem = 0;
    for (int i = 0; i < 54; i++) {
        int two = i < 27 ? (int)(m >> (52 - 2 * i) & 3) : 0;
        rem = rem << 2 | (uint64_t)two;
        uint64_t trial = root << 2 | 1;
        root <<= 1;
        if (rem >= trial) { rem -= trial; root |= 1; }
    }
    /* sqrt(m * 2^54) = root (and a bit), so sqrt(x) = root * 2^(e2/2 - 27). */
    return __make_double(0, root, (e2 >> 1) - 27, rem != 0);
}

/* ---- approximations ----------------------------------------------------------- */
/* From here on results are computed in floating point (libgcc's routines
 * on the real machine) and are close to the true value, not always the
 * nearest double. os/tests/mathhost.c measures how close, against the
 * host's library, and `make fp-host` holds each function to the bound
 * stated with it. */

/* ln 2 in two parts: the first has 21 zero bits at its end, so that k
 * times it is exact for every k an exponent can be. */
#define LN2_HI 6.93147180369123816490e-01
#define LN2_LO 1.90821492927058770002e-10

/* e^x. x = k ln 2 + r with |r| <= ln 2 / 2; e^r by its series up to
 * r^13 / 13!, which is below 2^-58 there; then times 2^k, exactly.
 * Measured: within 1 unit in the last place of the host's result. */
double exp(double x) {
    uint64_t b = bits_of(x);
    if (EXP(b) == 0x7ff) return b & FRAC ? x : (b >> 63 ? 0.0 : x);
    if (x > 709.782712893384) return HUGE_VAL;
    if (x < -745.14) return 0.0;
    double kf = floor(x * 1.4426950408889634 + 0.5);    /* x / ln 2, to the nearest whole number */
    int k = (int)kf;
    double r = (x - kf * LN2_HI) - kf * LN2_LO;
    static const double c[] = { 1.0 / 2, 1.0 / 6, 1.0 / 24, 1.0 / 120, 1.0 / 720, 1.0 / 5040, 1.0 / 40320,
                                1.0 / 362880, 1.0 / 3628800, 1.0 / 39916800, 1.0 / 479001600, 1.0 / 6227020800.0 };
    double q = c[11];
    for (int i = 10; i >= 0; i--) q = q * r + c[i];
    return ldexp(1.0 + (r + r * r * q), k);
}

/* ln x. x = m * 2^e with m in [sqrt(1/2), sqrt(2)); ln m = 2 atanh(s) for
 * s = (m - 1) / (m + 1), |s| < 0.1716, by its series up to s^23; then
 * e ln 2 is added, its large part exactly.
 * Measured: within 1 unit in the last place of the host's result. */
static double log_parts(double x, int *e) {
    double m = frexp(x, e);
    if (m < 0.70710678118654752440) { m *= 2; (*e)--; }
    double f = m - 1.0, s = f / (2.0 + f), z = s * s;
    static const double c[] = { 1.0 / 3, 1.0 / 5, 1.0 / 7, 1.0 / 9, 1.0 / 11, 1.0 / 13, 1.0 / 15, 1.0 / 17,
                                1.0 / 19, 1.0 / 21, 1.0 / 23 };
    double r = c[10];
    for (int i = 9; i >= 0; i--) r = r * z + c[i];
    /* ln m = 2s + 2s z r. Written as f - s (f - 2 z r): f is exact and
     * 2s = f - s f, so only the small term carries the division's error. */
    return f - s * (f - 2.0 * z * r);
}

static int log_special(double x, double *result) {
    uint64_t b = bits_of(x);
    if (!(b << 1)) { *result = -HUGE_VAL; return 1; }
    if (EXP(b) == 0x7ff && (b & FRAC)) { *result = x; return 1; }
    if (b >> 63) { *result = from_bits(0x7ff8ull << 48); return 1; }
    if (EXP(b) == 0x7ff) { *result = x; return 1; }
    return 0;
}

double log(double x) {
    double r;
    int e;
    if (log_special(x, &r)) return r;
    r = log_parts(x, &e);
    return e * LN2_HI + (r + e * LN2_LO);
}

/* Measured: within 1 unit in the last place (2 allowed); exact for powers of two. */
double log2(double x) {
    double r;
    int e;
    if (log_special(x, &r)) return r;
    r = log_parts(x, &e);
    return e + r * 1.4426950408889634074;
}

/* Measured: within 2 units in the last place. */
double log10(double x) {
    double r;
    int e;
    if (log_special(x, &r)) return r;
    r = log_parts(x, &e);
    return e * 3.01029995663611771306e-01 + (r * 4.34294481903251816668e-01 + e * 3.69423907715893078616e-13);
}
