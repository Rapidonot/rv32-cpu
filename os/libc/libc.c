/* libc.c - the C library for programs of this system (os/libc/include).
 *
 * One file, compiled with a section per function so that a program carries
 * only what it uses. What is here: the system calls, strings, ctype,
 * malloc, stdio with buffers, printf without floating point, qsort,
 * strtol, directories, getcwd. What is not is listed in docs/OS.md.
 */
#include <assert.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <setjmp.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int errno;

/* ---- system calls --------------------------------------------------------- */
long syscall(long n, long arg0, long arg1, long arg2) {
    register long a0 __asm__("a0") = arg0;
    register long a1 __asm__("a1") = arg1;
    register long a2 __asm__("a2") = arg2;
    register long a7 __asm__("a7") = n;
    __asm__ volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
    return a0;
}

void _exit(int status) { syscall(SYS_exit, status, 0, 0); for (;;) { } }
int  fork(void) { return (int)syscall(SYS_fork, 0, 0, 0); }
int  wait(int pid, int *status, int options) { return (int)syscall(SYS_wait, pid, (long)status, options); }
int  waitpid(int pid, int *status, int options) { return wait(pid, status, options); }
char **environ;                 /* set by crt0.S from what exec passed */
int  execve(const char *path, char *const argv[], char *const envp[]) {
    return (int)syscall(SYS_exec, (long)path, (long)argv, (long)envp);
}
int  exec(const char *path, char *const argv[]) { return execve(path, argv, environ); }
int  execv(const char *path, char *const argv[]) { return exec(path, argv); }
int  getpid(void) { return (int)syscall(SYS_getpid, 0, 0, 0); }
int  getppid(void) { return (int)syscall(SYS_getppid, 0, 0, 0); }
int  read(int fd, void *buf, size_t n) { return (int)syscall(SYS_read, fd, (long)buf, (long)n); }
int  write(int fd, const void *buf, size_t n) { return (int)syscall(SYS_write, fd, (long)buf, (long)n); }
int  close(int fd) { return (int)syscall(SYS_close, fd, 0, 0); }
int  pipe(int fds[2]) { return (int)syscall(SYS_pipe, (long)fds, 0, 0); }
int  dup(int fd) { return (int)syscall(SYS_dup, fd, 0, 0); }
int  kill(int pid, int sig) { return (int)syscall(SYS_kill, pid, sig, 0); }
int  killpg(int pgid, int sig) { return (int)syscall(SYS_killpg, pgid, sig, 0); }
int  setpgid(int pid, int pgid) { return (int)syscall(SYS_setpgid, pid, pgid, 0); }
void *sbrk(int incr) { return (void *)syscall(SYS_sbrk, incr, 0, 0); }
int  sleep(int ticks) { return (int)syscall(SYS_sleep, ticks, 0, 0); }
int  yield(void) { return (int)syscall(SYS_yield, 0, 0, 0); }
int  uptime(void) { return (int)syscall(SYS_uptime, 0, 0, 0); }
int  open(const char *path, int flags, ...) { return (int)syscall(SYS_open, (long)path, flags, 0); }
int  freemem(void) { return (int)syscall(SYS_freemem, 0, 0, 0); }
int  lseek(int fd, int offset, int whence) { return (int)syscall(SYS_lseek, fd, offset, whence); }
int  fstat(int fd, struct stat *st) { return (int)syscall(SYS_fstat, fd, (long)st, 0); }
int  stat(const char *path, struct stat *st) { return (int)syscall(SYS_stat, (long)path, (long)st, 0); }
int  mkdir(const char *path, ...) { return (int)syscall(SYS_mkdir, (long)path, 0, 0); }
int  unlink(const char *path) { return (int)syscall(SYS_unlink, (long)path, 0, 0); }
int  rmdir(const char *path) { return unlink(path); }
int  link(const char *old, const char *new_) { return (int)syscall(SYS_link, (long)old, (long)new_, 0); }
int  chdir(const char *path) { return (int)syscall(SYS_chdir, (long)path, 0, 0); }
int  consctl(int op, int arg) { return (int)syscall(SYS_consctl, op, arg, 0); }
int  sigign(unsigned mask) { return (int)syscall(SYS_sigign, (long)mask, 0, 0); }
int  procinfo(int slot, struct procinfo *pi) { return (int)syscall(SYS_procinfo, slot, (long)pi, 0); }

