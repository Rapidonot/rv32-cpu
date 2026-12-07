// EXPECT: PASS
// REQUIRES: SMODE=1
// PMP applies to the page-table walker's reads, which are made as supervisor
// mode makes them. With the root page table in a PMP region that supervisor
// mode may not read, every translation ends in an access fault of the
// access's own kind (load, store, fetch) with mtval = the virtual address,
// and nothing is cached; once the region is readable the same accesses work.
// Machine mode itself (MPRV clear) is not affected: the entry is not locked.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        la s5, root
        srli t0, s5, 2
        ori t0, t0, 0x1ff               // NAPOT, 4 KiB: the root table
        csrw pmpaddr0, t0
        li t0, 0x7fffffff               // everything else
        csrw pmpaddr1, t0
        li s6, 0x1f18                   // entry 1: NAPOT RWX; entry 0: NAPOT, nothing
        csrw pmpcfg0, s6

        li t0, 0x200000cf               // root[0x200]: megapage, RAM onto itself, V R W X A D
        li t1, 0x800
        add t1, t1, s5
        sw t0, 0(t1)                    // (machine mode may write it)
        srli t0, s5, 12
        li t1, 0x80000000
        or t0, t0, t1
        csrw satp, t0
        sfence.vma

        li s0, 0                        // faults taken
        la s7, data
        li t0, 0x20800                  // MPRV, MPP = S: loads and stores as supervisor mode
        csrs mstatus, t0
        li s2, 5
        mv s3, s7
ld1:    lw a0, 0(s7)                    // load access fault
        li s2, 7
ld2:    sw a0, 0(s7)                    // store access fault
        li t0, 0x20000
        csrc mstatus, t0
        li t3, 2
        bne s0, t3, bad

        li s2, 1                        // fetch access fault, in supervisor mode
        la s3, sup
        la s4, back
        li t0, 0x1800
        csrc mstatus, t0
        li t0, 0x0800
        csrs mstatus, t0
        csrw mepc, s3
        mret
back:   li t3, 3
        bne s0, t3, bad

        ori t0, s6, 0x01                // entry 0: readable now
        csrw pmpcfg0, t0
        li t0, 0x1800                   // MPP = S again (the last MRET left U there)
        csrc mstatus, t0
        li t0, 0x20800
        csrs mstatus, t0
        li s2, 0                        // no more faults
        lw a0, 0(s7)
        li t3, 0x11223344
        bne a0, t3, bad
        sw a0, 4(s7)
        li t0, 0x20000
        csrc mstatus, t0
        la s3, sup
        la s4, back2
        csrw mepc, s3
        mret                            // MPP is S
back2:  li t3, 3
        bne s0, t3, bad
        li t3, 0x55
        bne a1, t3, bad                 // sup has run
        PASS_END
bad:    FAIL_END

        .balign 4
sup:    li a1, 0x55                     // supervisor mode gets here only once the walk works
        ecall

        .balign 4
trap_handler:
        csrr t5, mcause
        li t6, 9
        beq t5, t6, 2f                  // the ECALL in sup
        bne t5, s2, bad
        csrr t5, mtval
        bne t5, s3, bad
        addi s0, s0, 1
        li t6, 1
        beq s2, t6, 1f
        csrr t5, mepc                   // a load or store: skip it
        addi t5, t5, 4
        csrw mepc, t5
        mret
1:      csrr t5, mepc
        bne t5, s3, bad
2:      csrw mepc, s4                   // go on in machine mode
        li t5, 0x1800
        csrs mstatus, t5
        mret
TEST_DATA
        .balign 4096
root:   .fill 1024, 4, 0
