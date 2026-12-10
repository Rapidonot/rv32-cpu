/* cctest.h - what the compiler's test programs use: the few functions of
 * sw/common/libc.c, declared here so that the programs need no system
 * header. Each program prints its results; scripts/cc_test.py compares
 * what it prints when compiled by rcc with what it prints when compiled
 * by gcc, both run on the reference model. */
int printf(const char *fmt, ...);
int putchar(int c);
int puts(const char *s);
void exit(int code);
unsigned strlen(const char *s);
int strcmp(const char *a, const char *b);
char *strcpy(char *d, const char *s);
void *memcpy(void *d, const void *s, unsigned n);
void *memset(void *d, int c, unsigned n);
