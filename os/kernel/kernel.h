/* kernel.h - everything the kernel's files share. */
#ifndef KERNEL_H
#define KERNEL_H
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include "syscall.h"
#include "sbi.h"
#include "fs.h"

/* ---- the machine --------------------------------------------------------- */
#define RAM_BASE    0x80000000u
#define PGSIZE      4096u
#define PGSHIFT     12
#define MEGA        0x400000u               /* a megapage: 4 MiB */
#define PGROUNDUP(a)   (((a) + PGSIZE - 1) & ~(PGSIZE - 1))
#define PGROUNDDOWN(a) ((a) & ~(PGSIZE - 1))

/* Devices are mapped, as megapages for the kernel only, at DEV_BASE:
 * the timer block (physical 0x0200_0000) first. */
#define DEV_BASE    0xf0000000u
#define MTIME_LO    (*(volatile uint32_t *)(DEV_BASE + 0xbff8))
#define MTIME_HI    (*(volatile uint32_t *)(DEV_BASE + 0xbffc))

/* The video device's framebuffer, as the kernel uses it (fbcon.c). */
#define FB_W        160u
#define FB_H        120u

/* Clock cycles between timer interrupts: the length of a time slice and
 * the unit of sleep() and uptime(). 270 a second at the board's 27 MHz. */
#define TICK_CYCLES 100000u

/* Page-table entry bits (Sv32). PTE_COW is one of the two bits the
 * hardware leaves to software: the page is shared after a fork and must be
 * copied before it is written. */
#define PTE_V   0x001u
#define PTE_R   0x002u
#define PTE_W   0x004u
#define PTE_X   0x008u
#define PTE_U   0x010u
#define PTE_G   0x020u
#define PTE_A   0x040u
#define PTE_D   0x080u
#define PTE_COW 0x100u
#define PTE2PA(pte)  (((pte) >> 10) << 12)
#define PA2PTE(pa)   (((pa) >> 12) << 10)
#define PTE_FLAGS(pte) ((pte) & 0x3ffu)
typedef uint32_t pte_t;
typedef pte_t *pagetable_t;                 /* a page of 1024 entries */

/* sstatus, sie, scause */
#define SSTATUS_SIE   0x002u
#define SSTATUS_SPIE  0x020u
#define SSTATUS_SPP   0x100u
#define SIE_SSIE      0x002u
#define SIE_STIE      0x020u
#define SIE_SEIE      0x200u

#define csr_read(name)        ({ uint32_t v_; __asm__ volatile("csrr %0, " #name : "=r"(v_)); v_; })
#define csr_write(name, v)    __asm__ volatile("csrw " #name ", %0" : : "r"((uint32_t)(v)))
#define csr_set(name, bits)   __asm__ volatile("csrs " #name ", %0" : : "r"((uint32_t)(bits)))
#define csr_clear(name, bits) __asm__ volatile("csrc " #name ", %0" : : "r"((uint32_t)(bits)))

/* ---- a user address space ------------------------------------------------- */
/* 0x0000_0000  never mapped (the first 64 KiB: null pointers fault)
 * 0x0001_0000  the program: text, read-only data, data, bss
 *              then the heap, up to the break (sbrk), filled in on demand
 * USTACK_TOP   the stack grows down from here, filled in on demand, at
 *              most USTACK_MAX bytes
 * 0x8000_0000  the kernel (not accessible in user mode) */
#define USER_MIN    0x00010000u
#define USTACK_TOP  0x7ffff000u
#define USTACK_MAX  0x00040000u             /* 256 KiB */
#define UBRK_MAX    0x70000000u
/* FB_UVA (syscall.h), between the two: the video device, after fbmap(). */

/* ---- processes -------------------------------------------------------------- */
#define NPROC   32
#define NOFILE  32                          /* open files per process */
#define NFILE   128                         /* open files in the system */
#define MAXARG  32                          /* exec: arguments */
#define MAXPATH 64

/* What trap_entry saves, at the top of the process's kernel stack. */
struct trapframe {
    uint32_t ra, sp, gp, tp, t0, t1, t2, s0, s1;
    uint32_t a0, a1, a2, a3, a4, a5, a6, a7;
    uint32_t s2, s3, s4, s5, s6, s7, s8, s9, s10, s11;
    uint32_t t3, t4, t5, t6;
    uint32_t sepc, sstatus;
    uint32_t cpu;                           /* while in user mode: the hart's struct cpu, for trap_entry */
    uint32_t pad[2];                        /* keeps the stack 16-byte aligned */
};

/* What swtch saves: the registers a C function may rely on across a call. */
struct context {
    uint32_t ra, sp;
    uint32_t s[12];
};

