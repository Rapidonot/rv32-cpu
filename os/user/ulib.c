/* ulib.c - system call stubs and a few library functions. */
#include "ulib.h"

long syscall(long n, long arg0, long arg1, long arg2) {
    register long a0 __asm__("a0") = arg0;
    register long a1 __asm__("a1") = arg1;
    register long a2 __asm__("a2") = arg2;
    register long a7 __asm__("a7") = n;
    __asm__ volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
    return a0;
}

void exit(int status) { syscall(SYS_exit, status, 0, 0); for (;;) { } }
int  fork(void) { return (int)syscall(SYS_fork, 0, 0, 0); }
int  wait(int pid, int *status, int options) { return (int)syscall(SYS_wait, pid, (long)status, options); }
int  exec(const char *path, char *const argv[]) { return (int)syscall(SYS_exec, (long)path, (long)argv, 0); }
int  getpid(void) { return (int)syscall(SYS_getpid, 0, 0, 0); }
int  getppid(void) { return (int)syscall(SYS_getppid, 0, 0, 0); }
int  read(int fd, void *buf, int n) { return (int)syscall(SYS_read, fd, (long)buf, n); }
int  write(int fd, const void *buf, int n) { return (int)syscall(SYS_write, fd, (long)buf, n); }
int  close(int fd) { return (int)syscall(SYS_close, fd, 0, 0); }
int  pipe(int fds[2]) { return (int)syscall(SYS_pipe, (long)fds, 0, 0); }
int  dup(int fd) { return (int)syscall(SYS_dup, fd, 0, 0); }
int  kill(int pid, int sig) { return (int)syscall(SYS_kill, pid, sig, 0); }
void *sbrk(int incr) { return (void *)syscall(SYS_sbrk, incr, 0, 0); }
int  sleep(int ticks) { return (int)syscall(SYS_sleep, ticks, 0, 0); }
int  yield(void) { return (int)syscall(SYS_yield, 0, 0, 0); }
int  uptime(void) { return (int)syscall(SYS_uptime, 0, 0, 0); }
int  open(const char *path, int flags) { return (int)syscall(SYS_open, (long)path, flags, 0); }
int  freemem(void) { return (int)syscall(SYS_freemem, 0, 0, 0); }
int  lseek(int fd, int offset, int whence) { return (int)syscall(SYS_lseek, fd, offset, whence); }
int  fstat(int fd, struct stat *st) { return (int)syscall(SYS_fstat, fd, (long)st, 0); }
int  stat(const char *path, struct stat *st) { return (int)syscall(SYS_stat, (long)path, (long)st, 0); }
int  mkdir(const char *path) { return (int)syscall(SYS_mkdir, (long)path, 0, 0); }
int  unlink(const char *path) { return (int)syscall(SYS_unlink, (long)path, 0, 0); }
int  link(const char *old, const char *new) { return (int)syscall(SYS_link, (long)old, (long)new, 0); }
int  chdir(const char *path) { return (int)syscall(SYS_chdir, (long)path, 0, 0); }
int  killpg(int pgid, int sig) { return (int)syscall(SYS_killpg, pgid, sig, 0); }
int  setpgid(int pid, int pgid) { return (int)syscall(SYS_setpgid, pid, pgid, 0); }
int  consctl(int op, int arg) { return (int)syscall(SYS_consctl, op, arg, 0); }
void *fbmap(void) { return (void *)syscall(SYS_fbmap, 0, 0, 0); }
int  gpu(const void *list, unsigned nwords) { return (int)syscall(SYS_gpu, (long)list, (long)nwords, 0); }
int  npu(const struct npu_cmd *cmds, unsigned n) { return (int)syscall(SYS_npu, (long)cmds, (long)n, 0); }
int  sigign(unsigned mask) { return (int)syscall(SYS_sigign, (long)mask, 0, 0); }
int  cpu(int op, int a, void *b) { return (int)syscall(SYS_cpu, op, a, (long)b); }
int  procinfo(int slot, struct procinfo *pi) { return (int)syscall(SYS_procinfo, slot, (long)pi, 0); }

void *memset(void *dst, int c, size_t n) {
    uint8_t *d = dst;
    while (n--) *d++ = (uint8_t)c;
    return dst;
}

void *memcpy(void *dst, const void *src, size_t n) {
    uint8_t *d = dst;
    const uint8_t *s = src;
    while (n--) *d++ = *s++;
    return dst;
}

size_t strlen(const char *s) {
    size_t n = 0;
    while (s[n]) n++;
    return n;
}

int strcmp(const char *a, const char *b) {
    while (*a && *a == *b) a++, b++;
    return (uint8_t)*a - (uint8_t)*b;
}

int atoi(const char *s) {
    int v = 0, neg = *s == '-';
    if (neg) s++;
    while (*s >= '0' && *s <= '9') v = v * 10 + (*s++ - '0');
    return neg ? -v : v;
}

/* %d %u %x %s %c %%; output longer than the buffer is cut. */
static int format(char *buf, int size, const char *fmt, va_list ap) {
    int n = 0;
#define PUT(c) do { if (n < size) buf[n++] = (char)(c); } while (0)
    for (; *fmt; fmt++) {
        if (*fmt != '%') { PUT(*fmt); continue; }
        fmt++;
        if (*fmt == 'd' || *fmt == 'u' || *fmt == 'x') {
            uint32_t v = va_arg(ap, uint32_t), base = *fmt == 'x' ? 16 : 10;
            char tmp[12];
            int k = 0;
            if (*fmt == 'd' && (int32_t)v < 0) { PUT('-'); v = -v; }
            do { tmp[k++] = "0123456789abcdef"[v % base]; v /= base; } while (v);
            while (k) PUT(tmp[--k]);
        } else if (*fmt == 's') {
            for (const char *s = va_arg(ap, const char *); *s; s++) PUT(*s);
        } else if (*fmt == 'c') {
            PUT(va_arg(ap, int));
        } else if (*fmt == 0) {
            break;
        } else {
            PUT(*fmt);
        }
    }
#undef PUT
    return n;
}

int fprintf(int fd, const char *fmt, ...) {
    char buf[256];
    va_list ap;
    va_start(ap, fmt);
    int n = format(buf, sizeof buf, fmt, ap);
    va_end(ap);
    return write(fd, buf, n);
}

int printf(const char *fmt, ...) {
    char buf[256];
    va_list ap;
    va_start(ap, fmt);
    int n = format(buf, sizeof buf, fmt, ap);
    va_end(ap);
    return write(1, buf, n);
}
