/* math.c - the part of math.h that is exact.
 *
 * fabs, floor, ceil, trunc, modf, frexp and fmod have exact results, and
 * ldexp and sqrt are rounded correctly (to nearest, ties to even). All of
 * them work on the 64 bits of the double with whole-number arithmetic and
 * never call libgcc's floating-point routines, so they cost tens of
 * instructions, not thousands. The functions that need approximation (exp,
 * the logarithms, pow, the trigonometric ones and their inverses) follow
 * further down, each with the error it was measured to have.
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

/* ---- pow ---------------------------------------------------------------------- */
/* A number as the unevaluated sum of two doubles, hi + lo with lo below
 * half a unit in hi's last place: twice a double's precision. The three
 * steps below are the classical exact ones (Knuth, Dekker); they rely on
 * every operation being IEEE double with nothing kept in excess, which is
 * what libgcc's routines are. */
struct dd { double hi, lo; };

static struct dd two_sum(double a, double b) {
    struct dd r;
    r.hi = a + b;
    double bb = r.hi - a;
    r.lo = (a - (r.hi - bb)) + (b - bb);
    return r;
}

static struct dd two_prod(double a, double b) {     /* neither above 2^995 */
    struct dd r;
    double ca = 134217729.0 * a, cb = 134217729.0 * b;
    double ah = ca - (ca - a), al = a - ah, bh = cb - (cb - b), bl = b - bh;
    r.hi = a * b;
    r.lo = ((ah * bh - r.hi) + ah * bl + al * bh) + al * bl;
    return r;
}

static int is_whole(double y) { return floor(y) == y; }
static int is_odd(double y) { return fabs(y) < 9007199254740992.0 && is_whole(y) && fmod(y, 2.0) != 0.0; }

/* x^y for whole y up to 1,024 in size: squaring and multiplying with pairs
 * of doubles, so that a power that is a double comes out as exactly that
 * double (2^53, 10^15, 3^-0 ...). Returns 0 if a step left the range in
 * which that works; the caller then takes the other way. */
static int pow_whole(double x, int n, double *result) {
    struct dd r = { 1.0, 0.0 }, b = { x, 0.0 };
    int neg = n < 0;
    if (neg) n = -n;
    for (;;) {
        if (n & 1) {
            struct dd t = two_prod(r.hi, b.hi);
            t.lo += r.hi * b.lo + r.lo * b.hi;
            r = two_sum(t.hi, t.lo);
        }
        n >>= 1;
        if (!n) break;
        struct dd t = two_prod(b.hi, b.hi);
        t.lo += 2.0 * b.hi * b.lo;
        b = two_sum(t.hi, t.lo);
        if (!(fabs(b.hi) < 1e150 && fabs(b.hi) > 1e-150)) return 0;
    }
    if (!(fabs(r.hi) < 1e290 && fabs(r.hi) > 1e-290)) return 0;
    if (neg) {
        /* 1 / (hi + lo): the quotient by hi, corrected by what it leaves. */
        double q = 1.0 / r.hi;
        struct dd p = two_prod(q, r.hi);
        *result = q + ((1.0 - p.hi) - p.lo - q * r.lo) / r.hi;
    } else {
        *result = r.hi + r.lo;
    }
    return 1;
}

/* The constants that need more digits than a double has: 2/pi, pi, and the
 * tables of ln(i/32) and atan(i/16) as pairs (scripts/gen_mathtab.py). */
#include "mathtab.h"

/* x^y. The special cases are the C standard's (F.10.4.4). Otherwise
 * y * ln x is formed as a pair of doubles, with ln x itself a pair (the
 * quotient s of the series above carried to twice the precision), because
 * an error of one part in 2^53 in a product near 700 would be hundreds of
 * units in the result's last place; then e to that power as in exp().
 * Measured against the host: see `make fp-host`. */
