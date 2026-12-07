/* float.c - doubles to text and back, exactly.
 *
 * The core has no floating-point unit; a double is 64 bits that libgcc's
 * routines compute with. Nothing here computes with doubles at all: both
 * directions work on the bits, with whole numbers as long as they need to
 * be, so every result is the correctly rounded one (round to nearest, ties
 * to even), for every input and every precision.
 *
 *   to text:   a double is m * 2^e with m < 2^53. Its decimal expansion is
 *              finite (at most 309 digits before the point, 1074 after),
 *              so it is written out in full and rounded as text.
 *   from text: the digits are a whole number D and the value is D * 10^k.
 *              For k >= 0 that product is computed; for k < 0, D is shifted
 *              left until D * 2^s / 10^-k has more than 64 bits, and the
 *              remainders of the division say whether anything was lost.
 *              The top 64 bits and that one "something was lost" flag are
 *              all that rounding needs.
 */
#include <ctype.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* ---- whole numbers of many words ------------------------------------------ */
#define LIMBS 232                       /* 7,424 bits: see strtod for why that is enough */
struct big { uint32_t w[LIMBS]; int n; };       /* little-endian, w[n-1] != 0, n = 0 for zero */

static void big_set(struct big *b, uint64_t v) {
    b->n = 0;
    if (v) b->w[b->n++] = (uint32_t)v;
    if (v >> 32) b->w[b->n++] = (uint32_t)(v >> 32);
}

static void big_mul_add(struct big *b, uint32_t mul, uint32_t add) {
    uint64_t carry = add;
    for (int i = 0; i < b->n; i++) {
        carry += (uint64_t)b->w[i] * mul;
        b->w[i] = (uint32_t)carry;
        carry >>= 32;
    }
    if (carry && b->n < LIMBS) b->w[b->n++] = (uint32_t)carry;
}

/* Divide by a small number; returns the remainder. */
static uint32_t big_div(struct big *b, uint32_t div) {
    uint64_t rem = 0;
    for (int i = b->n - 1; i >= 0; i--) {
        rem = rem << 32 | b->w[i];
        b->w[i] = (uint32_t)(rem / div);
        rem %= div;
    }
    while (b->n && !b->w[b->n - 1]) b->n--;
    return (uint32_t)rem;
}

static void big_shl(struct big *b, int bits) {
    int words = bits / 32, rest = bits % 32;
    if (!b->n) return;
    if (b->n + words + 1 > LIMBS) return;       /* cannot happen with the sizes strtod allows */
    b->w[b->n] = 0;
    for (int i = b->n; i >= 0; i--) {
        uint32_t hi = b->w[i], lo = i ? b->w[i - 1] : 0;
        b->w[i + words] = rest ? (hi << rest | lo >> (32 - rest)) : hi;
    }
    /* The loop above wrote word i from words i and i-1 of the old value,
     * top down, so nothing was overwritten before it was read. */
    for (int i = 0; i < words; i++) b->w[i] = 0;
    b->n += words + 1;
    while (b->n && !b->w[b->n - 1]) b->n--;
}

static int big_bits(const struct big *b) {
    if (!b->n) return 0;
    int n = b->n * 32;
    for (uint32_t top = b->w[b->n - 1]; !(top & 0x80000000u); top <<= 1) n--;
    return n;
}

/* Bit i of the number. */
static int big_bit(const struct big *b, int i) {
    return i >= 0 && i / 32 < b->n ? (b->w[i / 32] >> (i % 32)) & 1 : 0;
}

/* ---- the bits of a double --------------------------------------------------- */
static uint64_t bits_of(double d) { union { double d; uint64_t u; } x; x.d = d; return x.u; }
static double from_bits(uint64_t u) { union { double d; uint64_t u; } x; x.u = u; return x.d; }

/* The double nearest to m * 2^e2, where sticky says that the true value is
 * a little more than that (less than one unit of m more). */
