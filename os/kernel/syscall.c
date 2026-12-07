/* syscall.c - the system calls (include/syscall.h, docs/OS.md).
 *
 * Arguments are in the trap frame's a0-a2 and are never trusted: a
 * pointer is only ever used through copyin, copyout, copyinstr or uva2ka
 * (vm.c), which check it against the process's own page table.
 */
#include "kernel.h"

static struct file *fd_file(struct proc *p, uint32_t fd) {
    return fd < NOFILE ? p->ofile[fd] : 0;
}

static int fd_alloc(struct proc *p, struct file *f) {
    for (int fd = 0; fd < NOFILE; fd++)
        if (!p->ofile[fd]) { p->ofile[fd] = f; return fd; }
    return -1;
}

static int sys_exec(struct proc *p, uint32_t upath, uint32_t uargv) {
    char path[MAXPATH];
    if (copyinstr(p, path, upath, sizeof path) < 0) return -1;
    /* The argument strings, one after another, in a page of their own. */
    char *args = kalloc();
    if (!args) return -1;
    int argc = 0, r = -1;
    uint32_t len = 0;
    for (;; argc++) {
        uint32_t uarg;
        if (argc > MAXARG || copyin(p, &uarg, uargv + 4 * (uint32_t)argc, 4) < 0) goto out;
        if (!uarg) break;
        int n = copyinstr(p, args + len, uarg, PGSIZE - len);
        if (n < 0) goto out;
        len += (uint32_t)n + 1;
    }
    r = exec(p, path, args, argc, len);
    if (r >= 0) p->tf->a1 = p->tf->sp;      /* argv, set by exec (a0 is the return value) */
out:
    kfree(args);
    return r;
}

static int sys_pipe(struct proc *p, uint32_t ufds) {
    struct file *rd, *wr;
    if (pipe_alloc(&rd, &wr) < 0) return -1;
    int fds[2];
    fds[0] = fd_alloc(p, rd);
    fds[1] = fds[0] < 0 ? -1 : fd_alloc(p, wr);
    if (fds[1] < 0 || copyout(p, ufds, fds, sizeof fds) < 0) {
        if (fds[0] >= 0) p->ofile[fds[0]] = 0;
        if (fds[1] >= 0) p->ofile[fds[1]] = 0;
        file_close(rd);
        file_close(wr);
        return -1;
    }
    return fds[0] < 0 ? -1 : 0;
}

/* Move the break by incr bytes; returns the old one. Growing costs nothing
 * until the memory is touched (vm.c); shrinking gives pages back. */
static int sys_sbrk(struct proc *p, int32_t incr) {
    uint32_t old = p->brk, new = old + (uint32_t)incr;
    if (incr >= 0 ? (new < old || new > UBRK_MAX) : (new > old || new < p->brk_start)) return -1;
    if (PGROUNDUP(new) < PGROUNDUP(old)) uvm_unmap(p->pagetable, PGROUNDUP(new), PGROUNDUP(old));
    p->brk = new;
    return (int)old;
}

static int sys_sleep(struct proc *p, uint32_t n) {
    uint32_t start = ticks;
    while (ticks - start < n) {
        if (p->killed) return -1;
        sleep_on(&ticks);
    }
    return 0;
}

static int sys_open(struct proc *p, uint32_t upath, uint32_t flags) {
    char path[MAXPATH];
    if (copyinstr(p, path, upath, sizeof path) < 0 || flags > O_RDWR) return -1;
    if (strcmp(path, "/dev/console") != 0) return -1;      /* all there is, before the filesystem */
    struct file *f = file_alloc();
    if (!f) return -1;
    f->type = FD_CONSOLE;
    f->readable = flags != O_WRONLY;
    f->writable = flags != O_RDONLY;
    int fd = fd_alloc(p, f);
    if (fd < 0) file_close(f);
    return fd;
}

void syscall(struct proc *p) {
    struct trapframe *tf = p->tf;
    uint32_t a0 = tf->a0, a1 = tf->a1, a2 = tf->a2;
    struct file *f;
    int r = -1;

    switch (tf->a7) {
    case SYS_exit:    proc_exit((int)(a0 & 0xff) << 8);
    case SYS_fork:    r = proc_fork(); break;
    case SYS_wait:    r = proc_wait((int)a0, a1, (int)a2); break;
    case SYS_exec:    r = sys_exec(p, a0, a1); break;
    case SYS_getpid:  r = p->pid; break;
    case SYS_getppid: r = p->parent ? p->parent->pid : 0; break;
    case SYS_read:    if ((f = fd_file(p, a0))) r = file_read(f, a1, (int)a2); break;
    case SYS_write:   if ((f = fd_file(p, a0))) r = file_write(f, a1, (int)a2); break;
    case SYS_close:
        if ((f = fd_file(p, a0))) { p->ofile[a0] = 0; file_close(f); r = 0; }
        break;
    case SYS_dup:
        if ((f = fd_file(p, a0)) && (r = fd_alloc(p, f)) >= 0) file_dup(f);
        break;
    case SYS_pipe:    r = sys_pipe(p, a0); break;
    case SYS_kill:    r = proc_kill((int)a0, (int)a1); break;
    case SYS_sbrk:    r = sys_sbrk(p, (int32_t)a0); break;
    case SYS_sleep:   r = sys_sleep(p, a0); break;
    case SYS_yield:   yield(); r = 0; break;
    case SYS_uptime:  r = (int)ticks; break;
    case SYS_open:    r = sys_open(p, a0, a1); break;
    case SYS_freemem: r = (int)kfreepages(); break;
    default:          r = -1; break;
    }
    /* p->tf is still this process's frame, also after exec. */
    tf->a0 = (uint32_t)r;
}