/* The kernel can only put a descriptor in the lowest free slot. */
int dup2(int from, int to) {
    int held[32], n = 0, fd;                    /* 32: the kernel's NOFILE */
    /* Is from open at all? If not, to must stay as it is. */
    if (to < 0 || to >= 32 || (fd = dup(from)) < 0) return -1;
    close(fd);
    if (from == to) return to;
    close(to);
    while ((fd = dup(from)) >= 0 && fd != to) held[n++] = fd;
    while (n) close(held[--n]);
    return fd;
}

int rename(const char *old, const char *new_) {
    struct stat a, b;
    if (stat(old, &a) < 0 || a.type != T_FILE) return -1;
    if (stat(new_, &b) == 0) {
        if (b.inum == a.inum) return 0;
        if (b.type != T_FILE || unlink(new_) < 0) return -1;
    }
    if (link(old, new_) < 0) return -1;
    return unlink(old);
}

int remove(const char *path) { return unlink(path); }

int execvp(const char *file, char *const argv[]) {
    char path[128];
    if (strchr(file, '/')) return exec(file, argv);
    snprintf(path, sizeof path, "/bin/%s", file);
    return exec(path, argv);
}

int isatty(int fd) { return consctl(CONS_ISATTY, fd) == 1; }

/* The path of the current directory, found the old way: the name by which
 * each directory is known to its parent, up to the root. */
char *getcwd(char *buf, size_t size) {
    char dots[128] = ".", tmp[128];
    size_t pos = sizeof tmp - 1;
    tmp[pos] = 0;
    for (;;) {
        struct stat here, up;
        struct dirent de;
        size_t n = strlen(dots);
        if (stat(dots, &here) < 0 || n + 4 > sizeof dots) return 0;
        strcpy(dots + n, "/..");
        if (stat(dots, &up) < 0) return 0;
        if (up.inum == here.inum) break;                /* the root is its own parent */
        int fd = open(dots, O_RDONLY), found = 0;
        if (fd < 0) return 0;
        while (read(fd, &de, sizeof de) == (int)sizeof de) {
            if (de.inum != here.inum || (de.name[0] == '.' && (!de.name[1] || de.name[1] == '.'))) continue;
            size_t len = strnlen_(de.name);
            if (pos < len + 1) { close(fd); return 0; }
            pos -= len;
            memcpy(tmp + pos, de.name, len);
            tmp[--pos] = '/';
            found = 1;
            break;
        }
        close(fd);
        if (!found) return 0;
    }
    if (!tmp[pos]) tmp[--pos] = '/';
    if (strlen(tmp + pos) + 1 > size) return 0;
    return strcpy(buf, tmp + pos);
}

/* ---- strings ---------------------------------------------------------------- */
void *memset(void *dst, int c, size_t n) {
    unsigned char *d = dst;
    while (n--) *d++ = (unsigned char)c;
    return dst;
}

void *memcpy(void *dst, const void *src, size_t n) {
    unsigned char *d = dst;
    const unsigned char *s = src;
    if ((((size_t)d | (size_t)s) & 3) == 0)
        for (; n >= 4; n -= 4, d += 4, s += 4) *(unsigned *)(void *)d = *(const unsigned *)(const void *)s;
    while (n--) *d++ = *s++;
    return dst;
}

void *memmove(void *dst, const void *src, size_t n) {
    unsigned char *d = dst;
    const unsigned char *s = src;
    if (d <= s || d >= s + n) return memcpy(dst, src, n);
    while (n--) d[n] = s[n];
    return dst;
}

int memcmp(const void *a, const void *b, size_t n) {
    const unsigned char *x = a, *y = b;
    for (; n--; x++, y++)
        if (*x != *y) return *x - *y;
    return 0;
}

void *memchr(const void *s, int c, size_t n) {
    for (const unsigned char *p = s; n--; p++)
        if (*p == (unsigned char)c) return (void *)p;
    return 0;
}

size_t strlen(const char *s) {
    size_t n = 0;
    while (s[n]) n++;
    return n;
}

/* The length of a name in a directory entry: at most DIRSIZ, maybe no zero. */
size_t strnlen_(const char *s) {
    size_t n = 0;
    while (n < DIRSIZ && s[n]) n++;
    return n;
}

int strcmp(const char *a, const char *b) {
    while (*a && *a == *b) a++, b++;
    return (unsigned char)*a - (unsigned char)*b;
}

int strcoll(const char *a, const char *b) { return strcmp(a, b); }

int strncmp(const char *a, const char *b, size_t n) {
    for (; n; n--, a++, b++) {
        if (*a != *b) return (unsigned char)*a - (unsigned char)*b;
        if (!*a) break;
    }
    return 0;
}

char *strcpy(char *dst, const char *src) {
    char *d = dst;
    while ((*d++ = *src++)) { }
    return dst;
}

