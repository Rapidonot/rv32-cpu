// EXPECT: PASS
// REQUIRES: SMODE=1
// An instruction that one privilege mode may fetch and another may not,
// fetched first by the mode that may, then by the one that may not, with
// nothing in between that changes translation or protection (no write to
// satp or to a PMP register, no SFENCE.VMA, no FENCE.I). The second fetch
// must be refused although the very same address was fetched successfully
// a moment ago.
//
// The out-of-order core's instruction cache (rtl_ooo/ooo_fetch.v) keeps
// words that were fetched without an error and does not check them again
// when it hands them out, so a line carries the mode it was fetched in.
// This test is what that part of the tag is for (the injected bug
// f_cache_any_mode survived every other check). On the pipeline, which
// has no such cache, it is one more test of fetch permissions.
//
//   1. PMP, without paging: a block with R but no X below machine mode.
//      Machine mode runs it (entry not locked); then user mode and
//      supervisor mode jump to it: instruction access fault, mepc = mtval
//      = the block.
//   2. Paging, the same physical megapage mapped twice: at its own address
//      for supervisor mode (no U) and at UVA for user mode (U).
//        user mode runs the block at its UVA address (ECALL from U);
//        supervisor mode jumps to the same address: instruction page fault;
//        supervisor mode runs the block at its own address (ECALL from S);
//        user mode jumps to that address: instruction page fault.
#define CUSTOM_HANDLER
#include "directed.h"
#define UVA_OFFSET 0x80400000           /* from 0x80000000 to 0x00400000, modulo 2^32 */

// Leave machine mode for `mode` at the address in `addr`; the trap that
// must follow has cause `cause` and mepc (and mtval, unless it is an
// ECALL) equal to the register `epc`. Continues behind it, in machine mode.
#define ENTER(mode, addr, cause, epc)                                   \
        li s2, cause;                                                   \
        mv s3, epc;                                                     \
        la s4, 9f;                                                      \
        li t0, 0x1800;                                                  \
        csrc mstatus, t0;                                               \
        li t0, (mode) << 11;                                            \
        csrs mstatus, t0;                                               \
        csrw mepc, addr;                                                \
        mret;                                                           \
9:

TEST_BEGIN
        la s8, blk
        srli t0, s8, 2                  // entry 0: NAPOT, 8 bytes at `blk`, R only
        csrw pmpaddr0, t0
        li t0, 0x7fffffff               // entry 1: everything, RWX
        csrw pmpaddr1, t0
        li t0, 0x1f19
        csrw pmpcfg0, t0
        li s0, 0                        // traps taken
        li a2, 0                        // times a block has run

        // ---- 1. machine mode runs blk; user and supervisor mode may not
        la s4, 1f
        jr s8
1:      li t3, 1
        bne a2, t3, bad
        ENTER(0, s8, 1, s8)
        ENTER(1, s8, 1, s8)
        li t3, 2
        bne s0, t3, bad
        li t3, 1
        bne a2, t3, bad                 // blk has not run again

        // ---- 2. one megapage at two addresses, for two modes
        li t0, 0x1f00                   // entry 0 off: PMP allows everything
        csrw pmpcfg0, t0
        la t0, root
        li t1, 0x200000cf               // 0x80000000: V R W X A D, supervisor
        li t2, 0x800
        add t2, t0, t2
        sw t1, 0(t2)
        li t1, 0x200000df               // 0x00400000: the same megapage, user
        sw t1, 4(t0)
        srli t0, t0, 12
        li t1, 0x80000000
        or t0, t0, t1
        csrw satp, t0
        sfence.vma

        la s5, pblk                     // the block at its own address ...
        li t0, UVA_OFFSET
        add s6, s5, t0                  // ... and at its user address
        addi s10, s5, 4                 // its ECALL
        addi s9, s6, 4
        ENTER(0, s6, 8, s9)             // user mode runs it
        ENTER(1, s6, 12, s6)            // supervisor mode may not fetch a user page
        ENTER(1, s5, 9, s10)            // supervisor mode runs it at its own address
        ENTER(0, s5, 12, s5)            // user mode may not fetch a supervisor page
        li t3, 6
        bne s0, t3, bad
        li t3, 3
        bne a2, t3, bad                 // pblk ran twice, no more
        PASS_END
bad:    FAIL_END

        .balign 8
blk:    addi a2, a2, 1
        jr s4
        .balign 32
pblk:   addi a2, a2, 1
        ecall

        .balign 4
trap_handler:
        csrr t5, mcause
        bne t5, s2, bad
        csrr t5, mepc
        bne t5, s3, bad
        addi t6, s2, -8
        sltiu t6, t6, 2
        bnez t6, 1f                     // an ECALL: mtval says nothing
        csrr t5, mtval
        bne t5, s3, bad
1:      addi s0, s0, 1
        csrw mepc, s4                   // go on in machine mode
        li t5, 0x1800
        csrs mstatus, t5
        mret
TEST_DATA
        .balign 4096
root:   .fill 1024, 4, 0
