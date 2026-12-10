/* float and double (soft-float, through libgcc, as gcc does on rv32 ilp32):
 * arithmetic and comparison over edge values (zeros, NaN, infinities,
 * subnormals, the largest and smallest), every conversion, literals of
 * every form, constants folded at compile time, ++ and compound
 * assignment, and arguments and results each way between rcc's code and
 * gcc's (tests/cc/helpers/float.c). Results are printed as their bits. */
#include "cctest.h"

typedef __builtin_va_list va_list;
#define va_start(ap, last) __builtin_va_start(ap, last)
#define va_arg(ap, t) __builtin_va_arg(ap, t)
#define va_end(ap)

double g_poly(float a, double b, int c, double d, float e, double f, double g, int h);
double g_call_poly(double (*f)(float, double, int, double, float, double, double, int));
double g_vsum(const char *fmt, ...);
double g_call_v(double (*f)(const char *, ...));
float g_half(float x);

static double dv[] = {0.0, -0.0, 1.0, -1.0, 0.1, 3.5, -2.25, 1e10, 1e308, -1e308, 4.9e-324, 2.2250738585072014e-308,
                      __builtin_huge_val(), -__builtin_huge_val(), __builtin_nan(""), 9007199254740993.0, 0x1.8p1,
                      .5, 1e-3, 2147483647.0, 3e9, 2147483648.5, 4294967296.0, -9.2e18, 123456789.125};
#define NV (int)(sizeof dv / sizeof dv[0])

static double folded[] = {1.0 / 3, 2.5 * 4, (double)7 / 2, -0.0, 1e300 * 10, (float)0.1, 3 - 0.5};
static float ffold = 1.1f + 2.2f;
static double dfold = (1.1f + 2.2f) * 1.0;    /* the float sum is rounded first */
static int ifold = (int)3.99 + (int)-2.5;
static unsigned ufold = (unsigned)4e9;
static long long llfold = (long long)-1e15;

static unsigned hlo = 2166136261u, hhi = 5381;
static void mixu(unsigned v) { hlo = (hlo ^ v) * 16777619u; hhi = hhi * 33 + hlo; }
static void mixd(double d) {
    unsigned w[2];
    memcpy(w, &d, 8);
    mixu(w[0]);
    mixu(w[1]);
}
static void mixf(float f) {
    unsigned w;
    memcpy(&w, &f, 4);
    mixu(w);
}

static double r_poly(float a, double b, int c, double d, float e, double f, double g, int h) {
    return a * b + c - d / e + f * g - h;
}

static double r_vsum(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    double s = 0;
    for (; *fmt; fmt++) s = s * 1.5 + (*fmt == 'd' ? va_arg(ap, double) : va_arg(ap, int));
    va_end(ap);
    return s;
}

static void showd(const char *what, double d) {
    unsigned w[2];
    memcpy(w, &d, 8);
    printf("%s %x %x\n", what, w[1], w[0]);
}

int main(void) {
    for (int i = 0; i < NV; i++) {
        for (int j = 0; j < NV; j++) {
            double a = dv[i], b = dv[j];
            float fa = (float)a, fb = (float)b;
            mixd(a + b); mixd(a - b); mixd(a * b); mixd(a / b);
            mixf(fa + fb); mixf(fa - fb); mixf(fa * fb); mixf(fa / fb);
            mixu(a < b); mixu(a <= b); mixu(a > b); mixu(a >= b); mixu(a == b); mixu(a != b);
            mixu(fa < fb); mixu(fa == fb); mixu(fa != fb); mixu(fa >= fb);
            mixd(fa + b); mixf(fa * 2); mixd(a * 2); mixu(a && b); mixu(a || fb); mixu(!a);
        }
        double a = dv[i];
        mixd(-a); mixf(-(float)a); mixu(a ? 1 : 2);
        if (a == a && a < 2e9 && a > -2e9) { mixu((int)a); mixu((short)a); mixu((signed char)a); }
        if (a == a && a >= 0 && a < 4e9) { mixu((unsigned)a); mixu((unsigned char)a); }
        if (a == a && a < 9e18 && a > -9e18) { long long l = (long long)a; mixu((unsigned)l); mixu((unsigned)(l >> 32)); }
        mixu((_Bool)a); mixu((_Bool)(float)a);
        printf("%d: %x %x\n", i, hlo, hhi);
    }
    int ints[] = {0, 1, -1, 7, 0x7fffffff, (int)0x80000000, 16777217, -123456};
    for (int i = 0; i < 8; i++) {
        mixd(ints[i]); mixf(ints[i]); mixd((unsigned)ints[i]); mixf((unsigned)ints[i]);
        mixd((long long)ints[i] * 0x100000001LL); mixf((unsigned long long)ints[i] << 33);
        mixd((char)ints[i]); mixf((unsigned short)ints[i]);
    }
    printf("conv %x %x\n", hlo, hhi);
    for (int i = 0; i < 7; i++) showd("folded", folded[i]);
    printf("ffold %d ifold %d ufold %u llfold %x\n", (int)(ffold * 1000), ifold, ufold, (unsigned)(llfold >> 32));
    double x = 1.5;
    x += 2; x -= 0.25; x *= 3; x /= 7;
    float y = 2.5f;
    y += 1; y *= x; y -= 0.5; y /= 3;
    int n = 10;
    n += 2.7; n *= 1.5;
    double z = 0.5;
    double z1 = z++, z2 = ++z, z3 = z--;
    float w = -1.5f;
    w++; --w;
    showd("x", x); showd("y", y); showd("z", z); showd("z123", z1 + 10 * z2 + 100 * z3); showd("w", w);
    printf("n %d\n", n);
    double nan = __builtin_nan(""), inf = __builtin_huge_val();
    printf("builtins %d %d %d %d %d %d\n", __builtin_isnan(nan), __builtin_isnan(inf), __builtin_isinf(-inf),
           __builtin_isinf(nan), __builtin_isfinite(1.5), __builtin_isfinite(inf));
    int t = 0;
    if (nan) t |= 1;
    if (0.0) t |= 2;
    if (-0.0) t |= 4;
    while (x > 1) { x /= 2; t += 8; }
    printf("conds %d\n", t);
    showd("g_poly", g_poly(1.5f, -2.25, 3, 1e10, 0.125f, 3.0, -7.5, 9));
    showd("r_poly", r_poly(1.5f, -2.25, 3, 1e10, 0.125f, 3.0, -7.5, 9));
    showd("g_call_poly(r)", g_call_poly(r_poly));
    showd("g_vsum", g_vsum("ididd", 1, 2.5, 3, -4.75, 1e-3));
    showd("r_vsum", r_vsum("ididd", 1, 2.5, 3, -4.75, 1e-3));
    showd("g_call_v(r)", g_call_v(r_vsum));
    showd("g_half", g_half(3.0f));
    float w2 = 0.25f;
    w2++;
    showd("w2", w2);
    showd("dfold", dfold);
    showd("flit", 0.1f);
    showd("va_float", r_vsum("dd", 0.1f, 2.7f) + g_vsum("did", 0.3f, 2, 1.1f));
    double big = 1e19, mid = 3.5e9;
    unsigned long long ub = (unsigned long long)big;
    printf("unsigned %u %u %u\n", (unsigned)mid, (unsigned)(ub >> 32), (unsigned)ub);
    showd("lits", 1.5e-3 + 3.f + 0x1p-2 + 1E2 + 6.02e+23);
    return 0;
}
