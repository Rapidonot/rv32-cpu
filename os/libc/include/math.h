/* math.h - what os/libc/math.c has so far. The first group is exact or
 * correctly rounded and works on the bits of the double (the core has no
 * floating-point unit); the second is approximate, each to the bound
 * stated in math.c. */
#ifndef _MATH_H
#define _MATH_H
#define HUGE_VAL (__builtin_huge_val())
#define INFINITY (__builtin_inff())
#define NAN      (__builtin_nanf(""))
#define isnan(x) __builtin_isnan(x)
#define isinf(x) __builtin_isinf(x)
#define isfinite(x) __builtin_isfinite(x)
double fabs(double x);
double floor(double x);
double ceil(double x);
double trunc(double x);
double modf(double x, double *whole);
double frexp(double x, int *exp);
double ldexp(double x, int n);
double fmod(double x, double y);
double sqrt(double x);

double exp(double x);
double log(double x);
double log2(double x);
double log10(double x);
double pow(double x, double y);
double sin(double x);
double cos(double x);
double tan(double x);
double atan(double x);
double atan2(double y, double x);
double asin(double x);
double acos(double x);
#endif
