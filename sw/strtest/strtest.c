/* strtest.c - the library's string and memory functions against plain byte
 * loops, for every alignment of source and destination and every length
 * from 0 to 24: results, return values, and that nothing outside the
 * destination is written. sw/common/libc.c works a word at a time; this is
 * the test that a mistake there (an off-by-one at a word boundary, a
 * terminator missed in the middle of a word) cannot get past. */
#include "soc.h"

#define MAXLEN 24
#define GUARD  8

static unsigned char src_buf[MAXLEN + 2 * GUARD + 8], dst_buf[MAXLEN + 2 * GUARD + 8];
static unsigned char ref_buf[MAXLEN + 2 * GUARD + 8], other[MAXLEN + 2 * GUARD + 8];
static unsigned failures, cases;

/* A cheap pseudo-random byte that is never zero (xorshift: no multiply or
 * divide, which take 34 cycles each on the small core). */
static uint32_t seed = 12345;
static unsigned char rnd(void) {
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return (unsigned char)(seed | 1);
}

static void fill(volatile unsigned char *p, unsigned n) {
    for (unsigned i = 0; i < n; i++) p[i] = rnd();
}

static int same(const volatile unsigned char *a, const volatile unsigned char *b, unsigned n) {
    for (unsigned i = 0; i < n; i++)
        if (a[i] != b[i]) return 0;
    return 1;
}

static void check(int ok, const char *what, unsigned sa, unsigned da, unsigned len) {
    cases++;
    if (!ok && failures++ < 10)
        printf("FAILED %s: source offset %u, destination offset %u, length %u\n", what, sa, da, len);
}

int main(void) {
    unsigned total = sizeof dst_buf;
    /* ref_buf is kept equal to what dst_buf must contain: every operation
     * is done to it with a byte loop. */
    fill(dst_buf, total);
    for (unsigned i = 0; i < total; i++) ref_buf[i] = dst_buf[i];
    for (unsigned sa = 0; sa < 4; sa++) {
        for (unsigned da = 0; da < 4; da++) {
            for (unsigned len = 0; len <= MAXLEN; len++) {
                volatile unsigned char *s = src_buf + GUARD + sa, *d = dst_buf + GUARD + da;
                volatile unsigned char *r = ref_buf + GUARD + da;

                /* memcpy */
                fill(s, MAXLEN + 1);
                for (unsigned i = 0; i < len; i++) r[i] = s[i];
                void *ret = memcpy((void *)d, (const void *)s, len);
                check(ret == (void *)d && same(dst_buf, ref_buf, total), "memcpy", sa, da, len);

                /* memset */
                unsigned char c = rnd();
                for (unsigned i = 0; i < len; i++) r[i] = c;
                ret = memset((void *)d, c, len);
                check(ret == (void *)d && same(dst_buf, ref_buf, total), "memset", sa, da, len);

                /* strlen, strcpy: a string of exactly len characters */
                s[len] = 0;
                check(strlen((const char *)s) == len, "strlen", sa, da, len);
                for (unsigned i = 0; i <= len; i++) r[i] = s[i];
                char *cret = strcpy((char *)d, (const char *)s);
                check(cret == (char *)d && same(dst_buf, ref_buf, total), "strcpy", sa, da, len);

                /* strcmp: equal, then different at each position in turn,
                 * then one string shorter than the other */
                check(strcmp((const char *)s, (const char *)d) == 0, "strcmp equal", sa, da, len);
                for (unsigned i = 0; i < len; i++) {
                    unsigned char keep = d[i];
                    d[i] = (unsigned char)(keep == 255 ? 1 : keep + 1);    /* differs, still not zero */
                    int want = (int)s[i] - (int)d[i];
                    int got = strcmp((const char *)s, (const char *)d);
                    check((want < 0) == (got < 0) && got != 0, "strcmp different", sa, da, i);
                    d[i] = 0;                                               /* d is a prefix of s */
                    check(strcmp((const char *)s, (const char *)d) > 0 &&
                          strcmp((const char *)d, (const char *)s) < 0, "strcmp prefix", sa, da, i);
                    d[i] = keep;
                }
                /* bytes above 127 compare as unsigned */
                if (len > 0) {
                    for (unsigned i = 0; i <= len; i++) other[GUARD + i] = s[i];
                    s[len - 1] = 0x80;
                    other[GUARD + len - 1] = 0x7f;
                    check(strcmp((const char *)s, (const char *)other + GUARD) > 0, "strcmp unsigned", sa, da, len);
                }
            }
        }
    }
    printf("%u cases, %u failed\n", cases, failures);
    return failures != 0;
}
