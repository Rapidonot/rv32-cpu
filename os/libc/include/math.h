/* math.h - what os/libc/math.c has so far: the functions whose results are
 * exact or correctly rounded and need no approximation. The core has no
 * floating-point unit; these work on the bits of the double. */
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
#endif
