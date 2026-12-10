/* float.c's other half, always gcc's (scripts/cc_test.py). */
typedef __builtin_va_list va_list;
#define va_start(ap, last) __builtin_va_start(ap, last)
#define va_arg(ap, t) __builtin_va_arg(ap, t)
#define va_end(ap) __builtin_va_end(ap)

double g_poly(float a, double b, int c, double d, float e, double f, double g, int h) {
    return a * b + c - d / e + f * g - h;
}

double g_call_poly(double (*f)(float, double, int, double, float, double, double, int)) {
    return f(1.5f, -2.25, 3, 1e10, 0.125f, 3.0, -7.5, 9);
}

/* fmt: d a double, i an int */
double g_vsum(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    double s = 0;
    for (; *fmt; fmt++) s = s * 1.5 + (*fmt == 'd' ? va_arg(ap, double) : va_arg(ap, int));
    va_end(ap);
    return s;
}

double g_call_v(double (*f)(const char *, ...)) {
    return f("ididd", 1, 2.5, 3, -4.75, 1e-3) + f("dddddd", 1.0, 2.0, 3.0, 4.0, 5.0, 6.5);
}

float g_half(float x) { return x / 2; }
