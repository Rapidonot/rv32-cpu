// EXPECT: PASS
// Instructions renamed in the same cycle as a branch, behind it. The
// out-of-order core (rtl_ooo/) takes a group of up to four instructions
// a cycle, and since the twentieth run the group goes on behind a branch
// that is predicted not taken. When that branch is taken after all,
// everything behind it has to go, including what was renamed with it in
// one cycle: registers renamed, a store captured, a load made, a second
// branch or a jump or a call right behind it (which must wait for a
// prediction of its own), a divide begun.
//
// Every case is a forward branch (predicted not taken until the tables
// have learnt otherwise) that is taken one time in four, by a shift
// register's bits, 12 times over: with 0 to 3 instructions before it in
// the loop's body, so that it comes to stand in each slot of a group;
// with its operand known at once, or late (behind a divide: what is
// behind the branch has then been executed before the branch is); and
// with each of seven things behind it. The target uses what they would
// have changed. The retire trace is compared with the reference model's,
// so an instruction that retires and should not have, or a wrong value
// anywhere, fails. (For the pipeline it is one more test of branches.)
#include "directed.h"

// A 16-bit shift register with feedback, in s1.
.macro STEP
        srli t0, s1, 1
        andi t1, s1, 1
        neg  t1, t1
        li   t2, 0xb400
        and  t1, t1, t2
        xor  s1, t0, t1
.endm

// What stands behind the branch.
.macro F_ADDS
        addi s2, s2, 1
        addi s2, s2, 2
        addi s2, s2, 3
.endm
.macro F_STORE
        sw   s2, 0(s0)
        addi s2, s2, 5
        lw   t5, 0(s0)
        add  s2, s2, t5
.endm
.macro F_BRANCH                         // a second branch right behind, always taken
        beq  x0, x0, 2f
        addi s2, s2, 0x100
2:      addi s2, s2, 7
.endm
.macro F_BRANCH2                        // ... and one that goes as the shift register says
        andi t3, s1, 4
        beqz t3, 2f
        addi s2, s2, 0x200
        sb   s2, 5(s0)
2:      addi s2, s2, 9
.endm
.macro F_JUMP
        jal  t6, 2f
        addi s2, s2, 0x300
2:      sub  t6, t6, s5                 // where it was, from the case's start
        add  s2, s2, t6
.endm
.macro F_CALL
        jal  ra, leaf
        addi s2, s2, 3
.endm
.macro F_DIV
        div  t5, s2, a3
        add  s2, s2, t5
        sh   t5, 2(s0)
.endm

.macro CASE pad, late, body
        la   s5, 4f
4:      li   s6, 12
3:      STEP
        andi t0, s1, 3
        .if \late
        li   a2, 1000
        div  t4, a2, a3                 // 142, and late
        addi t4, t4, -142
        add  t0, t0, t4
        .endif
        .rept \pad
        addi s7, s7, 1
        .endr
        beqz t0, 1f                     // taken one time in four
        \body
        addi s2, s2, 0x11
1:      add  s4, s4, s2                 // what the instructions behind the branch change, used here
        lw   t5, 0(s0)
        add  s4, s4, t5
        lw   t5, 4(s0)
        add  s4, s4, t5
        addi s6, s6, -1
        bnez s6, 3b
.endm

.macro ALL body
        CASE 0, 0, \body
        CASE 1, 0, \body
        CASE 2, 0, \body
        CASE 3, 0, \body
        CASE 0, 1, \body
        CASE 1, 1, \body
        CASE 2, 1, \body
        CASE 3, 1, \body
.endm

TEST_BEGIN
        la   s0, wdata
        li   s1, 0xace1
        li   s2, 0
        li   s4, 0
        li   s7, 0
        li   a3, 7
        ALL  F_ADDS
        ALL  F_STORE
        ALL  F_BRANCH
        ALL  F_BRANCH2
        ALL  F_JUMP
        ALL  F_CALL
        ALL  F_DIV
        PASS_END
leaf:   addi s2, s2, 0x21
        ret
TEST_DATA
        .balign 4
wdata:  .word 0x01020304, 0x05060708, 0, 0
