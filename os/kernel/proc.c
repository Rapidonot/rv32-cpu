/* proc.c - processes and the scheduler.
 *
 * The kernel is never interrupted while it works for a process (supervisor
 * interrupts are off from trap entry to the return to user mode; only the
 * idle loop below lets them in), and with several harts only one is in
 * the kernel at a time: the kernel lock (kernel.h, "processors"). So
 * kernel code runs until it gives the processor away itself, by sleep_on,
 * yield or exit, and needs no other locks. What keeps user programs from
 * holding a processor
 * is the timer interrupt, which arrives in user mode and ends in yield()
 * (trap.c).
 *
 * Each process has a page of kernel stack. Each hart's scheduler has its
 * own stack and its own context; switching between processes always goes
 * through it. A process may run on another hart each time.
 */
#include "kernel.h"

struct proc  procs[NPROC];
struct cpu   cpus[NCPU];
int          ncpu = 1;
int          nfast;
int          kinds;
char         cpu_stacks[NCPU][PGSIZE] __attribute__((aligned(16)));    /* the schedulers' of harts 1 and up (entry.S); hart 0's is the boot stack */
static int   next_pid = 1;

/* The kernel lock (kernel.h, "processors"): 0 free, 1 held. */
static volatile uint32_t biglock;

/* A hart that waits for it looks with a plain load, and not in every
 * cycle: an AMOSWAP takes the bus the harts share for itself (its lock,
 * docs/MP.md), and harts that tried in a loop left the others one plain
 * request in five cycles between them. With four cores, two of them
 * waiting like that, hart 0's firmware could not take a received byte
 * from the UART before the next one arrived, and typed characters were
 * lost (thirty-ninth run: three of the seven sessions on the RTL). */
void klock(void) {
    for (;;) {
        if (!biglock && !__atomic_exchange_n(&biglock, 1, __ATOMIC_ACQUIRE)) return;
        for (int i = 0; i < 16; i++) __asm__ volatile("");      /* in registers */
    }
}

void kunlock(void) {
    __atomic_store_n(&biglock, 0, __ATOMIC_RELEASE);
}

/* Find the other harts: a hart exists if it has an msip register in the
 * timer block (a read of the first one that does not is a bus error). */
void smp_count(void) {
    uint32_t v;
    while (ncpu < NCPU && kprobe(MSIP(ncpu), &v)) {
        cpus[ncpu].hart = (uint32_t)ncpu;
        ncpu++;
    }
    if (ncpu > 1) kprintf("rv32 kernel: %d processors\n", ncpu);
    /* Two kinds of core? Only if some are fast and some are not: a
     * machine of fast cores alone is a machine of one kind. */
    if (ncpu > 1 && kprobe(KINDS, &v)) {
        int n = 0;
        for (int i = 0; i < ncpu; i++) n += (int)(v >> i & 1);
        if (n > 0 && n < ncpu) {
            for (int i = 0; i < ncpu; i++) cpus[i].fast = (int)(v >> i & 1);
            nfast = n;
            kinds = 1;
            kprintf("rv32 kernel: %d fast cores, %d small\n", nfast, ncpu - nfast);
        }
    }
}

/* Start them. Each begins in entry.S and ends in its scheduler, waiting
 * for the kernel lock, which the caller holds. */
void smp_init(void) {
    for (int i = 1; i < ncpu; i++)
        if (sbi_call(SBI_HART_START, (uint32_t)i, (uint32_t)_kernel_entry2) != 0) panic("smp_init");
}

/* Something became runnable: if a hart is waiting with nothing to run,
 * interrupt it (one of them; it finds the process when it has the lock). */
void kick(void) {
    /* With two kinds of core, a small one first: what has just become
     * runnable was waiting, and is no busy process ("two kinds", below). */
    for (int fast = 0; fast <= kinds; fast++)
        for (int i = 0; i < ncpu; i++)
            if (cpus[i].idle && &cpus[i] != thiscpu && (!kinds || cpus[i].fast == fast)) {
                cpus[i].idle = 0;           /* one kick is enough until it has looked */
                sbi_call(SBI_IPI, cpus[i].hart, 0);
                return;
            }
}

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
    struct trapframe *tf = cur->tf;
    kunlock();                              /* the scheduler's: this goes to user mode */
    __asm__ volatile("mv sp, %0; j trap_return" : : "r"(tf));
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
    if (exec(p, "init", args, 1, 0, sizeof args) < 0) panic("cannot start init");
    p->tf->a0 = 1;
    p->pgid = p->pid;
    p->state = RUNNABLE;
}