enum procstate { UNUSED, RUNNABLE, RUNNING, SLEEPING, ZOMBIE };

struct file;
struct proc {
    enum procstate state;
    int            pid;
    struct proc   *parent;
    pagetable_t    pagetable;
    char          *kstack;                  /* one page */
    struct trapframe *tf;                   /* at the top of kstack */
    struct context ctx;
    const void    *chan;                    /* what it sleeps on */
    int            killed;                  /* signal that is to end it, or 0 */
    int            pgid;                    /* process group: what a shell calls a job */
    uint32_t       sigign;                  /* signals it has asked not to get (bit per signal) */
    int            xstatus;                 /* wait status, once a zombie */
    uint32_t       brk_start, brk;          /* the heap is [brk_start, brk) */
    struct file   *ofile[NOFILE];
    struct inode  *cwd;                     /* current directory; 0 without a filesystem */
    char           name[16];
    /* For a machine with fast and small cores (proc.c, "two kinds"). */
    int            busy;                    /* 0 to BUSY_MAX: up when a tick ends its turn, down to 0 when it sleeps */
    uint32_t       ticks_fast, ticks_small; /* the ticks that ended its turns, by the kind of core it was on */
};
#define BUSY_MAX 3
#define BUSY     2                          /* from here up it is a busy process: one for a fast core */

/* ---- processors ------------------------------------------------------------- */
/* The machine may have several harts (docs/MP.md). The kernel is one
 * critical section: a hart takes the kernel lock (klock) when it enters
 * from user mode and gives it back when it returns there, or when its
 * scheduler finds nothing to run and waits; a process that gives the
 * processor away inside the kernel hands the lock to the scheduler it
 * switches to. So kernel code still runs as if there were one processor,
 * and what several harts buy is user code running at the same time.
 *
 * What a hart has for itself is its struct cpu, and tp points to it
 * whenever the kernel runs (trap_entry reloads it on the way in from user
 * mode, from the word above the trap frame, where trap_return left it). */
#define NCPU 8
struct cpu {
    struct proc   *proc;                    /* the process running here, 0 in the scheduler */
    struct context sched_ctx;               /* this hart's scheduler */
    uint32_t       hart;
    uint64_t       next_tick;               /* when its next timer interrupt is due */
    int            idle;                    /* waiting in the scheduler with nothing to run */
    int            fast;                    /* a fast core, in a machine with two kinds */
};
extern struct cpu cpus[NCPU];
extern int ncpu;                            /* harts the kernel runs on */
extern int kinds;                           /* the scheduler heeds the two kinds (nfast != 0, until cpu(CPU_KINDS, 0)) */
extern int nfast;                           /* how many are fast cores; 0 when all are of one kind */
register struct cpu *thiscpu __asm__("tp");
#define cur (thiscpu->proc)                 /* the running process, 0 in the scheduler */
void klock(void);
void kunlock(void);
void smp_count(void);                       /* find the other harts */
void smp_init(void);                        /* and start them */
void kick(void);                            /* wake a hart that has nothing to run */
#define MSIP(h)     ((volatile uint32_t *)(DEV_BASE + 4 * (h)))
/* Which harts are fast cores, a bit each; a bus error in a machine with
 * one kind of core (rtl_mp/mp_timer.v). */
#define KINDS       ((volatile uint32_t *)(DEV_BASE + 0x8000))
void proc_tick(void);                       /* a timer tick ended the running process's turn */

/* ---- files ------------------------------------------------------------------ */
enum filetype { FD_NONE, FD_CONSOLE, FD_PIPE, FD_INODE };
struct pipe;
struct file {
    enum filetype type;
    int           ref;
    char          readable, writable, append;
    struct pipe  *pipe;
    struct inode *ip;                       /* FD_INODE: a file or directory */
    uint32_t      off;                      /* and the position in it */
};

/* An inode in memory (fs.c): a counted copy of the one on the disk. */
struct inode {
    uint32_t inum;
    int      ref;
    uint16_t type, nlink;
    uint32_t size;
    uint32_t addrs[NDIRECT + 2];
};

/* ---- functions ---------------------------------------------------------------- */
/* entry.S */
void swtch(struct context *from, struct context *to);
void idle_wait(uint32_t n);                 /* wait for an interrupt, n rounds at most */
extern char idle_wait_end[];
void _kernel_entry2(void);                  /* where the firmware starts the harts after the first */
void trap_return(void);                     /* sp = the trap frame to return through */
void trap_entry(void);

