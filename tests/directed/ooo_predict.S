// EXPECT: PASS
// Jumps and branches that a predictor gets wrong in every way it can: a
// recursion deeper than any return stack, a function that returns to
// somewhere other than where it was called from, one return instruction
// reached from alternating call sites, two routines that call each other
// back and forth through both link registers (a return and a call in one
// instruction), an indirect jump whose target follows a pseudo-random
// sequence, and branches that follow a pattern, a pseudo-random bit, and
// each other. A wrong guess must cost time only: the retire trace is
// compared with the reference model's, so one instruction too many or a
// wrong value anywhere fails. (Written for the out-of-order core's
// predictor, rtl_ooo/ooo_bpred.v; for the pipeline it is one more test of
// jumps.)
#include "directed.h"

// s4: a 16-bit shift register with feedback, never zero. Uses t0 to t2.
.macro STEP
        srli t0, s4, 1
        andi t1, s4, 1
        neg  t1, t1
        li   t2, 0xb400
        and  t1, t1, t2
        xor  s4, t0, t1
.endm

TEST_BEGIN
        la   sp, stack_top
        li   s2, 0
        li   s4, 0xace1

        // 1. Forty calls deep, forty returns.
        li   a0, 40
        call rec
        add  s2, s2, a0

        // 2. A return to somewhere else.
        li   s3, 10
1:      call elsewhere
        j    bad
after:  addi s2, s2, 9
        addi s3, s3, -1
        bnez s3, 1b

        // 3. One return, two call sites in turn.
        li   s3, 50
2:      call leaf
        addi s2, s2, 1
        call leaf
        addi s2, s2, 3
        addi s3, s3, -1
        bnez s3, 2b

        // 4. Two routines handing control to each other: jalr ra, t0 one
        // way (return through t0, call through ra) and jalr t0, ra back.
        la   t0, co_b
        li   s3, 20
3:      addi s2, s2, 2
        jalr ra, t0
        addi s3, s3, -1
        bnez s3, 3b
        j    4f
co_b:   slli s2, s2, 1
        jalr t0, ra
        xori s2, s2, 0x2a
        jalr t0, ra
        addi s2, s2, -3
        jalr t0, ra
        j    co_b

        // 5. An indirect jump to one of four places, chosen by two
        // pseudo-random bits.
4:      li   s3, 200
        la   s5, table
5:      STEP
        andi t0, s4, 3
        slli t0, t0, 2
        add  t0, t0, s5
        lw   t0, 0(t0)
        jr   t0
t_a:    addi s2, s2, 5
        j    6f
t_b:    slli s2, s2, 1
        j    6f
t_c:    xori s2, s2, 0x55
        j    6f
t_d:    addi s2, s2, -7
6:      addi s3, s3, -1
        bnez s3, 5b

        // 6. Branches: a pseudo-random one, one taken three times in
        // four, one that depends on two bits the first has seen one of.
        li   s3, 300
7:      STEP
        andi t0, s4, 1
        beqz t0, 8f
        addi s2, s2, 11
8:      andi t0, s3, 3
        bnez t0, 9f
        add  s2, s2, s3
9:      andi t0, s4, 6
        beqz t0, 10f
        xor  s2, s2, s4
10:     addi s3, s3, -1
        bnez s3, 7b

        la   t0, result
        sw   s2, 0(t0)
        lw   t1, 0(t0)
        bne  t1, s2, bad
        PASS_END
bad:    FAIL_END

// a0 + (a0 - 1) + ... + 0, the slow way.
rec:    addi sp, sp, -8
        sw   ra, 4(sp)
        sw   a0, 0(sp)
        beqz a0, 1f
        addi a0, a0, -1
        call rec
        lw   t0, 0(sp)
        add  a0, a0, t0
1:      lw   ra, 4(sp)
        addi sp, sp, 8
        ret

elsewhere:
        la   ra, after
        ret

leaf:   addi s2, s2, 7
        ret

TEST_DATA
        .balign 4
table:  .word t_a, t_b, t_c, t_d
result: .word 0
        .space 512
stack_top:
