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

/* The strings of a null-terminated vector in user memory, appended to
 * args at *len. Their number (at most MAXARG), or -1. */
static int copy_strings(struct proc *p, uint32_t uvec, char *args, uint32_t *len) {
    for (int n = 0;; n++) {
        uint32_t ustr;
        if (n > MAXARG || copyin(p, &ustr, uvec + 4 * (uint32_t)n, 4) < 0) return -1;
        if (!ustr) return n;
        int k = copyinstr(p, args + *len, ustr, PGSIZE - *len);
        if (k < 0) return -1;
        *len += (uint32_t)k + 1;
    }
}

/* uenvp: the environment, a vector like argv, or 0 for an empty one. */
static int sys_exec(struct proc *p, uint32_t upath, uint32_t uargv, uint32_t uenvp) {
    char path[MAXPATH];
    if (copyinstr(p, path, upath, sizeof path) < 0) return -1;
    /* The argument strings and then the environment's, one after another,
     * in a page of their own. */
    char *args = kalloc();
    if (!args) return -1;
    int r = -1, envc = 0;
    uint32_t len = 0;
    int argc = copy_strings(p, uargv, args, &len);
    if (argc < 0 || (uenvp && (envc = copy_strings(p, uenvp, args, &len)) < 0)) goto out;
    r = exec(p, path, args, argc, envc, len);
    if (r >= 0) p->tf->a1 = p->tf->sp;      /* argv, set by exec (a0 is the return value; a2, envp, is set there too) */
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
 * until the memory is touched (vm.c); shrinking gives pages back. The
 * kernel promises more than it may be able to keep (a process that
 * touches what cannot be had is killed, trap.c), but not what it could
 * never keep: a heap larger than all of RAM is refused here, so that a
 * program asking for a gigabyte is told no and can carry on. */
static int sys_sbrk(struct proc *p, int32_t incr) {
    uint32_t old = p->brk, new = old + (uint32_t)incr;
    if (incr >= 0 ? (new < old || new > UBRK_MAX) : (new > old || new < p->brk_start)) return -1;
    if (incr > 0 && new - p->brk_start > (uint32_t)__ram_size) return -1;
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
    uint32_t mode = flags & 3;
    if (copyinstr(p, path, upath, sizeof path) < 0 || mode > O_RDWR ||
        (flags & ~(3u | O_CREAT | O_TRUNC | O_APPEND)))
        return -1;
    struct file *f = file_alloc();
    if (!f) return -1;
    f->readable = mode != O_WRONLY;
    f->writable = mode != O_RDONLY;
    f->append = (flags & O_APPEND) != 0;
    int fd = -1;
    begin_op();
    struct inode *ip = (flags & O_CREAT) ? fs_create(path, T_FILE) : namei(path);
    if (ip && ip->type == T_DEV) {
        /* The only device there is. */
        iput(ip);
        f->type = FD_CONSOLE;
        fd = fd_alloc(p, f);
    } else if (ip && !(ip->type == T_DIR && (mode != O_RDONLY || (flags & O_TRUNC)))) {
        if ((flags & O_TRUNC) && ip->type == T_FILE && f->writable) itrunc(ip);
        f->type = FD_INODE;
        f->ip = ip;
        fd = fd_alloc(p, f);
        if (fd < 0) { iput(ip); f->type = FD_NONE; }
    } else if (ip) {
        iput(ip);
    } else if (!fs_mounted && strcmp(path, "/dev/console") == 0 && !(flags & ~3u)) {
        f->type = FD_CONSOLE;               /* without a disk the console still has its name */
        fd = fd_alloc(p, f);
    }
    end_op();
    if (fd < 0) { f->type = FD_NONE; f->ref = 0; }
    return fd;
}

static int stat_inode(struct proc *p, struct inode *ip, uint32_t ust) {
    struct stat st = { ip->type, ip->inum, ip->nlink, ip->size };
    return copyout(p, ust, &st, sizeof st);
}

static int sys_stat(struct proc *p, uint32_t upath, uint32_t ust) {
    char path[MAXPATH];
    if (copyinstr(p, path, upath, sizeof path) < 0) return -1;
    begin_op();
    struct inode *ip = namei(path);
    int r = ip ? stat_inode(p, ip, ust) : -1;
    if (ip) iput(ip);
    end_op();
    return r;
}

/* mkdir, unlink, chdir (which: the system call), and link with two paths. */
static int sys_path(struct proc *p, uint32_t which, uint32_t upath, uint32_t upath2) {
    char path[MAXPATH], path2[MAXPATH];
    struct inode *ip;
    int r = -1;
    if (copyinstr(p, path, upath, sizeof path) < 0) return -1;
    if (which == SYS_link && copyinstr(p, path2, upath2, sizeof path2) < 0) return -1;
    if (!fs_mounted) return -1;
    begin_op();
    switch (which) {
    case SYS_mkdir:
        if ((ip = fs_create(path, T_DIR)) != 0) { iput(ip); r = 0; }
        break;
    case SYS_unlink: r = fs_unlink(path); break;
    case SYS_link:   r = fs_link(path, path2); break;
    case SYS_chdir:
        ip = namei(path);
        if (ip && ip->type == T_DIR) { iput(p->cwd); p->cwd = ip; r = 0; }
        else if (ip) iput(ip);
        break;
    }
    end_op();
    return r;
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
    case SYS_exec:    r = sys_exec(p, a0, a1, a2); break;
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
    case SYS_killpg:  r = proc_killpg((int)a0, (int)a1); break;
    case SYS_setpgid: r = proc_setpgid((int)a0, (int)a1); break;
    case SYS_consctl:
        if (a0 == CONS_ISATTY) r = (f = fd_file(p, a1)) != 0 && f->type == FD_CONSOLE;
        else r = console_ctl(a0, a1);
        break;
    case SYS_fbmap:   r = fb_map(p); break;
    case SYS_gpu:     r = gpu_draw(p, a0, a1); break;
    case SYS_npu:     r = npu_run(p, a0, a1); break;
    case SYS_sigign:
        r = (int)p->sigign;
        p->sigign = a0 & SIG_IGNORABLE;
        break;
    case SYS_procinfo: r = proc_info(a0, a1); break;
    case SYS_cpu:     r = cpu_ctl(a0, a1, a2); break;
    case SYS_sbrk:    r = sys_sbrk(p, (int32_t)a0); break;
    case SYS_sleep:   r = sys_sleep(p, a0); break;
    case SYS_yield:   yield(); r = 0; break;
    case SYS_uptime:  r = (int)ticks; break;
    case SYS_open:    r = sys_open(p, a0, a1); break;
    case SYS_freemem: r = (int)kfreepages(); break;
    case SYS_lseek:   if ((f = fd_file(p, a0))) r = file_seek(f, (int32_t)a1, (int)a2); break;
    case SYS_fstat:
        if ((f = fd_file(p, a0)) && f->type == FD_INODE) r = stat_inode(p, f->ip, a1);
        break;
    case SYS_stat:    r = sys_stat(p, a0, a1); break;
    case SYS_mkdir: case SYS_unlink: case SYS_link: case SYS_chdir:
        r = sys_path(p, tf->a7, a0, a1);
        break;
    default:          r = -1; break;
    }
    /* p->tf is still this process's frame, also after exec. */
    tf->a0 = (uint32_t)r;
}