/* console.c */
void console_putc(int c);
void console_intr(void);
int  console_read(uint32_t uva, int n);
int  console_write(uint32_t uva, int n);
int  console_ctl(uint32_t op, uint32_t arg);
void kprintf(const char *fmt, ...);
void panic(const char *msg) __attribute__((noreturn));
long sbi_call(int fn, uint32_t a0, uint32_t a1);

/* fbcon.c */
int  fb_present(void);
void fbcon_putc(int c);
int  fbcon_ctl(uint32_t v);
void fbcon_repaint(void);
int  fbcon_size(void);
int  fb_map(struct proc *p);

/* gpu.c */
int  gpu_draw(struct proc *p, uint32_t ulist, uint32_t nwords);

/* npu.c */
int  npu_run(struct proc *p, uint32_t ucmds, uint32_t n);

/* kalloc.c */
void     kinit(void);
void    *kalloc(void);                      /* a zeroed page, or 0 */
void     kfree(void *page);                 /* drops one reference */
void     kref(void *page);                  /* one more reference */
int      krefcount(void *page);
uint32_t kfreepages(void);

/* vm.c */
void        kvm_init(void);
void        kvm_switch(void);               /* the kernel's own page table */
void        uvm_switch(pagetable_t pt);
pagetable_t uvm_create(void);
void        uvm_free(pagetable_t pt);
int         uvm_pages(pagetable_t pt);
int         uvm_map(pagetable_t pt, uint32_t va, uint32_t pa, uint32_t perm);
int         uvm_map_dev(pagetable_t pt, uint32_t va, uint32_t pa);
void        uvm_unmap(pagetable_t pt, uint32_t from, uint32_t to);
int         uvm_fork(pagetable_t parent, pagetable_t child);
int         uvm_fault(struct proc *p, uint32_t va, int write);
void       *uva2ka(struct proc *p, uint32_t va, int write);
int         copyout(struct proc *p, uint32_t uva, const void *src, uint32_t n);
int         copyin(struct proc *p, void *dst, uint32_t uva, uint32_t n);
int         copyinstr(struct proc *p, char *dst, uint32_t uva, uint32_t max);

/* proc.c */
extern struct proc  procs[NPROC];
void proc_init(void);
void scheduler(void) __attribute__((noreturn));
void yield(void);
void sleep_on(const void *chan);
void wakeup(const void *chan);
int  proc_fork(void);
void proc_exit(int xstatus) __attribute__((noreturn));
int  proc_wait(int pid, uint32_t ustatus, int options);
int  proc_kill(int pid, int sig);
int  proc_killpg(int pgid, int sig);
int  proc_setpgid(int pid, int pgid);
int  proc_info(uint32_t slot, uint32_t uinfo);
int  cpu_ctl(uint32_t op, uint32_t a, uint32_t b);

/* exec.c */
int  exec(struct proc *p, const char *path, char *args, int argc, int envc, uint32_t arglen);

/* trap.c */
extern uint32_t ticks;
void trap_init(void);                       /* for the hart that calls it */
int  kprobe(volatile uint32_t *addr, uint32_t *value);

/* syscall.c */
void syscall(struct proc *p);

/* file.c */
struct file *file_alloc(void);
struct file *file_dup(struct file *f);
void         file_close(struct file *f);
int          file_read(struct file *f, uint32_t uva, int n);
int          file_write(struct file *f, uint32_t uva, int n);
int          file_seek(struct file *f, int32_t off, int whence);
int          pipe_alloc(struct file **rd, struct file **wr);

/* fs.c: everything that changes the disk must be between begin_op and
 * end_op, and iput always, since it may free the inode. */
extern int fs_mounted;
void          fs_init(void);
void          begin_op(void);
void          end_op(void);
struct inode *iget(uint32_t inum);
struct inode *idup(struct inode *ip);
void          iput(struct inode *ip);
void          itrunc(struct inode *ip);
int           readi(struct inode *ip, int user, uint32_t dst, uint32_t off, uint32_t n);
int           writei(struct inode *ip, int user, uint32_t src, uint32_t off, uint32_t n);
struct inode *namei(const char *path);
struct inode *fs_create(const char *path, uint16_t type);
int           fs_unlink(const char *path);
int           fs_link(const char *old, const char *new);

/* string.c */
void  *memset(void *dst, int c, size_t n);
void  *memcpy(void *dst, const void *src, size_t n);
void  *memmove(void *dst, const void *src, size_t n);
size_t strlen(const char *s);
int    strcmp(const char *a, const char *b);

/* The programs built into the kernel image (progs.S, generated). */
struct prog { const char *name; const uint8_t *start; const uint8_t *end; };
extern const struct prog progs[];
extern const int nprogs;

extern char _kernel_end[];                  /* first byte after the kernel image */
extern char __ram_size[];                   /* its address is the size of RAM */

#endif
