// EXPECT: PASS
// REQUIRES: SMODE=1
// PMP below machine mode, without paging. Entry 0 is not locked, so machine
// mode ignores it; supervisor and user mode do not:
//   - a store by machine mode with mstatus.MPRV set is checked as the mode
//     in MPP: refused where entry 0 lacks W (store access fault, mtval =
//     the address), allowed again once MPRV is clear;
//   - a fetch in user or supervisor mode from a region without X is an
//     instruction access fault (mepc = mtval = the address); with X it runs;
//   - an address that no entry matches cannot be accessed below machine mode.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        la s7, data
        srli t0, s7, 2                  // entry 0: NAPOT, 8 bytes at `data`, R only
        csrw pmpaddr0, t0
        la s8, blk
        srli t0, s8, 2                  // entry 1: NAPOT, 8 bytes at `blk`, R only (no X)
        csrw pmpaddr1, t0
        li t0, 0x7fffffff               // entry 2: everything, RWX
        csrw pmpaddr2, t0
        li t0, 0x1f1919
        csrw pmpcfg0, t0

        li s0, 0                        // faults taken
        li a0, 0x5a
        sw a0, 0(s7)                    // machine mode: allowed, the entry is not locked
        li s2, 7                        // expected cause
        mv s3, s7                       // expected mtval
        li t0, 0x20000                  // MPRV, MPP = U (0)
        csrs mstatus, t0
        lw a1, 0(s7)                    // R: allowed
        sw a0, 0(s7)                    // store access fault
        li t0, 0x800                    // MPP = S
        csrs mstatus, t0
        sw a0, 0(s7)                    // store access fault
        sw a0, 8(s7)                    // outside entry 0: allowed
        li t0, 0x20000
        csrc mstatus, t0
        sw a0, 4(s7)                    // machine mode again: allowed
        li t3, 2
        bne s0, t3, bad
        li t3, 0x5a
        bne a1, t3, bad

        // ---- fetch from a region without X: user mode, then supervisor mode
        li s2, 1
        mv s3, s8
        li a1, 0                        // mode: 0, then 1
1:      la s4, 2f
        li t0, 0x1800
        csrc mstatus, t0
        slli t0, a1, 11
        csrs mstatus, t0
        csrw mepc, s8
        mret
2:      addi a1, a1, 1
        li t3, 2
        bne a1, t3, 1b
        li t3, 4
        bne s0, t3, bad

        // ---- with X it runs
        li t0, 0x1f1d19                 // entry 1: R and X
        csrw pmpcfg0, t0
        li s2, 0                        // no fault expected (0 is never a cause here)
        la s4, 3f
        li t0, 0x1800
        csrc mstatus, t0
        csrw mepc, s8
        li a2, 0
        mret                            // user mode
3:      li t3, 7
        bne a2, t3, bad

        // ---- no entry matches: nothing can be fetched below machine mode
        csrw pmpcfg0, x0
        li s2, 1
        la s4, 4f
        li t0, 0x1800
        csrc mstatus, t0
        csrw mepc, s8
        mret
4:      li t3, 5
        bne s0, t3, bad
        PASS_END
bad:    FAIL_END

        .balign 8
blk:    li a2, 7
        ecall

        .balign 4
trap_handler:
        csrr t5, mcause
        addi t6, t5, -8
        sltiu t6, t6, 2
        bnez t6, 2f                     // ECALL from U or S: blk has run
        bne t5, s2, bad
        csrr t5, mtval
        bne t5, s3, bad
        addi s0, s0, 1
        li t6, 1
        beq s2, t6, 1f
        csrr t5, mepc                   // a store: skip it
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
