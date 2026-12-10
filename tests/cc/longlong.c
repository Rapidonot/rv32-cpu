/* long long and unsigned long long: every operator over edge values,
 * conversions to and from the narrower types, constants of every form,
 * ++ and --, compound assignment, arguments and results (mixed with ints
 * so that pairs start in odd registers), arrays, struct members (8-byte
 * alignment), global initializers and switch. */
#include "cctest.h"

static long long vals[] = {0, 1, -1, 2, -2, 7, -7, 0x7fffffff, 0x80000000LL, 0xffffffffLL, 0x100000000LL,
                           -0x100000000LL, 0x7fffffffffffffffLL, (long long)0x8000000000000000ULL,
                           123456789012345LL, -98765432109876LL, 1000000007, 65536};
#define NV (int)(sizeof vals / sizeof vals[0])

static unsigned hlo = 2166136261u, hhi = 5381;
static void mix(unsigned long long v) {
    hlo = (hlo ^ (unsigned)v) * 16777619u;
    hhi = (hhi ^ (unsigned)(v >> 32)) * 33u + hlo;
}
static void mixi(int v) { mix((unsigned)v); }

struct rec { char c; long long big; int i; unsigned long long ub; };
static struct rec grec = {'r', -5, 7, 0xfedcba9876543210ULL};
static unsigned long long gbig = 18446744073709551615ULL;
static long long gneg = -1234567890123LL;

static long long add3(int a, long long b, int c) { return a + b + c; }
static unsigned long long mixed(int a, long long b, long long c, int d, long long e) {
    return (unsigned long long)(a * b) ^ (c - d) ^ (e << 3);
}
static long long sum(const long long *p, int n) {
    long long s = 0;
    for (int i = 0; i < n; i++) s += p[i];
    return s;
}
static int classify(long long v) {
    switch (v) {
    case 0: return 0;
    case 0x100000000LL: return 1;
    case -1: return 2;
    case 0x7fffffffffffffffLL: return 3;
    default: return 4;
    }
}

int main(void) {
    for (int i = 0; i < NV; i++) {
        for (int j = 0; j < NV; j++) {
            long long a = vals[i], b = vals[j];
            unsigned long long ua = a, ub = b;
            mix(a + b); mix(a - b); mix(a * b); mix(ua * ub);
            if (b != 0 && !(a == (long long)0x8000000000000000ULL && b == -1)) { mix(a / b); mix(a % b); }
            if (ub != 0) { mix(ua / ub); mix(ua % ub); }
            mix(a & b); mix(a | b); mix(a ^ b);
            int sh = (int)(b & 63);
            mix(a << sh); mix(a >> sh); mix(ua >> sh);
            mixi(a < b); mixi(a <= b); mixi(a > b); mixi(a >= b); mixi(a == b); mixi(a != b);
            mixi(ua < ub); mixi(ua <= ub); mixi(ua > ub); mixi(ua >= ub);
            mixi(a && b); mixi(a || b); mixi(!a); mix(~a); mix(-a);
            mixi((int)a); mixi((unsigned)a); mixi((char)a); mixi((short)a); mixi((_Bool)a);
            mix((long long)(int)a); mix((long long)(unsigned)a); mix((unsigned long long)(signed char)a);
            mixi(a < (int)b); mixi(ua < (unsigned)b); mixi((int)a < ub);
            /* long long with unsigned int: done in (signed) long long */
            mixi(a < (unsigned)b); mix(a / ((unsigned)b | 1)); mix(a % ((unsigned)b | 1));
            mixi(a ? 1 : 2);
        }
        printf("%d: %x %x\n", i, hlo, hhi);
    }
    long long x = 10;
    x += 0x100000000LL; x -= 3; x *= 7; x /= 4; x %= 1000000007; x <<= 9; x >>= 2; x &= 0xffffffff0LL;
    x |= 0x101; x ^= 0x55;
    printf("x %x %x\n", (unsigned)(x >> 32), (unsigned)x);
    unsigned long long c = 0xffffffffULL;
    c++;
    long long d = 0;
    d--;
    long long e = 0x100000000LL;
    long long f = e--;
    printf("inc %x %x %x %x %x %x\n", (unsigned)(c >> 32), (unsigned)c, (unsigned)(d >> 32), (unsigned)d,
           (unsigned)(e >> 32), (unsigned)(f >> 32));
    int n = 5;
    n += 0x100000001LL;
    unsigned u = 7;
    u *= 0x200000000LL + 3;
    printf("narrow %d %u\n", n, u);
    printf("args %x %x\n", (unsigned)add3(1, 0x100000000LL, 2), (unsigned)(add3(-5, 3, -1) >> 32));
    unsigned long long m = mixed(3, -0x123456789LL, 0x1000000000LL, 9, 0x31);
    printf("mixed %x %x\n", (unsigned)(m >> 32), (unsigned)m);
    long long arr[5] = {1, -2, 0x300000000LL, 4, -0x500000000LL};
    long long s = sum(arr, 5);
    printf("sum %x %x\n", (unsigned)(s >> 32), (unsigned)s);
    printf("rec %d %d %d %x %x %d\n", (int)sizeof(struct rec), grec.c, (int)grec.big, grec.i,
           (unsigned)(grec.ub >> 32), (int)((char *)&grec.ub - (char *)&grec));
    printf("globals %x %x %x\n", (unsigned)(gbig >> 32), (unsigned)gneg, (unsigned)(gneg >> 32));
    for (int i = 0; i < NV; i++) printf("%d", classify(vals[i]));
    printf("\n");
    printf("sizes %d %d\n", (int)sizeof(long long), (int)sizeof(4294967296));
    printf("decimal %d %d\n", 2147483648 > 0, -2147483648 < 0);
    return 0;
}
