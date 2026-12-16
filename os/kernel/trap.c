/* trap.c - traps: system calls, faults, the timer and the console.
 *
 * A trap from user mode is a system call, an interrupt, or a mistake of
 * the program's. The last is never the kernel's problem: page faults that
 * the address space explains (copy-on-write, heap and stack pages not yet
 * there) are served, and everything else ends the process with the
 * signal Unix would send. A trap from the kernel can only be an interrupt
 * in the idle loop; anything else is a bug in the kernel and stops it.
 *
 * With several harts the kernel lock (proc.c) is taken here on the way in
 * from user mode and given back on the way out.
 */
#include "kernel.h"

uint32_t ticks;

static uint64_t now(void) {
    uint32_t hi, lo;
    do { hi = MTIME_HI; lo = MTIME_LO; } while (hi != MTIME_HI);
    return (uint64_t)hi << 32 | lo;
}

/* Read a word that may not be there (a device this machine may lack):
 * 1 and the word, or 0 if the read was a bus error. The load is one
 * four-byte instruction, which trap() steps over when it fails; the
 * breakpoint behind the jump is where a wrong step would land. */
static volatile int probing;

int kprobe(volatile uint32_t *addr, uint32_t *value) {
    uint32_t v;
    probing = 1;
    __asm__ volatile(".option push\n.option norvc\nlw %0, 0(%1)\nj 1f\nebreak\n1:\n.option pop" : "=&r"(v) : "r"(addr));
    int ok = probing == 1;
    probing = 0;
    if (ok) *value = v;
    return ok;
}

void trap_init(void) {
    struct cpu *c = thiscpu;
    csr_write(stvec, (uint32_t)trap_entry);
    csr_write(sscratch, 0);
    c->next_tick = now() + TICK_CYCLES;
    sbi_call(SBI_SET_TIMER, (uint32_t)c->next_tick, (uint32_t)(c->next_tick >> 32));
    csr_write(sie, SIE_STIE | SIE_SEIE | SIE_SSIE);
}

/* Returns 1 for a timer tick. */
static int interrupt(uint32_t cause) {
    if (cause == 0x80000005u) {
        /* Every hart has its timer, for its time slices; the time of day
         * is counted by hart 0's. */
        struct cpu *c = thiscpu;
        c->next_tick += TICK_CYCLES;
        if (c->next_tick <= now()) c->next_tick = now() + TICK_CYCLES;      /* fell behind */
        sbi_call(SBI_SET_TIMER, (uint32_t)c->next_tick, (uint32_t)(c->next_tick >> 32));
        if (c->hart == 0) {
            ticks++;
            wakeup(&ticks);
        }
        return 1;
    }
    if (cause == 0x80000001u) {
        /* Another hart's kick(): there may be something to run. Coming
         * out of the scheduler's wait is all it is for. */
        csr_clear(sip, SIE_SSIE);
        return 0;
    }
    if (cause == 0x80000009u) {
        console_intr();
        return 0;
    }
    kprintf("scause=%p\n", cause);
    panic("unexpected interrupt");
}

void trap(struct trapframe *tf) {
    uint32_t cause = csr_read(scause), tval = csr_read(stval);

    if (tf->sstatus & SSTATUS_SPP) {
        /* An interrupt arrives in the kernel only while the scheduler
         * waits, and it waits without the kernel lock. */
        if (cause & 0x80000000u) {
            klock();
            interrupt(cause);
            kunlock();
            /* Whatever it was, the scheduler should look again. */
            if (tf->sepc >= (uint32_t)idle_wait && tf->sepc < (uint32_t)idle_wait_end) tf->a0 = 1;
            return;
        }
        if (cause == 5 && probing) { probing = 2; tf->sepc += 4; return; }
        kprintf("scause=%p sepc=%p stval=%p\n", cause, tf->sepc, tval);
        panic("trap in the kernel");
    }

    klock();                                /* in from user mode */
    struct proc *p = cur;
    int tick = 0;
    if (cause & 0x80000000u) {
        tick = interrupt(cause);
    } else if (cause == 8) {                        /* ECALL */
        tf->sepc += 4;
        if (!p->killed) syscall(p);
    } else if (cause == 12 || cause == 13 || cause == 15) {     /* page faults */
        /* A page the process has a right to, but none is free: there is
         * nothing to return to. Unix kills someone too. */
        int r = uvm_fault(p, tval, cause == 15);
        if (r < 0) proc_kill(p->pid, r == -2 ? SIGKILL : SIGSEGV);
    } else if (cause == 2) {
        proc_kill(p->pid, SIGILL);
    } else if (cause == 3) {
        proc_kill(p->pid, SIGTRAP);
    } else if (cause == 0 || cause == 4 || cause == 6) {        /* misaligned */
        proc_kill(p->pid, SIGBUS);
    } else {
        /* Access faults (1, 5, 7). The kernel maps RAM into user space,
         * where there are none, and after fbmap() the video device, whose
         * pages have addresses with nothing behind them (after the last
         * pixel, between the registers). Touching those is the program's
         * fault like the others. */
        proc_kill(p->pid, SIGSEGV);
    }

    if (p->killed) proc_exit(p->killed);
    if (tick) {
        proc_tick();
        yield();
        if (p->killed) proc_exit(p->killed);
    }
    kunlock();                              /* back to user mode */
}