double __make_double(int neg, uint64_t m, int e2, int sticky) {
    uint64_t sign = (uint64_t)neg << 63;
    if (!m) return from_bits(sign);
    while (!(m >> 63)) { m <<= 1; e2--; }       /* exact: sticky stays below the lowest bit */
    int exp = e2 + 63;                          /* the value is 1.xxx * 2^exp */
    if (exp > 1023) return from_bits(sign | 0x7ffull << 52);
    int drop = 11;                              /* 64 bits down to 53 */
    if (exp < -1022) drop += -1022 - exp;       /* fewer for a subnormal */
    uint64_t kept, rest, half;
    if (drop >= 64) {
        kept = 0;
        half = drop == 64 ? 1ull << 63 : 0;
        rest = drop == 64 ? m : 0;
        if (drop > 64) sticky = 1;              /* below half of the smallest subnormal */
    } else {
        kept = m >> drop;
        rest = m & ((1ull << drop) - 1);
        half = 1ull << (drop - 1);
    }
    if (rest > half || (rest == half && (sticky || (kept & 1)))) {
        if (!(drop > 64)) kept++;
    }
    uint64_t bits;
    if (exp < -1022) bits = kept;               /* subnormal, or the smallest normal if it rounded up */
    else bits = ((uint64_t)(exp + 1022) << 52) + kept;     /* kept has the hidden bit; a carry moves the exponent */
    if (bits >= 0x7ffull << 52) bits = 0x7ffull << 52;
    return from_bits(sign | bits);
}

/* ---- from text --------------------------------------------------------------- */
static int same_word(const char *s, const char *word) {
    for (; *word; s++, word++)
        if (tolower((unsigned char)*s) != *word) return 0;
    return 1;
}

static int hex_digit(int c) {
    return isdigit(c) ? c - '0' : isxdigit(c) ? tolower(c) - 'a' + 10 : -1;
}