char *strncpy(char *dst, const char *src, size_t n) {
    size_t i = 0;
    for (; i < n && src[i]; i++) dst[i] = src[i];
    for (; i < n; i++) dst[i] = 0;
    return dst;
}

char *strcat(char *dst, const char *src) {
    strcpy(dst + strlen(dst), src);
    return dst;
}

char *strncat(char *dst, const char *src, size_t n) {
    char *d = dst + strlen(dst);
    while (n-- && *src) *d++ = *src++;
    *d = 0;
    return dst;
}

char *strchr(const char *s, int c) {
    for (;; s++) {
        if (*s == (char)c) return (char *)s;
        if (!*s) return 0;
    }
}

char *strrchr(const char *s, int c) {
    const char *last = 0;
    for (;; s++) {
        if (*s == (char)c) last = s;
        if (!*s) return (char *)last;
    }
}

char *strstr(const char *s, const char *sub) {
    size_t n = strlen(sub);
    for (; ; s++) {
        if (strncmp(s, sub, n) == 0) return (char *)s;
        if (!*s) return 0;
    }
}

size_t strspn(const char *s, const char *set) {
    size_t n = 0;
    while (s[n] && strchr(set, s[n])) n++;
    return n;
}

size_t strcspn(const char *s, const char *set) {
    size_t n = 0;
    while (s[n] && !strchr(set, s[n])) n++;
    return n;
}

char *strpbrk(const char *s, const char *set) {
    s += strcspn(s, set);
    return *s ? (char *)s : 0;
}

char *strdup(const char *s) {
    char *p = malloc(strlen(s) + 1);
    return p ? strcpy(p, s) : 0;
}

char *strerror(int e) {
    switch (e) {
    case 0:      return "no error";
    case ENOENT: return "no such file or directory";
    case ENOMEM: return "out of memory";
    case EEXIST: return "file exists";
    case EINVAL: return "invalid argument";
    case ERANGE: return "result out of range";
    case EBADF:  return "file not open for that";
    case EIO:    return "input or output failed";
    default:     return "failed";
    }
}

