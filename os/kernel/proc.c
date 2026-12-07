/* proc.c - processes and the scheduler.
 *
 * One processor, and the kernel is never interrupted while it works for a
 * process (supervisor interrupts are off from trap entry to the return to
 * user mode; only the idle loop below lets them in). So kernel code runs
 * until it gives the processor away itself, by sleep_on, yield or exit,
 * and needs no locks. What keeps user programs from holding the processor
 * is the timer interrupt, which arrives in user mode and ends in yield()
 * (trap.c).
 *
 * Each process has a page of kernel stack. The scheduler has its own stack
 * and its own context; switching between processes always goes through it.
 */
#include "kernel.h"

struct proc  procs[NPROC];
struct proc *cur;
static struct context sched_ctx;
static int   next_pid = 1;

static void forkret(void);

/* A free slot with a kernel stack, or 0. */
static struct proc *proc_alloc(void) {
    for (struct proc *p = procs; p < procs + NPROC; p++) {
        if (p->state != UNUSED) continue;
        char *stack = kalloc();
        if (!stack) return 0;
        memset(p, 0, sizeof *p);
        p->kstack = stack;
        p->tf = (struct trapframe *)(stack + PGSIZE - sizeof(struct trapframe));
        p->pid = next_pid++;
        /* Its first run starts in forkret, on its own stack, and from
         * there leaves the kernel through the trap frame. */
        p->ctx.ra = (uint32_t)forkret;
        p->ctx.sp = (uint32_t)p->tf;
        return p;
    }
    return 0;
}

static void forkret(void) {
    __asm__ volatile("mv sp, %0; j trap_return" : : "r"(cur->tf));
    __builtin_unreachable();
}

/* The first process: /init, with the console as its files 0, 1 and 2. */
void proc_init(void) {
    struct proc *p = proc_alloc();
    struct file *f = file_alloc();
    if (!p || !f) panic("proc_init");
    f->type = FD_CONSOLE;
    f->readable = f->writable = 1;
    p->ofile[0] = f;
    p->ofile[1] = file_dup(f);
    p->ofile[2] = file_dup(f);
    if (fs_mounted) p->cwd = iget(ROOT_INUM);
    static char args[] = "init";
    if (exec(p, "init", args, 1, sizeof args) < 0) panic("cannot start init");
    p->tf->a0 = 1;
    p->state = RUNNABLE;
}

void scheduler(void) {
    for (;;) {
        int ran = 0;
        for (struct proc *p = procs; p < procs + NPROC; p++) {
            if (p->state != RUNNABLE) continue;
            p->state = RUNNING;
            cur = p;
            uvm_switch(p->pagetable);
            swtch(&sched_ctx, &p->ctx);
            kvm_switch();
            cur = 0;
            ran = 1;
        }
        if (!ran) {
            /* Nothing to run: wait for an interrupt. This is the only
             * place where the kernel itself can be interrupted. */
            csr_set(sstatus, SSTATUS_SIE);
            __asm__ volatile("wfi");
            csr_clear(sstatus, SSTATUS_SIE);
        }
    }
}

/* Back to the scheduler; the caller has set cur->state. */
static void sched(void) {
    swtch(&cur->ctx, &sched_ctx);
}

void yield(void) {
    cur->state = RUNNABLE;
    sched();
}

/* Sleep until someone calls wakeup(chan) or the process is killed.
 * Callers loop: being woken does not mean the condition holds. */
void sleep_on(const void *chan) {
    cur->chan = chan;
    cur->state = SLEEPING;
    sched();
    cur->chan = 0;
}

void wakeup(const void *chan) {
    for (struct proc *p = procs; p < procs + NPROC; p++)
        if (p->state == SLEEPING && p->chan == chan) p->state = RUNNABLE;
}

/* The child shares the parent's pages until one of them writes (vm.c), so
 * fork needs little memory itself; but both will need pages of their own
 * as soon as they run. A fork that would leave fewer than FORK_RESERVE
 * free pages fails instead of producing processes that die of it. */
#define FORK_RESERVE 16

int proc_fork(void) {
    struct proc *p = cur, *c;
    if (kfreepages() < FORK_RESERVE || !(c = proc_alloc())) return -1;
    c->pagetable = uvm_create();
    if (!c->pagetable || uvm_fork(p->pagetable, c->pagetable) < 0) {
        if (c->pagetable) uvm_free(c->pagetable);
        kfree(c->kstack);
        c->state = UNUSED;
        return -1;
    }
    c->parent = p;
    c->brk_start = p->brk_start;
    c->brk = p->brk;
    *c->tf = *p->tf;
    c->tf->a0 = 0;                          /* fork returns 0 in the child */
    for (int i = 0; i < NOFILE; i++)
        if (p->ofile[i]) c->ofile[i] = file_dup(p->ofile[i]);
    if (p->cwd) c->cwd = idup(p->cwd);
    memcpy(c->name, p->name, sizeof c->name);
    c->state = RUNNABLE;
    return c->pid;
}

void proc_exit(int xstatus) {
    struct proc *p = cur;
    if (p->pid == 1) {
        kprintf("init exited, status %d: stopping\n", xstatus);
        sbi_call(SBI_SHUTDOWN, 0, 0);
    }
    for (int i = 0; i < NOFILE; i++)
        if (p->ofile[i]) { file_close(p->ofile[i]); p->ofile[i] = 0; }
    if (p->cwd) {
        begin_op();
        iput(p->cwd);
        end_op();
        p->cwd = 0;
    }
    /* Its memory goes now; the slot and the kernel stack, which this code
     * is running on, when the parent waits. */
    kvm_switch();
    uvm_free(p->pagetable);
    p->pagetable = 0;
    /* Children go to init, which waits for anything. */
    for (struct proc *c = procs; c < procs + NPROC; c++)
        if (c->state != UNUSED && c->parent == p) {
            c->parent = &procs[0];
            if (c->state == ZOMBIE) wakeup(&procs[0]);
        }
    p->xstatus = xstatus;
    p->state = ZOMBIE;
    wakeup(p->parent);
    sched();
    panic("zombie ran");
}

/* Wait for a child (pid > 0: that one; -1: any) to end. Returns its pid
 * and stores its status at ustatus if that is not 0; 0 with WNOHANG if
 * none has ended yet; -1 if there is no such child. */
int proc_wait(int pid, uint32_t ustatus, int options) {
    struct proc *p = cur;
    for (;;) {
        int have = 0;
        for (struct proc *c = procs; c < procs + NPROC; c++) {
            if (c->state == UNUSED || c->parent != p || (pid > 0 && c->pid != pid)) continue;
            have = 1;
            if (c->state != ZOMBIE) continue;
            if (ustatus && copyout(p, ustatus, &c->xstatus, sizeof c->xstatus) < 0) return -1;
            int cpid = c->pid;
            kfree(c->kstack);
            c->state = UNUSED;
            return cpid;
        }
        if (!have || p->killed) return -1;
        if (options & WNOHANG) return 0;
        sleep_on(p);
    }
}

/* Send a signal. Every signal ends the process: it is marked, woken if it
 * sleeps, and exits on its way out of the kernel (trap.c). Signal 0 only
 * asks whether the process exists. */
int proc_kill(int pid, int sig) {
    if (sig < 0 || sig >= NSIG) return -1;
    for (struct proc *p = procs; p < procs + NPROC; p++) {
        if (p->state == UNUSED || p->state == ZOMBIE || p->pid != pid) continue;
        if (sig && !p->killed) {
            p->killed = sig;
            if (p->state == SLEEPING) p->state = RUNNABLE;
        }
        return 0;
    }
    return -1;
}