/* ---- two kinds of core --------------------------------------------------
 * In a machine with fast cores and small ones (nfast != 0; docs/MP.md,
 * "Fast cores and small cores") the kernel wants the processes that
 * compute on the fast cores and those that mostly wait on the small ones.
 * What a process is, it shows: a turn that a timer tick ends counts it up
 * (to BUSY_MAX), and going to sleep sets it back to 0, so a process is
 * busy after two turns in a row that it used up, and stops being so the
 * moment it waits for something.
 *
 * A fast core's scheduler takes a busy process if one can run, else any.
 * A small core's takes one that is not busy if one can run; a busy one
 * it takes only when no fast core is waiting for work, and if one is, it
 * wakes that core and leaves the process to it (pick, below). No process is left
 * lying for the sake of the rule: whatever can run is run by the first
 * core free for it, the rule only decides which when there is a choice.
 * With one kind of core none of this is used, nor while a program has
 * switched it off (cpu(CPU_KINDS, 0): os/bin/pe.c does, to show what the
 * rule is worth); the ticks are counted by the kind of core all the same. */
void proc_tick(void) {
    struct proc *p = cur;
    if (p->busy < BUSY_MAX) p->busy++;
    if (thiscpu->fast) p->ticks_fast++; else p->ticks_small++;
}

/* Is there a fast core that will take a busy process soon? One that waits
 * with nothing to run: wake it. One on its way to look at the table
 * (woken, and not yet through the kernel lock). Or one running a process
 * that is not busy: it looks when that process sleeps, or at its next
 * tick at the latest, and takes a busy one first. Without this last case
 * a busy process could stay on a small core for good: the waiters wake at
 * hart 0's tick, a fast core with nothing else to do takes one, and if
 * the small core's tick falls while it is at that, every time, the small
 * core found no fast core free, every time (seen on the model: one of the
 * two busy processes on a small core for a whole run, under one order of
 * the harts in three). */
static int kick_fast(void) {
    int soon = 0;
    for (int i = 0; i < ncpu; i++) {
        if (!cpus[i].fast || &cpus[i] == thiscpu) continue;
        if (cpus[i].idle) {
            cpus[i].idle = 0;
            sbi_call(SBI_IPI, cpus[i].hart, 0);
            return 1;
        }
        if (!cpus[i].proc || cpus[i].proc->busy < BUSY) soon = 1;
    }
    return soon;
}

/* The process this core should run next, looking from `from` on round the
 * table, or 0. */
static struct proc *pick(struct cpu *c, struct proc *from) {
    struct proc *mine = 0, *other = 0;
    for (int i = 0; i < NPROC; i++) {
        struct proc *p = procs + (from - procs + i) % NPROC;
        if (p->state == RUNNABLE) {
            if ((p->busy >= BUSY) == (c->fast != 0)) { if (!mine) mine = p; }
            else if (!other) other = p;
        }
    }
    if (c->fast) return mine ? mine : other;
    /* A small core that sees a busy process lying there says so to a fast
     * core with nothing to run, whether it has found one of its own kind
     * or not: with the wake-up left to the core that has nothing else to
     * do, the busy process lay until a tick somewhere (seen on the model
     * under random orders of the harts: three turns in ten on small
     * cores). If a fast core will come for it, it is left for that core. */
    if (other && kick_fast()) return mine;
    return mine ? mine : other;
}

/* Every hart runs this, with the kernel lock held whenever it looks at
 * the table. A process it switches to runs with that lock until it leaves
 * the kernel, and comes back here holding it. */
void scheduler(void) {
    struct cpu *c = thiscpu;
    struct proc *next = procs;              /* two kinds: where to look from */
    for (;;) {
        int ran = 0;
        for (struct proc *p = procs; p < procs + NPROC; p++) {
            if (kinds) {
                /* One process a round, chosen by kind. */
                if (ran || !(p = pick(c, next))) break;
                next = p + 1 == procs + NPROC ? procs : p + 1;
            } else if (p->state != RUNNABLE) continue;
            p->state = RUNNING;
            c->proc = p;
            uvm_switch(p->pagetable);
            swtch(&c->sched_ctx, &p->ctx);
            kvm_switch();
            c->proc = 0;
            ran = 1;
        }
        if (!ran) {
            /* Nothing to run: wait for an interrupt, without the lock.
             * This is the only place where the kernel itself can be
             * interrupted. */
            c->idle = 1;
            kunlock();                      /* the others may work meanwhile */
            idle_wait(0x7fffffffu);
            klock();                        /* to look again */
            c->idle = 0;
        }
    }
}

/* Back to the scheduler; the caller has set cur->state. */
static void sched(void) {
    swtch(&cur->ctx, &thiscpu->sched_ctx);
}

void yield(void) {
    cur->state = RUNNABLE;
    sched();
}