int isdigit(int c) { return c >= '0' && c <= '9'; }
int isupper(int c) { return c >= 'A' && c <= 'Z'; }
int islower(int c) { return c >= 'a' && c <= 'z'; }
int isalpha(int c) { return isupper(c) || islower(c); }
int isalnum(int c) { return isalpha(c) || isdigit(c); }
int isspace(int c) { return c == ' ' || (c >= '\t' && c <= '\r'); }
int isprint(int c) { return c >= ' ' && c < 0x7f; }
int isgraph(int c) { return c > ' ' && c < 0x7f; }
int iscntrl(int c) { return (c >= 0 && c < ' ') || c == 0x7f; }
int ispunct(int c) { return isgraph(c) && !isalnum(c); }
int isxdigit(int c) { return isdigit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'); }
int toupper(int c) { return islower(c) ? c - 32 : c; }
int tolower(int c) { return isupper(c) ? c + 32 : c; }

/* ---- numbers ---------------------------------------------------------------- */
unsigned long strtoul(const char *s, char **end, int base) {
    const char *start = s;
    unsigned long v = 0;
    int neg = 0, any = 0;
    while (isspace((unsigned char)*s)) s++;
    if (*s == '+' || *s == '-') neg = *s++ == '-';
    if ((base == 0 || base == 16) && s[0] == '0' && (s[1] == 'x' || s[1] == 'X') && isxdigit((unsigned char)s[2])) {
        s += 2;
        base = 16;
    } else if (base == 0) {
        base = *s == '0' ? 8 : 10;
    }
    for (;; s++) {
        int d = isdigit((unsigned char)*s) ? *s - '0' : isalpha((unsigned char)*s) ? tolower(*s) - 'a' + 10 : 99;
        if (d >= base) break;
        v = v * (unsigned long)base + (unsigned long)d;
        any = 1;
    }
    if (end) *end = (char *)(any ? s : start);
    return neg ? -v : v;
}

long strtol(const char *s, char **end, int base) { return (long)strtoul(s, end, base); }
int  atoi(const char *s) { return (int)strtol(s, 0, 10); }
long atol(const char *s) { return strtol(s, 0, 10); }
int  abs(int v) { return v < 0 ? -v : v; }
long labs(long v) { return v < 0 ? -v : v; }

static unsigned rand_state = 1;
void srand(unsigned seed) { rand_state = seed; }
int  rand(void) {
    rand_state = rand_state * 1103515245u + 12345u;
    return (int)(rand_state >> 1);
}

/* ---- the environment ---------------------------------------------------------
 * environ points at the vector exec put on the stack until the first
 * change; then at a copy on the heap, which is the only one ever freed. */
static char **env_own;

static char **env_find(const char *name) {
    size_t n = strlen(name);
    for (char **e = environ; e && *e; e++)
        if (strncmp(*e, name, n) == 0 && (*e)[n] == '=') return e;
    return 0;
}

char *getenv(const char *name) {
    char **e = env_find(name);
    return e ? *e + strlen(name) + 1 : 0;
}

int setenv(const char *name, const char *value, int overwrite) {
    if (!*name || strchr(name, '=')) { errno = EINVAL; return -1; }
    char **e = env_find(name);
    if (e && !overwrite) return 0;
    char *s = malloc(strlen(name) + strlen(value) + 2);
    if (!s) return -1;
    strcpy(s, name); strcat(s, "="); strcat(s, value);
    if (e) { *e = s; return 0; }                /* the old string may be the stack's: it is left alone */
    size_t n = 0;
    while (environ && environ[n]) n++;
    char **v = malloc((n + 2) * sizeof *v);
    if (!v) { free(s); return -1; }
    for (size_t i = 0; i < n; i++) v[i] = environ[i];
    v[n] = s;
    v[n + 1] = 0;
    free(env_own);
    environ = env_own = v;
    return 0;
}

int unsetenv(const char *name) {
    if (!*name || strchr(name, '=')) { errno = EINVAL; return -1; }
    char **e;
    while ((e = env_find(name)) != 0)
        for (; *e; e++) e[0] = e[1];
    return 0;
}

/* Heapsort: no recursion, no extra memory, n log n whatever the input. */
static void swap_bytes(char *a, char *b, size_t size) {
    while (size--) { char t = *a; *a++ = *b; *b++ = t; }
}

void qsort(void *base, size_t n, size_t size, int (*cmp)(const void *, const void *)) {
    char *v = base;
    if (n < 2) return;
    for (size_t start = n / 2, end = n; end > 1; ) {
        if (start > 0) start--;
        else { end--; swap_bytes(v, v + end * size, size); }
        for (size_t root = start, child; (child = 2 * root + 1) < end; root = child) {
            if (child + 1 < end && cmp(v + child * size, v + (child + 1) * size) < 0) child++;
            if (cmp(v + root * size, v + child * size) >= 0) break;
            swap_bytes(v + root * size, v + child * size, size);
        }
    }
}

/* ---- malloc ----------------------------------------------------------------- */
/* Blocks one after another from the first break to the last, each with a
 * header of two words: its size (header included, a multiple of 8) and
 * whether it is free. malloc takes the first free block that is large
 * enough, joining free neighbours as it walks; free only marks. */
struct block { size_t size, free; };
static struct block *heap_start, *heap_end;

void *malloc(size_t n) {
    if (n > 0x7fffff00u) { errno = ENOMEM; return 0; }
    size_t need = ((n + 7) & ~(size_t)7) + sizeof(struct block);
    for (struct block *b = heap_start; b && b < heap_end; b = (struct block *)(void *)((char *)b + b->size)) {
        if (!b->free) continue;
        for (;;) {
            struct block *next = (struct block *)(void *)((char *)b + b->size);
            if (next >= heap_end || !next->free) break;
            b->size += next->size;
        }
        if (b->size < need) continue;
        if (b->size >= need + 16) {
            struct block *rest = (struct block *)(void *)((char *)b + need);
            rest->size = b->size - need;
            rest->free = 1;
            b->size = need;
        }
        b->free = 0;
        return b + 1;
    }
    size_t grow = need < 4096 ? 4096 : need;
    struct block *b = sbrk((int)grow);
    if (b == (void *)-1) { errno = ENOMEM; return 0; }
    if (!heap_start) heap_start = b;
    heap_end = (struct block *)(void *)((char *)b + grow);
    b->size = need;
    b->free = 0;
    if (grow - need >= 16) {
        struct block *rest = (struct block *)(void *)((char *)b + need);
        rest->size = grow - need;
        rest->free = 1;
    } else {
        b->size = grow;
    }
    return b + 1;
}

void free(void *p) {
    if (p) ((struct block *)p - 1)->free = 1;
}

void *calloc(size_t n, size_t size) {
    if (size && n > 0x7fffffffu / size) return 0;
    void *p = malloc(n * size);
    if (p) memset(p, 0, n * size);
    return p;
}

void *realloc(void *p, size_t n) {
    if (!p) return malloc(n);
    size_t have = ((struct block *)p - 1)->size - sizeof(struct block);
    if (n <= have) return p;
    void *q = malloc(n < have * 2 ? have * 2 : n);
    if (!q) return 0;
    memcpy(q, p, have);
    free(p);
    return q;
}

/* ---- stdio ------------------------------------------------------------------ */
struct _FILE {
    int  fd;
    char used, writing, eof, err, unbuffered, line, own_buf;
    int  unget;                 /* a character pushed back, or -1 */
    char *buf;
    int  pos, len;              /* reading: buf[pos..len) is unread; writing: buf[0..pos) is unwritten */
    char can_read, can_write;   /* how it was opened; writing says which of the two it is doing now */
};

#define NFILE 32
static char  buf_in[BUFSIZ], buf_out[BUFSIZ];
static FILE  files[NFILE] = {
    { 0, 1, 0, 0, 0, 0, 0, 0, -1, buf_in, 0, 0, 1, 0 },
    { 1, 1, 1, 0, 0, 0, 1, 0, -1, buf_out, 0, 0, 0, 1 },
    { 2, 1, 1, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 1 },
};
FILE *stdin = &files[0], *stdout = &files[1], *stderr = &files[2];

static int write_all(int fd, const char *p, int n) {
    while (n > 0) {
        int w = write(fd, p, (size_t)n);
        if (w <= 0) return -1;
        p += w;
        n -= w;
    }
    return 0;
}

int fflush(FILE *f) {
    if (!f) {
        for (int i = 0; i < NFILE; i++)
            if (files[i].used) fflush(&files[i]);
        return 0;
    }
    /* What is reported is this call's failure: the error flag stays up
     * until clearerr, but a stream that once failed may work again. */
    int r = 0;
    if (f->writing && f->pos) {
        if (write_all(f->fd, f->buf, f->pos) < 0) { f->err = 1; errno = EIO; r = EOF; }
        f->pos = 0;
    }
    return r;
}

/* A mode is r, w or a, with + for the other direction as well; b means
 * nothing here. */
static void set_mode(FILE *f, const char *mode) {
    int plus = strchr(mode, '+') != 0;
    f->can_read = mode[0] == 'r' || plus;
    f->can_write = mode[0] != 'r' || plus;
    f->writing = mode[0] != 'r';
}

static int open_flags(const char *mode) {
    int rw = strchr(mode, '+') ? O_RDWR : mode[0] == 'r' ? O_RDONLY : O_WRONLY;
    return mode[0] == 'r' ? rw : mode[0] == 'w' ? (rw | O_CREAT | O_TRUNC) : (rw | O_CREAT | O_APPEND);
}

FILE *fdopen(int fd, const char *mode) {
    for (int i = 0; i < NFILE; i++) {
        FILE *f = &files[i];
        if (f->used) continue;
        memset(f, 0, sizeof *f);
        f->buf = malloc(BUFSIZ);
        if (!f->buf) return 0;
        f->own_buf = 1;
        f->used = 1;
        f->fd = fd;
        f->unget = -1;
        set_mode(f, mode);
        return f;
    }
    return 0;
}

FILE *fopen(const char *path, const char *mode) {
    int fd = open(path, open_flags(mode));
    if (fd < 0) { errno = ENOENT; return 0; }
    FILE *f = fdopen(fd, mode);
    if (!f) close(fd);
    return f;
}

/* The same FILE for another file: what luaL_loadfile does to read a file
 * again from its start in another mode. */
FILE *freopen(const char *path, const char *mode, FILE *f) {
    fflush(f);
    close(f->fd);
    int fd = open(path, open_flags(mode));
    if (fd < 0) {
        errno = ENOENT;
        if (f->own_buf) free(f->buf);
        f->used = 0;
        return 0;
    }
    f->fd = fd;
    f->pos = f->len = 0;
    f->eof = f->err = 0;
    f->unget = -1;
    set_mode(f, mode);
    return f;
}

int setvbuf(FILE *f, char *buf, int mode, size_t size) {
    (void)buf; (void)size;                      /* the stream keeps its own buffer */
    if (mode != _IOFBF && mode != _IOLBF && mode != _IONBF) return -1;
    fflush(f);
    if (!f->buf && mode != _IONBF) {
        if (!(f->buf = malloc(BUFSIZ))) return -1;
        f->own_buf = 1;
    }
    f->unbuffered = mode == _IONBF;
    f->line = mode == _IOLBF;
    return 0;
}

/* A stream open both ways changes direction when it is used the other
 * way: what was read ahead is given back to the file, what was not yet
 * written is written. */
static int to_reading(FILE *f) {
    if (!f->can_read) { f->err = 1; errno = EBADF; return -1; }
    if (f->writing) { fflush(f); f->writing = 0; f->pos = f->len = 0; }
    return 0;
}

static int to_writing(FILE *f) {
    if (!f->can_write) { f->err = 1; errno = EBADF; return -1; }
    if (!f->writing) {
        int ahead = f->len - f->pos + (f->unget >= 0);
        if (ahead) lseek(f->fd, -ahead, SEEK_CUR);
        f->pos = f->len = 0;
        f->unget = -1;
        f->eof = 0;
        f->writing = 1;
    }
    return 0;
}

int fclose(FILE *f) {
    int r = fflush(f);
    if (close(f->fd) < 0) r = EOF;
    if (f->own_buf) free(f->buf);
    f->used = 0;
    return r;
}

static int fill(FILE *f) {
    if (to_reading(f) < 0 || f->eof) return EOF;
    /* Whoever is asked a question on the console should see it first. */
    if (f == stdin) fflush(stdout);
    int n = read(f->fd, f->buf, BUFSIZ);
    if (n <= 0) {
        if (n < 0) { f->err = 1; errno = EIO; }
        f->eof = 1;
        return EOF;
    }
    f->pos = 0;
    f->len = n;
    return 0;
}

int fgetc(FILE *f) {
    if (f->unget >= 0 && !f->writing) { int c = f->unget; f->unget = -1; return c; }
    if (f->pos >= f->len && fill(f) < 0) return EOF;
    return (unsigned char)f->buf[f->pos++];
}

int getc(FILE *f) { return fgetc(f); }
int getchar(void) { return fgetc(stdin); }
int ungetc(int c, FILE *f) { f->unget = c; return c; }

char *fgets(char *buf, int size, FILE *f) {
    int n = 0, c = 0;
    while (n < size - 1 && (c = fgetc(f)) != EOF) {
        buf[n++] = (char)c;
        if (c == '\n') break;
    }
    buf[n] = 0;
    return n ? buf : 0;
}

size_t fread(void *buf, size_t size, size_t n, FILE *f) {
    size_t want = size * n, got = 0;
    char *p = buf;
    if (to_reading(f) < 0) return 0;
    while (got < want) {
        if (f->unget >= 0) { p[got++] = (char)f->unget; f->unget = -1; continue; }
        if (f->pos >= f->len && fill(f) < 0) break;
        size_t k = (size_t)(f->len - f->pos);
        if (k > want - got) k = want - got;
        memcpy(p + got, f->buf + f->pos, k);
        f->pos += (int)k;
        got += k;
    }
    return size ? got / size : 0;
}

int fputc(int c, FILE *f) {
    char ch = (char)c;
    if (to_writing(f) < 0) return EOF;
    if (f->unbuffered) {
        if (write_all(f->fd, &ch, 1) < 0) { f->err = 1; errno = EIO; return EOF; }
        return (unsigned char)c;
    }
    f->buf[f->pos++] = ch;
    if ((f->pos == BUFSIZ || (f->line && c == '\n')) && fflush(f) < 0) return EOF;
    return (unsigned char)c;
}

int putc(int c, FILE *f) { return fputc(c, f); }
int putchar(int c) { return fputc(c, stdout); }

size_t fwrite(const void *buf, size_t size, size_t n, FILE *f) {
    size_t total = size * n;
    const char *p = buf;
    if (to_writing(f) < 0) return 0;
    if (f->unbuffered || total >= BUFSIZ) {
        if (fflush(f) < 0) return 0;
        if (write_all(f->fd, p, (int)total) < 0) { f->err = 1; errno = EIO; return 0; }
        return n;
    }
    for (size_t i = 0; i < total; i++)
        if (fputc(p[i], f) == EOF) return size ? i / size : 0;
    return n;
}

int fputs(const char *s, FILE *f) { return fwrite(s, 1, strlen(s), f) == strlen(s) ? 0 : EOF; }
int puts(const char *s) { return fputs(s, stdout) < 0 || fputc('\n', stdout) < 0 ? EOF : 0; }
int feof(FILE *f) { return f->eof; }
int ferror(FILE *f) { return f->err; }
void clearerr(FILE *f) { f->eof = f->err = 0; }
int fileno(FILE *f) { return f->fd; }

int fseek(FILE *f, long off, int whence) {
    fflush(f);
    if (!f->writing && whence == SEEK_CUR) off -= f->len - f->pos + (f->unget >= 0);
    f->pos = f->len = 0;
    f->unget = -1;
    f->eof = 0;
    if (f->can_read) f->writing = 0;            /* either direction may follow; a write will say so */
    return lseek(f->fd, (int)off, whence) < 0 ? -1 : 0;
}

long ftell(FILE *f) {
    int at = lseek(f->fd, 0, SEEK_CUR);
    if (at < 0) return -1;
    return f->writing ? at + f->pos : at - (f->len - f->pos) - (f->unget >= 0);
}

void perror(const char *s) {
    fprintf(stderr, "%s: %s\n", s, strerror(errno));
}

/* ---- printf ----------------------------------------------------------------- */
/* %[flags][width][.precision][length]conversion with flags - 0 + space #,
 * lengths hh h l ll z t, conversions d i u x X o c s p % and, through
 * float.c, e f g a for doubles (not long doubles). out() gets every
 * character; the count is of all of them. */
int __fmt_double(char *out, double value, int conv, int prec, int alt, int *neg);
struct sink {
    char  *buf;
    size_t size, n;
    FILE  *f;
};

static void out(struct sink *s, char c) {
    if (s->f) fputc(c, s->f);
    else if (s->n + 1 < s->size) s->buf[s->n] = c;
    s->n++;
}

static void pad(struct sink *s, char c, int n) {
    while (n-- > 0) out(s, c);
}

static int format(struct sink *s, const char *fmt, va_list ap) {
    for (; *fmt; fmt++) {
        if (*fmt != '%') { out(s, *fmt); continue; }
        int left = 0, zero = 0, plus = 0, space = 0, alt = 0, width = 0, prec = -1, lng = 0;
        for (fmt++; ; fmt++) {
            if (*fmt == '-') left = 1;
            else if (*fmt == '0') zero = 1;
            else if (*fmt == '+') plus = 1;
            else if (*fmt == ' ') space = 1;
            else if (*fmt == '#') alt = 1;
            else break;
        }
        if (*fmt == '*') {
            width = va_arg(ap, int);
            if (width < 0) { left = 1; width = -width; }
            fmt++;
        } else {
            while (isdigit((unsigned char)*fmt)) width = width * 10 + (*fmt++ - '0');
        }
        if (*fmt == '.') {
            prec = 0;
            fmt++;
            if (*fmt == '*') { prec = va_arg(ap, int); fmt++; }
            else while (isdigit((unsigned char)*fmt)) prec = prec * 10 + (*fmt++ - '0');
        }
        while (*fmt == 'l' || *fmt == 'h' || *fmt == 'z' || *fmt == 't' || *fmt == 'L') {
            if (*fmt == 'l') lng++;
            fmt++;
        }
        char tmp[24], sign = 0;
        const char *body = tmp, *prefix = "";
        int len = 0;
        switch (*fmt) {
        case 'd': case 'i': case 'u': case 'x': case 'X': case 'o': case 'p': {
            unsigned long long v;
            unsigned base = *fmt == 'o' ? 8 : (*fmt == 'x' || *fmt == 'X' || *fmt == 'p') ? 16 : 10;
            if (*fmt == 'p') {
                v = (unsigned long)va_arg(ap, void *);
                prefix = "0x";
            } else if (*fmt == 'd' || *fmt == 'i') {
                long long sv = lng >= 2 ? va_arg(ap, long long) : lng ? va_arg(ap, long) : va_arg(ap, int);
                if (sv < 0) { sign = '-'; v = 0ull - (unsigned long long)sv; }
                else { v = (unsigned long long)sv; sign = plus ? '+' : space ? ' ' : 0; }
            } else {
                v = lng >= 2 ? va_arg(ap, unsigned long long) : lng ? va_arg(ap, unsigned long)
                                                                    : va_arg(ap, unsigned);
                if (alt && v && base == 16) prefix = *fmt == 'X' ? "0X" : "0x";
                if (alt && base == 8) prefix = "0";
            }
            const char *digits = *fmt == 'X' ? "0123456789ABCDEF" : "0123456789abcdef";
            char *e = tmp + sizeof tmp;
            if (v || prec != 0)
                do { *--e = digits[v % base]; v /= base; } while (v);
            body = e;
            len = (int)(tmp + sizeof tmp - e);
            int zeros = prec > len ? prec - len : 0;
            int total = len + zeros + (sign != 0) + (int)strlen(prefix);
            if (prec < 0 && zero && !left && width > total) { zeros = width - total; total = width; }
            if (!left) pad(s, ' ', width - total);
            if (sign) out(s, sign);
            while (*prefix) out(s, *prefix++);
            pad(s, '0', zeros);
            for (int i = 0; i < len; i++) out(s, body[i]);
            if (left) pad(s, ' ', width - total);
            break;
        }
        case 'e': case 'E': case 'f': case 'F': case 'g': case 'G': case 'a': case 'A': {
            /* float.c writes the digits; sign and padding are done here.
             * A precision beyond 1,100 is cut: no double has that many
             * digits after the point that are not zero. */
            static char fbuf[1600];
            int neg, finite;
            double v = va_arg(ap, double);
            len = __fmt_double(fbuf, v, *fmt, prec > 1100 ? 1100 : prec, alt, &neg);
            finite = isdigit((unsigned char)fbuf[0]);
            sign = neg ? '-' : plus ? '+' : space ? ' ' : 0;
            int ftotal = len + (sign != 0), fzeros = 0;
            if (zero && !left && finite && width > ftotal) { fzeros = width - ftotal; ftotal = width; }
            if (!left) pad(s, ' ', width - ftotal);
            if (sign) out(s, sign);
            int skip = 0;
            if (fzeros && (*fmt == 'a' || *fmt == 'A')) { out(s, fbuf[0]); out(s, fbuf[1]); skip = 2; }   /* 0x first */
            pad(s, '0', fzeros);
            for (int i = skip; i < len; i++) out(s, fbuf[i]);
            if (left) pad(s, ' ', width - ftotal);
            break;
        }
        case 'c':
            tmp[0] = (char)va_arg(ap, int);
            len = 1;
            goto text;
        case 's':
            body = va_arg(ap, const char *);
            if (!body) body = "(null)";
            while (body[len] && (prec < 0 || len < prec)) len++;
        text:
            if (!left) pad(s, ' ', width - len);
            for (int i = 0; i < len; i++) out(s, body[i]);
            if (left) pad(s, ' ', width - len);
            break;
        case '%': out(s, '%'); break;
        case 0:   return (int)s->n;
        default:  out(s, '%'); out(s, *fmt); break;
        }
    }
    return (int)s->n;
}

int vfprintf(FILE *f, const char *fmt, va_list ap) {
    struct sink s = { 0, 0, 0, f };
    return format(&s, fmt, ap);
}

int vsnprintf(char *buf, size_t size, const char *fmt, va_list ap) {
    struct sink s = { buf, size, 0, 0 };
    int n = format(&s, fmt, ap);
    if (size) buf[s.n < size ? s.n : size - 1] = 0;
    return n;
}

int vsprintf(char *buf, const char *fmt, va_list ap) { return vsnprintf(buf, 0x7fffffff, fmt, ap); }

int printf(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int n = vfprintf(stdout, fmt, ap);
    va_end(ap);
    return n;
}

int fprintf(FILE *f, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int n;
    if (f->unbuffered) {
        /* One write for the whole message, so that messages of different
         * processes do not mix on the console. */
        char buf[256];
        n = vsnprintf(buf, sizeof buf, fmt, ap);
        if (write_all(f->fd, buf, n < (int)sizeof buf ? n : (int)sizeof buf - 1) < 0) f->err = 1;
    } else {
        n = vfprintf(f, fmt, ap);
    }
    va_end(ap);
    return n;
}

int snprintf(char *buf, size_t size, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, size, fmt, ap);
    va_end(ap);
    return n;
}

