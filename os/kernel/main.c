/* main.c - the kernel starts here (from entry.S), in supervisor mode with
 * paging off and interrupts off. */
#include "kernel.h"

void kmain(void) {
    thiscpu = &cpus[0];
    kinit();
    kvm_init();
    trap_init();
    kprintf("rv32 kernel: %u KiB of RAM, %u pages free\n", (uint32_t)__ram_size >> 10, kfreepages());
    smp_count();
    fs_init();
    proc_init();
    klock();                                /* before another hart can run anything */
    smp_init();
    scheduler();
}

/* The other harts (entry.S), each on its own scheduler stack. */
void kmain2(uint32_t hart) {
    thiscpu = &cpus[hart];
    kvm_switch();
    trap_init();
    klock();
    scheduler();
}
