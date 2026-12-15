/* unistd.h - the system calls (docs/OS.md) and what goes with them. */
#ifndef _UNISTD_H
#define _UNISTD_H
#include <stddef.h>
#include <stdint.h>
#include "syscall.h"
#include "fs.h"

typedef int pid_t;
typedef int ssize_t;
typedef int off_t;

#define STDIN_FILENO  0
#define STDOUT_FILENO 1
#define STDERR_FILENO 2

void _exit(int status) __attribute__((noreturn));
int  fork(void);
int  wait(int pid, int *status, int options);       /* this system's own: pid -1 is any child */
int  waitpid(int pid, int *status, int options);
extern char **environ;
int  exec(const char *path, char *const argv[]);      /* with this process's environment */
int  execve(const char *path, char *const argv[], char *const envp[]);
int  execv(const char *path, char *const argv[]);
int  execvp(const char *file, char *const argv[]);  /* looks in /bin if file has no '/' */
int  getpid(void);
int  getppid(void);
int  read(int fd, void *buf, size_t n);
int  write(int fd, const void *buf, size_t n);
int  close(int fd);
int  pipe(int fds[2]);
int  dup(int fd);
int  dup2(int from, int to);                        /* by closing and dup, there is no call for it */
int  kill(int pid, int sig);
int  killpg(int pgid, int sig);
int  setpgid(int pid, int pgid);
void *sbrk(int incr);
int  sleep(int ticks);                              /* ticks of 100,000 clock cycles, not seconds */
int  yield(void);
int  uptime(void);
int  open(const char *path, int flags, ...);
int  freemem(void);
int  lseek(int fd, int offset, int whence);
int  fstat(int fd, struct stat *st);
int  stat(const char *path, struct stat *st);
int  mkdir(const char *path, ...);
int  rmdir(const char *path);
int  unlink(const char *path);
int  link(const char *old, const char *new_);
int  rename(const char *old, const char *new_);     /* link, then unlink: files only */
int  chdir(const char *path);
char *getcwd(char *buf, size_t size);
int  consctl(int op, int arg);
void *fbmap(void);          /* the video device at FB_UVA, or (void *)-1 */
int  gpu(const void *list, unsigned nwords);    /* the GPU draws a command list: pixels written, or -1 */
int  npu(const struct npu_cmd *cmds, unsigned n);   /* the neural engine carries out n commands: n, or -1 */
int  sigign(unsigned mask);
int  procinfo(int slot, struct procinfo *pi);
int  cpu(int op, int a, void *b);               /* the processors: CPU_INFO, CPU_KINDS (syscall.h) */
int  isatty(int fd);
long syscall(long n, long a0, long a1, long a2);

#endif