double pow(double x, double y) {
    uint64_t bx = bits_of(x), by = bits_of(y);
    int xnan = EXP(bx) == 0x7ff && (bx & FRAC), ynan = EXP(by) == 0x7ff && (by & FRAC);
    /* A signalling not-a-number is an error whatever it meets; a quiet one
     * is not, if the answer does not depend on it. */
    if ((xnan && !(bx >> 51 & 1)) || (ynan && !(by >> 51 & 1))) return from_bits(0x7ff8ull << 48);
    if (!(by << 1) || x == 1.0) return 1.0;             /* also for a y or an x that is not a number */
    if (xnan || ynan) return from_bits(0x7ff8ull << 48);
    double ax = fabs(x);
    if (EXP(by) == 0x7ff) {                             /* y infinite */
        if (ax == 1.0) return 1.0;
        return (ax < 1.0) == (by >> 63 != 0) ? HUGE_VAL : 0.0;
    }
    int odd = is_odd(y), yneg = (int)(by >> 63);
    if (EXP(bx) == 0x7ff || !(bx << 1)) {               /* x infinite or zero */
        int to_zero = (EXP(bx) == 0x7ff) == yneg;       /* inf^negative and 0^positive */
        double r = to_zero ? 0.0 : HUGE_VAL;
        return (bx >> 63) && odd ? -r : r;
    }
    if (bx >> 63) {
        if (!is_whole(y)) return from_bits(0x7ff8ull << 48);
        double r = pow(ax, y);
        return odd ? -r : r;
    }
    if (y == 1.0) return x;
    double whole;
    if (is_whole(y) && fabs(y) <= 1024.0 && pow_whole(x, (int)y, &whole)) return whole;

    /* ln x = e ln 2 + ln c + ln(m / c), with m in [sqrt(1/2), sqrt(2)) and c
     * the nearest 32nd to m: ln c comes from the table, as a pair, and
     * m / c is so close to 1 (within 1/45) that the series' terms after
     * the first are below 2^-20 of the whole and a double is enough for
     * them. The first term, 2s, is carried as a pair. */
    int e;
    double m = frexp(x, &e);
    if (m < 0.70710678118654752440) { m *= 2; e--; }
    int ci = (int)(m * 32.0 + 0.5);
    double cc = ci / 32.0, f = m - cc;                  /* exact: m and c are within a factor of two */
    struct dd den = two_sum(m, cc);
    double s = f / den.hi;
    struct dd sp = two_prod(s, den.hi);
    double s_lo = (((f - sp.hi) - sp.lo) - s * den.lo) / den.hi;
    double z = s * s;
    double r = 1.0 / 3 + z * (1.0 / 5 + z * (1.0 / 7 + z * (1.0 / 9)));
    struct dd lm = two_sum(ln_32nds[ci - 22].hi, 2.0 * s);
    lm.lo += ln_32nds[ci - 22].lo + 2.0 * s_lo + 2.0 * s * z * r;
    struct dd l = two_sum(e * LN2_HI, lm.hi);
    l = two_sum(l.hi, l.lo + lm.lo + e * LN2_LO);

    if (fabs(y) > 1e19) return (l.hi < 0) == !yneg ? 0.0 : HUGE_VAL;   /* ln x is not zero here: x is not 1 */
    struct dd p = two_prod(y, l.hi);
    p.lo += y * l.lo;
    if (p.hi > 709.79) return HUGE_VAL;
    if (p.hi < -745.2) return 0.0;
    double kf = floor(p.hi * 1.4426950408889634 + 0.5);
    double t = ((p.hi - kf * LN2_HI) - kf * LN2_LO) + p.lo;
    static const double d[] = { 1.0 / 2, 1.0 / 6, 1.0 / 24, 1.0 / 120, 1.0 / 720, 1.0 / 5040, 1.0 / 40320,
                                1.0 / 362880, 1.0 / 3628800, 1.0 / 39916800, 1.0 / 479001600, 1.0 / 6227020800.0 };
    double q = d[11];
    for (int i = 10; i >= 0; i--) q = q * t + d[i];
    return ldexp(1.0 + (t + t * t * q), (int)kf);
}

