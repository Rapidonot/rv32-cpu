/* main.c - the kernel starts here (from entry.S), in supervisor mode with
 * paging off and interrupts off. */
#include "kernel.h"

void kmain(void) {
    kinit();
    kvm_init();
    trap_init();
    kprintf("rv32 kernel: %u KiB of RAM, %u pages free\n", (uint32_t)__ram_size >> 10, kfreepages());
    fs_init();
    proc_init();
    scheduler();
}
