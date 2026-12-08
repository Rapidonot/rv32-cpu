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
.macro CASE j, k, first:vararg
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
        add  t3, t3, s0
        mv   t1, t0
        .rept \j
        addi t1, t1, 1
        .endr
        bnez t1, 1f                     // taken; never seen before
        lw   t2, 0(t3)                  // never retires
        lw   t4, 4(t3)
        lw   t2, 8(t3)
        j    bad
1:      \first
        add  s2, s2, t2
        add  s2, s2, t4
        slli s2, s2, 1
.endm

.macro ALL first:vararg
        CASE 0, 0, \first
        CASE 1, 0, \first
        CASE 2, 0, \first
        CASE 3, 0, \first
        CASE 4, 0, \first
        CASE 5, 0, \first
        CASE 6, 0, \first
        CASE 0, 1, \first
        CASE 1, 1, \first
        CASE 2, 1, \first
        CASE 3, 1, \first
        CASE 4, 1, \first
        CASE 5, 1, \first
        CASE 6, 1, \first
        CASE 0, 2, \first
        CASE 1, 2, \first
        CASE 2, 2, \first
        CASE 3, 2, \first
        CASE 4, 2, \first
        CASE 5, 2, \first
        CASE 6, 2, \first
        CASE 0, 3, \first
        CASE 1, 3, \first
        CASE 2, 3, \first
        CASE 3, 3, \first
        CASE 4, 3, \first
        CASE 5, 3, \first
        CASE 6, 3, \first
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
        li   s2, 0
        ALL  div  t2, a2, a3
        ALL  lw   t2, 32(s0)
        ALL  divu t4, a3, t0
        ALL  lhu  t4, 38(s0)
        ALL  STLD
        ALL  DIVADD
        PASS_END
bad:    FAIL_END
TEST_DATA
        .balign 4
wdata:  .word 0xbad00001, 0xbad00002, 0xbad00003, 0xbad00004
        .word 0xbad00005, 0xbad00006, 0xbad00007, 0xbad00008
        .word 0x600d0001, 0x600d0002, 0x600d0003, 0x600d0004
        .word 0, 0, 0, 0
