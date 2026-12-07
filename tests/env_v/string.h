/* For third_party/riscv-tests/env/v/vm.c, which includes <string.h>: the
 * bare-metal toolchain has no C library. The functions themselves are in
 * env/v/string.c. */
#ifndef ENV_V_STRING_H
#define ENV_V_STRING_H
#include <stddef.h>
void  *memcpy(void *dest, const void *src, size_t len);
void  *memset(void *dest, int byte, size_t len);
size_t strlen(const char *s);
int    strcmp(const char *s1, const char *s2);
int    memcmp(const void *s1, const void *s2, size_t n);
char  *strcpy(char *dest, const char *src);
long   atol(const char *str);
#endif
