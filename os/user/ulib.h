/* ulib.h - the small library user programs are linked with (ulib.c). */
#ifndef ULIB_H
#define ULIB_H
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include "syscall.h"
#include "fs.h"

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
int  lseek(int fd, int offset, int whence);
int  fstat(int fd, struct stat *st);
int  stat(const char *path, struct stat *st);
int  mkdir(const char *path);
int  unlink(const char *path);
int  link(const char *old, const char *new);
int  chdir(const char *path);
int  setpgid(int pid, int pgid);
int  killpg(int pgid, int sig);
int  consctl(int op, int arg);
void *fbmap(void);          /* the video device at FB_UVA, or (void *)-1 */
int  gpu(const void *list, unsigned nwords);    /* the GPU draws a command list: pixels written, or -1 */
int  npu(const struct npu_cmd *cmds, unsigned n);   /* the neural engine carries out n commands: n, or -1 */
int  sigign(unsigned mask);
int  procinfo(int slot, struct procinfo *pi);
int  cpu(int op, int a, void *b);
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