/* Sleep until someone calls wakeup(chan) or the process is killed.
 * Callers loop: being woken does not mean the condition holds. */
void sleep_on(const void *chan) {
    cur->busy = 0;                          /* it waits: not one for a fast core (above) */
    cur->chan = chan;
    cur->state = SLEEPING;
    sched();
    cur->chan = 0;
}

void wakeup(const void *chan) {
    for (struct proc *p = procs; p < procs + NPROC; p++)
        if (p->state == SLEEPING && p->chan == chan) { p->state = RUNNABLE; kick(); }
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
    c->pgid = p->pgid;
    c->sigign = p->sigign;
    c->brk_start = p->brk_start;
    c->brk = p->brk;
    *c->tf = *p->tf;
    c->tf->a0 = 0;                          /* fork returns 0 in the child */
    for (int i = 0; i < NOFILE; i++)
        if (p->ofile[i]) c->ofile[i] = file_dup(p->ofile[i]);
    if (p->cwd) c->cwd = idup(p->cwd);
    memcpy(c->name, p->name, sizeof c->name);
    c->state = RUNNABLE;
    kick();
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

static void deliver(struct proc *p, int sig) {
    if (sig && !p->killed && !(p->sigign & (1u << sig))) {
        p->killed = sig;
        if (p->state == SLEEPING) p->state = RUNNABLE;
        kick();
    }
}

/* Send a signal. A signal ends the process, unless the process ignores it
 * (sigign): it is marked, woken if it sleeps, and exits on its way out of
 * the kernel (trap.c). Signal 0 only asks whether the process exists. */
int proc_kill(int pid, int sig) {
    if (sig < 0 || sig >= NSIG) return -1;
    for (struct proc *p = procs; p < procs + NPROC; p++) {
        if (p->state == UNUSED || p->state == ZOMBIE || p->pid != pid) continue;
        deliver(p, sig);
        return 0;
    }
    return -1;
}

/* The same to every process of a group; -1 if the group has nobody. */
int proc_killpg(int pgid, int sig) {
    int r = -1;
    if (sig < 0 || sig >= NSIG || pgid <= 0) return -1;
    for (struct proc *p = procs; p < procs + NPROC; p++) {
        if (p->state == UNUSED || p->state == ZOMBIE || p->pgid != pgid) continue;
        deliver(p, sig);
        r = 0;
    }
    return r;
}

/* Put the caller or one of its children (pid; 0: the caller) into group
 * pgid (0: a group of its own, named after its pid). */
int proc_setpgid(int pid, int pgid) {
    if (pid < 0 || pgid < 0) return -1;
    for (struct proc *p = procs; p < procs + NPROC; p++) {
        if (p->state == UNUSED || p->state == ZOMBIE) continue;
        if (pid ? (p->pid != pid || (p != cur && p->parent != cur)) : p != cur) continue;
        p->pgid = pgid ? pgid : p->pid;
        return 0;
    }
    return -1;
}

/* One slot of the table, for ps. */
int proc_info(uint32_t slot, uint32_t uinfo) {
    if (slot >= NPROC) return -1;
    struct proc *p = &procs[slot];
    if (p->state == UNUSED) return 0;
    struct procinfo pi;
    memset(&pi, 0, sizeof pi);
    pi.pid = p->pid;
    pi.ppid = p->parent ? p->parent->pid : 0;
    pi.pgid = p->pgid;
    pi.state = (int)p->state;
    pi.pages = p->pagetable ? uvm_pages(p->pagetable) : 0;
    pi.busy = p->busy >= BUSY;
    pi.ticks_fast = p->ticks_fast;
    pi.ticks_small = p->ticks_small;
    memcpy(pi.name, p->name, sizeof pi.name);
    return copyout(cur, uinfo, &pi, sizeof pi) < 0 ? -1 : 1;
}

/* The machine's processors, for os/bin/pe.c (syscall.h). */
int cpu_ctl(uint32_t op, uint32_t a, uint32_t b) {
    if (op == CPU_INFO) {
        struct cpuinfo ci[CPU_MAX];
        if (a > CPU_MAX) return -1;
        if (a > (uint32_t)ncpu) a = (uint32_t)ncpu;
        for (uint32_t i = 0; i < a; i++) {
            ci[i].fast = cpus[i].fast;
            ci[i].pid = cpus[i].proc ? cpus[i].proc->pid : 0;
            ci[i].heeded = kinds;
        }
        return copyout(cur, b, ci, a * sizeof ci[0]) < 0 ? -1 : ncpu;
    }
    if (op == CPU_KINDS && nfast && a <= 1) {
        int was = kinds;
        kinds = (int)a;
        return was;
    }
    return -1;
}