int sprintf(char *buf, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, 0x7fffffff, fmt, ap);
    va_end(ap);
    return n;
}

/* ---- leaving ---------------------------------------------------------------- */
static void (*exit_fns[8])(void);
static int nexit;

int atexit(void (*fn)(void)) {
    if (nexit == 8) return -1;
    exit_fns[nexit++] = fn;
    return 0;
}

void exit(int status) {
    while (nexit) exit_fns[--nexit]();
    fflush(0);
    _exit(status);
}

void abort(void) {
    fflush(0);
    kill(getpid(), SIGKILL);
    _exit(134);
}

void __assert_fail(const char *expr, const char *file, int line) {
    fprintf(stderr, "%s:%d: assertion failed: %s\n", file, line, expr);
    abort();
}

/* ---- directories ------------------------------------------------------------ */
struct _DIR {
    int fd;
    struct direntry e;
};

DIR *opendir(const char *path) {
    struct stat st;
    if (stat(path, &st) < 0 || st.type != T_DIR) return 0;
    DIR *d = malloc(sizeof *d);
    if (!d) return 0;
    d->fd = open(path, O_RDONLY);
    if (d->fd < 0) { free(d); return 0; }
    return d;
}

struct direntry *readdir(DIR *d) {
    struct dirent de;
    while (read(d->fd, &de, sizeof de) == (int)sizeof de) {
        if (!de.inum) continue;
        d->e.d_ino = de.inum;
        memcpy(d->e.d_name, de.name, DIRSIZ);
        d->e.d_name[DIRSIZ] = 0;
        return &d->e;
    }
    return 0;
}

int closedir(DIR *d) {
    close(d->fd);
    free(d);
    return 0;
}
