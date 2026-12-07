#ifndef _STDLIB_H
#define _STDLIB_H
#include <stddef.h>
#define EXIT_SUCCESS 0
#define EXIT_FAILURE 1
#define RAND_MAX 0x7fffffff
void *malloc(size_t n);
void *calloc(size_t n, size_t size);
void *realloc(void *p, size_t n);
void  free(void *p);
void  exit(int status) __attribute__((noreturn));
void  abort(void) __attribute__((noreturn));
int   atexit(void (*fn)(void));
int   atoi(const char *s);
long  atol(const char *s);
long  strtol(const char *s, char **end, int base);
unsigned long strtoul(const char *s, char **end, int base);
double strtod(const char *s, char **end);       /* correctly rounded, decimal and hexadecimal (float.c) */
double atof(const char *s);
int   abs(int v);
long  labs(long v);
void  qsort(void *base, size_t n, size_t size, int (*cmp)(const void *, const void *));
int   rand(void);
void  srand(unsigned seed);
int   system(const char *command);      /* through /bin/sh -c */
char *getenv(const char *name);
int   setenv(const char *name, const char *value, int overwrite);
int   unsetenv(const char *name);
#endif