/* ---- sin, cos, tan ------------------------------------------------------------ */
/* x = n pi/2 + r with |r| <= pi/4: returns n modulo 4 and r as a pair.
 * Done exactly for every x, however large (Payne and Hanek's way): x is
 * M * 2^E with M a whole number of 53 bits; of the product M * (2/pi) only
 * the two bits above the binary point and the bits below it matter, and
 * those depend on a window of 192 bits of 2/pi, which the table has for
 * every E a double can have. */
static uint32_t pi_word(int i) { return i >= 0 && i < 38 ? two_over_pi[i] : 0; }

static int reduce(double x, struct dd *r) {
    uint64_t b = bits_of(x);
    int neg = (int)(b >> 63);
    double ax = fabs(x);
    if (ax <= 0.78539816339744830962) { r->hi = x; r->lo = 0; return 0; }
    uint64_t m = (b & FRAC) | 1ull << 52;       /* x is at least pi/4: not subnormal */
    int e = EXP(b) - 1075;                      /* |x| = m * 2^e */
    /* Bit j of 2/pi (j = 1 is the first after the point) has weight 2^-j;
     * times 2^e that is 2^(e-j). The window: the 192 bits from weight
     * 2^(10) down in the product's terms, that is j from e - 10 on. */
    int first = e - 10;                         /* may be below 1: those bits are zero */
    uint32_t w[6];
    for (int i = 0; i < 6; i++) {
        /* word i of the window holds bits first + 32 i ... first + 32 i + 31 */
        int j = first + 32 * i - 1;             /* counted from 0 at the first place after the point */
        int word = j >= 0 ? j / 32 : -((-j + 31) / 32), off = j - word * 32;
        w[i] = off ? pi_word(word) << off | pi_word(word + 1) >> (32 - off) : pi_word(word);
    }
    /* p = m * window: 53 + 192 bits in eight words, most significant first.
     * The window's top bit has weight 2^(e - first) = 2^10 times 2^-0... so
     * in p the binary point lies 245 - 53 - 11 = 181 bits above the bottom. */
    uint32_t p[8] = { 0 };
    uint32_t mw[2] = { (uint32_t)(m >> 32), (uint32_t)m };
    for (int i = 5; i >= 0; i--) {
        uint64_t carry = 0;
        for (int k = 1; k >= 0; k--) {
            uint64_t t = (uint64_t)w[i] * mw[k] + p[i + k + 1] + carry;
            p[i + k + 1] = (uint32_t)t;
            carry = t >> 32;
        }
        p[i] += (uint32_t)carry;
    }
    /* 256 bits; the point is 181 bits above the bottom: bit 181 and 182 are
     * n modulo 4, bits 180 ... 0 the fraction. */
    int n = (int)(p[2] >> 21 & 3);              /* bits 181, 182: word 2 holds bits 191 ... 160 */
    /* The fraction's first 128 bits, as two 64-bit numbers. */
    uint64_t f1 = ((uint64_t)(p[2] & 0x1fffff) << 43) | ((uint64_t)p[3] << 11) | (p[4] >> 21);
    uint64_t f2 = ((uint64_t)(p[4] & 0x1fffff) << 43) | ((uint64_t)p[5] << 11) | (p[6] >> 21);
    int minus = 0;
    if (f1 >> 63) {                             /* a half or more: the next multiple is nearer */
        n = (n + 1) & 3;
        f1 = ~f1; f2 = ~f2;                     /* 1 - f, but for one unit at the very bottom */
        minus = 1;
    }
    /* f as a pair of doubles, then times pi/2. */
    double fh = __make_double(0, f1, -64, f2 != 0);
    uint64_t back = bits_of(fh);
    /* what f1 has beyond fh: exact in whole numbers */
    double fl;
    {
        int be = EXP(back) ? EXP(back) - 1075 : -1074;
        uint64_t bm = (back & FRAC) | (EXP(back) ? 1ull << 52 : 0);
        /* fh = bm * 2^be; f1 * 2^-64 - fh, with be + 64 >= 0 bits to shift */
        int sh = be + 64;                       /* negative when f1 is short and fh holds all of it */
        uint64_t whole = sh >= 64 ? 0 : sh >= 0 ? bm << sh : bm >> -sh;
        if (f1 >= whole) fl = __make_double(0, f1 - whole, -64, 0) + __make_double(0, f2, -128, 0);
        else fl = -(__make_double(0, whole - f1, -64, 0) - __make_double(0, f2, -128, 0));
    }
    struct dd t = two_prod(fh, pi_half.hi);
    t.lo += fh * pi_half.lo + fl * pi_half.hi;
    *r = two_sum(t.hi, t.lo);
    if (minus) { r->hi = -r->hi; r->lo = -r->lo; }
    if (neg) { n = (4 - n) & 3; r->hi = -r->hi; r->lo = -r->lo; }
    return n;
}