double strtod(const char *text, char **end) {
    const char *s = text;
    int neg = 0;
    while (isspace((unsigned char)*s)) s++;
    if (*s == '+' || *s == '-') neg = *s++ == '-';
    if (end) *end = (char *)text;

    if (same_word(s, "inf")) {
        s += same_word(s, "infinity") ? 8 : 3;
        if (end) *end = (char *)s;
        return from_bits((uint64_t)neg << 63 | 0x7ffull << 52);
    }
    if (same_word(s, "nan")) {
        if (end) *end = (char *)s + 3;
        return from_bits((uint64_t)neg << 63 | 0x7ff8ull << 48);
    }

    if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X') &&
        (hex_digit((unsigned char)s[2]) >= 0 || (s[2] == '.' && hex_digit((unsigned char)s[3]) >= 0))) {
        /* Hexadecimal: the digits are the bits. Keep the first 64 of them
         * and remember whether any others were set. */
        uint64_t m = 0;
        int e2 = 0, sticky = 0, point = 0, any = 0;
        for (s += 2; ; s++) {
            int d = hex_digit((unsigned char)*s);
            if (*s == '.' && !point) { point = 1; continue; }
            if (d < 0) break;
            any = 1;
            if (m >> 60) { sticky |= d != 0; if (!point) e2 += 4; }
            else { m = m << 4 | (uint64_t)d; if (point) e2 -= 4; }
        }
        (void)any;
        if (end) *end = (char *)s;
        if (*s == 'p' || *s == 'P') {
            const char *p = s + 1;
            int eneg = 0, e = 0;
            if (*p == '+' || *p == '-') eneg = *p++ == '-';
            if (isdigit((unsigned char)*p)) {
                for (; isdigit((unsigned char)*p); p++)
                    if (e < 100000) e = e * 10 + (*p - '0');
                e2 += eneg ? -e : e;
                if (end) *end = (char *)p;
            }
        }
        if (e2 > 5000) e2 = 5000;
        if (e2 < -5000) e2 = -5000;
        return __make_double(neg, m, e2, sticky);
    }

    /* Decimal: D is the digits as a whole number, the value D * 10^dexp.
     * At most MAXDIG digits go into D. A double's rounding boundaries have
     * at most 767 significant digits, so with 800 kept, digits beyond them
     * can decide nothing except "a little more", which is the sticky flag. */
    enum { MAXDIG = 800 };
    static struct big d;
    uint32_t chunk = 0;
    int nchunk = 0, nd = 0, dexp = 0, sticky = 0, point = 0, any = 0;
    d.n = 0;
    for (; ; s++) {
        if (*s == '.' && !point) { point = 1; continue; }
        if (!isdigit((unsigned char)*s)) break;
        any = 1;
        if (nd == 0 && *s == '0') {             /* leading zeros carry no digits */
            if (point) dexp--;
            continue;
        }
        if (nd < MAXDIG) {
            chunk = chunk * 10 + (uint32_t)(*s - '0');
            nd++;
            if (++nchunk == 9) { big_mul_add(&d, 1000000000u, chunk); chunk = 0; nchunk = 0; }
            if (point) dexp--;
        } else {
            sticky |= *s != '0';
            if (!point) dexp++;
        }
    }
    if (!any) return 0.0;                       /* not a number: end stays at the start */
    static const uint32_t pow10[10] = { 1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000 };
    if (nchunk) big_mul_add(&d, pow10[nchunk], chunk);
    if (end) *end = (char *)s;
    if (*s == 'e' || *s == 'E') {
        const char *p = s + 1;
        int eneg = 0, e = 0;
        if (*p == '+' || *p == '-') eneg = *p++ == '-';
        if (isdigit((unsigned char)*p)) {
            for (; isdigit((unsigned char)*p); p++)
                if (e < 100000) e = e * 10 + (*p - '0');
            dexp += eneg ? -e : e;
            if (end) *end = (char *)p;
        }
    }
    if (!d.n) return from_bits((uint64_t)neg << 63);
    if (nd + dexp > 310) return from_bits((uint64_t)neg << 63 | 0x7ffull << 52);
    if (nd + dexp < -330) return __make_double(neg, 1, -5000, 1);

    int shift = 0;
    if (dexp >= 0) {
        for (; dexp >= 9; dexp -= 9) big_mul_add(&d, 1000000000u, 0);
        if (dexp) big_mul_add(&d, pow10[dexp], 0);
    } else {
        /* 10^k has at most k * 3402 / 1024 + 1 bits. With the shift below
         * the quotient has at least 66: at most 800 * 3.33 bits of digits,
         * 66 more, and 3.33 bits for each of at most 1,130 powers of ten,
         * which is where LIMBS comes from. */
        int k = -dexp;
        shift = 66 + (k * 3402) / 1024 + 1 - big_bits(&d);
        if (shift < 0) shift = 0;
        big_shl(&d, shift);
        for (; k >= 9; k -= 9) sticky |= big_div(&d, 1000000000u) != 0;
        if (k) sticky |= big_div(&d, pow10[k]) != 0;
    }
    int len = big_bits(&d);
    uint64_t m = 0;
    for (int i = len - 1; i >= 0 && i >= len - 64; i--) m = m << 1 | (uint64_t)big_bit(&d, i);
    int low = len > 64 ? len - 64 : 0;
    for (int i = 0; i < low && !sticky; i += 1)
        if (i % 32 == 0 && i + 32 <= low) { sticky |= d.w[i / 32] != 0; i += 31; }
        else sticky |= big_bit(&d, i);
    return __make_double(neg, m, low - shift, sticky);
}

double atof(const char *s) { return strtod(s, 0); }

/* ---- to text ------------------------------------------------------------------ */
/* The exact decimal digits of a finite double's magnitude: digits[0..*npoint)
 * before the point (at least one), digits[*npoint..n) after it; returns n. */
