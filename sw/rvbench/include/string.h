/* string.h for the vendored benchmarks: the functions are in sw/common/libc.c.
 * (sw/common/soc.h is not included here: its CSR macros have the same names
 * as those in the suite's encoding.h, which the benchmarks' util.h uses.) */
#ifndef RVBENCH_STRING_H
#define RVBENCH_STRING_H
#include <stddef.h>
void  *memcpy(void *dst, const void *src, size_t n);
void  *memset(void *dst, int c, size_t n);
size_t strlen(const char *s);
int    strcmp(const char *a, const char *b);
char  *strcpy(char *dst, const char *src);
#endif
