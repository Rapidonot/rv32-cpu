/* ulib.h - the small library user programs are linked with (ulib.c). */
#ifndef ULIB_H
#define ULIB_H
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include "syscall.h"

/* System calls: -1 for failure, see docs/OS.md. */
void exit(int status) __attribute__((noreturn));
int  fork(void);
int  wait(int pid, int *status, int options);
int  exec(const char *path, char *const argv[]);
int  getpid(void);
int  getppid(void);
int  read(int fd, void *buf, int n);
int  write(int fd, const void *buf, int n);
int  close(int fd);
int  pipe(int fds[2]);
int  dup(int fd);
int  kill(int pid, int sig);
void *sbrk(int incr);
int  sleep(int ticks);
int  yield(void);
int  uptime(void);
int  open(const char *path, int flags);
int  freemem(void);
long syscall(long n, long a0, long a1, long a2);

/* One write() per call, so that lines from different processes do not mix. */
int   printf(const char *fmt, ...);
int   fprintf(int fd, const char *fmt, ...);
void *memset(void *dst, int c, size_t n);
void *memcpy(void *dst, const void *src, size_t n);
size_t strlen(const char *s);
int   strcmp(const char *a, const char *b);
int   atoi(const char *s);

#endif