#define MAXDIGITS (310 + 1076)
static int exact_digits(uint64_t bits, char *digits, int *npoint) {
    static struct big b;
    int exp = (int)(bits >> 52 & 0x7ff), n = 0;
    uint64_t m = bits & ((1ull << 52) - 1);
    int e = exp ? exp - 1075 : -1074;
    if (exp) m |= 1ull << 52;

    /* The whole part: m * 2^e for e >= 0, m >> -e otherwise. */
    char tmp[320];
    int nt = 0;
    if (e >= 0) { big_set(&b, m); big_shl(&b, e); }
    else big_set(&b, -e < 64 ? m >> -e : 0);
    while (b.n) {
        uint32_t r = big_div(&b, 1000000000u);
        for (int i = 0; i < 9 && (b.n || r); i++) { tmp[nt++] = (char)('0' + r % 10); r /= 10; }
    }
    if (!nt) tmp[nt++] = '0';
    while (nt) digits[n++] = tmp[--nt];
    *npoint = n;

    /* The fraction: the low -e bits of m, as a number below 2^w. Times
     * 10^9 over and over; what rises above bit w is the next nine digits. */
    if (e < 0) {
        int w = -e;
        big_set(&b, w < 64 ? m & ((1ull << w) - 1) : m);
        while (b.n) {
            big_mul_add(&b, 1000000000u, 0);
            uint32_t top = 0;
            for (int i = w + 29; i >= w; i--) top = top << 1 | (uint32_t)big_bit(&b, i);
            /* Clear what was taken. */
            for (int i = w / 32; i < b.n; i++)
                b.w[i] = i == w / 32 ? b.w[i] & (uint32_t)((1ull << (w % 32)) - 1) : 0;
            while (b.n && !b.w[b.n - 1]) b.n--;
            for (int i = 8; i >= 0; i--) { digits[n + i] = (char)('0' + top % 10); top /= 10; }
            n += 9;
        }
        while (n > *npoint && digits[n - 1] == '0') n--;
    }
    return n;
}

/* Round the n digits to keep of them (ties to even on what follows); the
 * rest reads as zeros from then on. Returns 1 if the number grew by a
 * digit in front ("999" to "1000"), which the caller made room for at
 * digits[-1]. */
static int round_digits(char *digits, int n, int keep) {
    if (keep >= n) return 0;
    int up = 0;
    if (keep >= 0) {
        if (digits[keep] > '5') up = 1;
        else if (digits[keep] == '5') {
            int more = 0;
            for (int i = keep + 1; i < n; i++) more |= digits[i] != '0';
            up = more || (keep > 0 ? (digits[keep - 1] - '0') & 1 : 0);
        }
    }
    for (int i = keep < 0 ? 0 : keep; i < n; i++) digits[i] = '0';
    if (!up) return 0;
    for (int i = keep - 1; i >= 0; i--) {
        if (digits[i] != '9') { digits[i]++; return 0; }
        digits[i] = '0';
    }
    digits[-1] = '1';
    return 1;
}

/* Format a double as printf would: conv is e, f, g or a (or their capitals),
 * prec the precision or -1, alt the # flag. The text goes to out (at least
 * 1,500 bytes) without sign and without padding; returns its length. *neg
 * says whether a minus sign belongs in front. */
