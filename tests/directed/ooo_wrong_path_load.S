// EXPECT: PASS
// A load behind a branch that turns out to be mispredicted, still on the
// bus when the branch is found out. A core that reads memory before it
// knows the load will retire must throw that answer away: by the time it
// arrives, the instruction at the branch's real target may sit where the
// load sat and own the register the load was to write. Each case makes
// the branch and the load's address wait for the same divide, so that the
// read goes out shortly before the branch executes, with a different
// distance between the two in every case, and puts something slow at the target (a
// divide, a load from elsewhere, a store and its load, an add that waits
// for a divide), whose result is used at once. With bus wait states
// (make stall) the answers come later still. The retire trace is compared
// with the reference model's, so a wrong value anywhere fails. (Written for the out-of-order core, rtl_ooo/;
// for the pipeline it is one more test of loads behind branches.)
#include "directed.h"

// The load's address is computed first, from the divide's result; then
// the branch's operand, through j more instructions that follow from each
// other. A core that executes one of them a cycle sends the read out
// about j cycles before it executes the branch (j = 0: in the same cycle,
// or the read a little later).
// k: instructions between the divide and the load's address
// The target is one piece of code for all the cases of a kind, so that
// from the second case on the instruction cache has it and its first
// instruction is renamed two or three cycles after the branch executed:
// with a target fetched from the bus (as every case's own copy was,
// before) the dropped load's answer was always back first.
.macro CASE j, k, tgt
        la   s5, 2f
        li   a2, 1000
        li   a3, 7
        li   t2, 0x111
        li   t4, 0x222
        div  t0, a2, a3                 // 142, and late
        mv   t3, t0
        .rept \k
        addi t3, t3, 0
        .endr
        andi t3, t3, 4                  // 4
        add  t3, t3, s3                 // words nothing has read before: no cache has them
        addi s3, s3, 32
        mv   t1, t0
        .rept \j
        addi t1, t1, 1
        .endr
        bnez t1, \tgt                   // taken; never seen before
        lw   t2, 0(t3)                  // never retires
        lw   t4, 4(t3)
        lw   t2, 8(t3)
        j    bad
2:
.endm

.macro ALL tgt, first:vararg
        CASE 0, 0, \tgt
        CASE 1, 0, \tgt
        CASE 2, 0, \tgt
        CASE 3, 0, \tgt
        CASE 4, 0, \tgt
        CASE 5, 0, \tgt
        CASE 6, 0, \tgt
        CASE 0, 1, \tgt
        CASE 1, 1, \tgt
        CASE 2, 1, \tgt
        CASE 3, 1, \tgt
        CASE 4, 1, \tgt
        CASE 5, 1, \tgt
        CASE 6, 1, \tgt
        CASE 0, 2, \tgt
        CASE 1, 2, \tgt
        CASE 2, 2, \tgt
        CASE 3, 2, \tgt
        CASE 4, 2, \tgt
        CASE 5, 2, \tgt
        CASE 6, 2, \tgt
        CASE 0, 3, \tgt
        CASE 1, 3, \tgt
        CASE 2, 3, \tgt
        CASE 3, 3, \tgt
        CASE 4, 3, \tgt
        CASE 5, 3, \tgt
        CASE 6, 3, \tgt
        // (Behind the cases: a branch forwards is guessed not taken.)
        j    3f
\tgt:   \first
        add  s2, s2, t2
        add  s2, s2, t4
        slli s2, s2, 1
        jr   s5
3:
.endm

// A store in the load's place, and the load that reads it back.
.macro STLD
        sw   a2, 48(s0)
        lw   t2, 48(s0)
.endm
// An add that waits for a divide begun at the target.
.macro DIVADD
        div  t4, a2, a3
        add  t2, t4, t4
.endm

TEST_BEGIN
        la   s0, wdata
        la   s3, fresh
        li   s2, 0
        ALL  tgt0, div  t2, a2, a3
        ALL  tgt1, lw   t2, 32(s0)
        ALL  tgt2, divu t4, a3, t0
        ALL  tgt3, lhu  t4, 38(s0)
        ALL  tgt4, STLD
        ALL  tgt5, DIVADD
        PASS_END
bad:    FAIL_END
TEST_DATA
        .balign 4
wdata:  .word 0xbad00001, 0xbad00002, 0xbad00003, 0xbad00004
        .word 0xbad00005, 0xbad00006, 0xbad00007, 0xbad00008
        .word 0x600d0001, 0x600d0002, 0x600d0003, 0x600d0004
        .word 0, 0, 0, 0
// What the loads that never retire read: other words in every case. (They
// all read the same three words once; since the out-of-order core has a
// data cache those were answered from it after the first case, no read
// was on the bus when the branch was found out, and the bug this test
// was written for, o_early_load_survives, passed it.)
        .balign 32
fresh:  .fill 8 * 170, 4, 0xbad0bad0