/* sin and cos of hi + lo, |hi + lo| <= pi/4, by their series: up to
 * r^17/17! and r^18/18!, below 2^-60 of the result there. */
static double sin_kernel(struct dd r) {
    double z = r.hi * r.hi;
    static const double c[] = { -1.0 / 6, 1.0 / 120, -1.0 / 5040, 1.0 / 362880, -1.0 / 39916800,
                                1.0 / 6227020800.0, -1.0 / 1307674368000.0, 1.0 / 355687428096000.0 };
    double q = c[7];
    for (int i = 6; i >= 0; i--) q = q * z + c[i];
    return r.hi + (r.lo + r.hi * z * q);
}

static double cos_kernel(struct dd r) {
    double z = r.hi * r.hi;
    static const double c[] = { 1.0 / 24, -1.0 / 720, 1.0 / 40320, -1.0 / 3628800, 1.0 / 479001600,
                                -1.0 / 87178291200.0, 1.0 / 20922789888000.0, -1.0 / 6402373705728000.0 };
    double q = c[7];
    for (int i = 6; i >= 0; i--) q = q * z + c[i];
    /* 1 - z/2 + z^2 q - hi lo, with the subtraction from 1 kept exact. */
    double hz = 0.5 * z, w = 1.0 - hz;
    return w + (((1.0 - w) - hz) + (z * z * q - r.hi * r.lo));
}

static int trig_special(double x, double *result) {
    uint64_t b = bits_of(x);
    if (EXP(b) != 0x7ff) return 0;
    *result = from_bits(0x7ff8ull << 48);       /* of an infinity or of what is not a number */
    return 1;
}

double sin(double x) {
    struct dd r;
    double s;
    if (trig_special(x, &s)) return s;
    if (!(bits_of(x) << 1)) return x;           /* a zero keeps its sign */
    switch (reduce(x, &r)) {
    case 0:  return sin_kernel(r);
    case 1:  return cos_kernel(r);
    case 2:  return -sin_kernel(r);
    default: return -cos_kernel(r);
    }
}

double cos(double x) {
    struct dd r;
    double s;
    if (trig_special(x, &s)) return s;
    switch (reduce(x, &r)) {
    case 0:  return cos_kernel(r);
    case 1:  return -sin_kernel(r);
    case 2:  return -cos_kernel(r);
    default: return sin_kernel(r);
    }
}

double tan(double x) {
    struct dd r;
    double s;
    if (trig_special(x, &s)) return s;
    if (!(bits_of(x) << 1)) return x;
    int n = reduce(x, &r);
    double sn = sin_kernel(r), cs = cos_kernel(r);
    return n & 1 ? -cs / sn : sn / cs;
}