int __fmt_double(char *out, double value, int conv, int prec, int alt, int *neg) {
    static char store[MAXDIGITS + 16];
    char *digits = store + 1;                   /* store[0] is the room round_digits may need */
    uint64_t bits = bits_of(value);
    int upper = isupper(conv), n = 0;
    conv = tolower(conv);
    *neg = (int)(bits >> 63);
    bits &= ~(1ull << 63);
    if (bits >> 52 == 0x7ff) {
        const char *w = bits << 12 ? (upper ? "NAN" : "nan") : (upper ? "INF" : "inf");
        memcpy(out, w, 4);
        return 3;
    }

    if (conv == 'a') {
        /* 0x1.hhhhhhhhhhhhhp+d: the 52 bits after the leading one, in hex. */
        int exp = (int)(bits >> 52);
        uint64_t m = bits & ((1ull << 52) - 1);
        int lead = exp ? 1 : 0, e = exp ? exp - 1023 : (m ? -1022 : 0);
        if (prec >= 0 && prec < 13) {
            int drop = (13 - prec) * 4;
            uint64_t all = (uint64_t)lead << 52 | m, rest = all & ((1ull << drop) - 1), half = 1ull << (drop - 1);
            all >>= drop;
            if (rest > half || (rest == half && (all & 1))) all++;
            all <<= drop;
            lead = (int)(all >> 52);
            m = all & ((1ull << 52) - 1);
        }
        out[n++] = '0';
        out[n++] = upper ? 'X' : 'x';
        out[n++] = (char)('0' + lead);
        int nh = 13;
        if (prec < 0) while (nh && !(m >> (52 - nh * 4) & 15)) nh--;
        else nh = prec;
        if (nh || alt) out[n++] = '.';
        for (int i = 0; i < nh; i++) {
            int d = i < 13 ? (int)(m >> (48 - i * 4) & 15) : 0;
            out[n++] = (upper ? "0123456789ABCDEF" : "0123456789abcdef")[d];
        }
        out[n++] = upper ? 'P' : 'p';
        out[n++] = e < 0 ? '-' : '+';
        if (e < 0) e = -e;
        char t[8];
        int nt = 0;
        do { t[nt++] = (char)('0' + e % 10); e /= 10; } while (e);
        while (nt) out[n++] = t[--nt];
        out[n] = 0;
        return n;
    }

    int npoint, nd = exact_digits(bits, digits, &npoint);
    if (prec < 0) prec = 6;
    /* The position of the first digit that is not zero, as a power of ten. */
    int first = 0;
    while (first < nd && digits[first] == '0') first++;
    int x = first < nd ? npoint - 1 - first : 0;

    int use_e = conv == 'e', strip = 0;
    if (conv == 'g') {
        /* As e with prec - 1 digits after the first, or as f, depending on
         * the exponent the number has once it is rounded to prec digits. */
        if (prec == 0) prec = 1;
        static char probe_store[MAXDIGITS + 16];
        char *probe = probe_store + 1;
        memcpy(probe, digits, (size_t)nd);
        int xr = x + (first < nd ? round_digits(probe + first, nd - first, prec) : 0);
        use_e = xr < -4 || xr >= prec;
        prec = use_e ? prec - 1 : prec - 1 - xr;
        strip = !alt;
    }

    if (use_e) {
        if (first == nd) first = 0;             /* zero: its digits are zeros wherever one looks */
        char *d = digits + first;
        int have = nd - first;
        if (have < 1) { d = digits; have = 1; }
        if (round_digits(d, have, prec + 1)) { d--; x++; have++; }
        out[n++] = d[0];
        int np = prec;
        if (strip) {
            while (np > 0 && (np >= have || d[np] == '0')) np--;
        }
        if (np > 0 || (alt && !strip) || (alt && conv == 'g')) out[n++] = '.';
        for (int i = 1; i <= np; i++) out[n++] = i < have ? d[i] : '0';
        out[n++] = upper ? 'E' : 'e';
        out[n++] = x < 0 ? '-' : '+';
        int ax = x < 0 ? -x : x;
        if (ax >= 100) out[n++] = (char)('0' + ax / 100);
        out[n++] = (char)('0' + ax / 10 % 10);
        out[n++] = (char)('0' + ax % 10);
    } else {
        char *d = digits;
        if (round_digits(d, nd, npoint + prec)) { d--; npoint++; nd++; }
        for (int i = 0; i < npoint; i++) out[n++] = d[i];
        int np = prec;
        if (strip) {
            while (np > 0 && (npoint + np > nd || d[npoint + np - 1] == '0')) np--;
        }
        if (np > 0 || alt) out[n++] = '.';
        for (int i = 0; i < np; i++) out[n++] = npoint + i < nd ? d[npoint + i] : '0';
    }
    out[n] = 0;
    return n;
}