/* ---- atan, atan2, asin, acos --------------------------------------------------- */
/* atan of v in [0, 1]: v = c + (v - c) with c the nearest 16th, and
 * atan v = atan c + atan t for t = (v - c) / (1 + v c), which is at most
 * 1/32 in size, so that its series needs six terms; atan c is in the
 * table as a pair. Returned as a pair, for the callers that subtract it
 * from pi or pi/2. */
static struct dd atan_01(double v) {
    int ci = (int)(v * 16.0 + 0.5);
    double c = ci / 16.0;
    double t = ci ? (v - c) / (1.0 + v * c) : v;
    double z = t * t;
    double q = -1.0 / 3 + z * (1.0 / 5 + z * (-1.0 / 7 + z * (1.0 / 9 + z * (-1.0 / 11))));
    struct dd r = two_sum(atan_16ths[ci].hi, t);
    r.lo += atan_16ths[ci].lo + t * z * q;
    return r;
}

/* atan of a quotient num / den of two numbers that are not negative, not
 * both zero and not both infinite: the smaller over the larger, and the
 * complement to pi/2 if that turned them round. */
static struct dd atan_ratio(double num, double den) {
    if (num <= den) return atan_01(num / den);
    struct dd a = atan_01(den / num);
    struct dd r = two_sum(pi_half.hi, -a.hi);
    r.lo += pi_half.lo - a.lo;
    return r;
}

/* Measured: within 1 unit in the last place of the host's result. */
double atan(double x) {
    uint64_t b = bits_of(x);
    if (EXP(b) == 0x7ff && (b & FRAC)) return x;
    if (!(b << 1)) return x;
    struct dd a = atan_ratio(fabs(x), 1.0);
    double r = a.hi + a.lo;
    return b >> 63 ? -r : r;
}

/* The angle of the point (x, y): the standard's special cases, then atan
 * of |y| / |x|, taken from pi where x is negative.
 * Measured: within 2 units in the last place of the host's result. */
double atan2(double y, double x) {
    uint64_t bx = bits_of(x), by = bits_of(y);
    int xneg = (int)(bx >> 63), yneg = (int)(by >> 63);
    if ((EXP(bx) == 0x7ff && (bx & FRAC)) || (EXP(by) == 0x7ff && (by & FRAC))) return from_bits(0x7ff8ull << 48);
    double ax = fabs(x), ay = fabs(y);
    struct dd a;
    if (!(by << 1)) { a.hi = 0.0; a.lo = 0.0; }                 /* on the x axis */
    else if (EXP(bx) == 0x7ff && EXP(by) == 0x7ff) { a.hi = 0.5 * pi_half.hi; a.lo = 0.5 * pi_half.lo; }
    else a = atan_ratio(ay, ax);                                /* x zero or y infinite give pi/2 by themselves */
    if (xneg) {
        struct dd r = two_sum(pi_whole.hi, -a.hi);
        r.lo += pi_whole.lo - a.lo;
        a = r;
    }
    double r = a.hi + a.lo;
    return yneg ? -r : r;
}

/* asin x is the angle of (sqrt(1 - x^2), x) and acos x that of
 * (x, sqrt(1 - x^2)); 1 - x^2 as (1 - x)(1 + x), whose first factor is
 * exact where it matters, near 1.
 * Measured: within 2 units in the last place of the host's results. */
double asin(double x) {
    if (!(fabs(x) <= 1.0)) return from_bits(0x7ff8ull << 48);
    if (!(bits_of(x) << 1)) return x;
    return atan2(x, sqrt((1.0 - x) * (1.0 + x)));
}

double acos(double x) {
    if (!(fabs(x) <= 1.0)) return from_bits(0x7ff8ull << 48);
    if (x == 1.0) return 0.0;
    return atan2(sqrt((1.0 - x) * (1.0 + x)), x);
}
