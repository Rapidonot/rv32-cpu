// EXPECT: PASS
// REQUIRES: RVC=0
// A core without the C extension: a word whose low half would be a
// compressed instruction is one illegal 32-bit instruction (mtval = all 32
// bits, the handler resumes four bytes on), misa does not show C, and mepc
// has no bit 1.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0
        li a1, 5
        li s5, 0x00010585
        .word 0x00010585                // c.addi a1, 1 ; c.nop
        li t4, 2
        bne s1, t4, bad
        bne s2, s5, bad
        li t4, 5
        bne a1, t4, bad
        li s5, 0x45814581
        .word 0x45814581                // c.li a1, 0 twice
        bne s2, s5, bad
        li t4, 5
        bne a1, t4, bad
        li t4, 2
        bne s0, t4, bad
        csrr t0, misa
        andi t0, t0, 4
        bnez t0, bad
        li t0, -1
        csrw mepc, t0
        csrr t0, mepc
        li t4, -4
        bne t0, t4, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr s1, mcause
        csrr s2, mtval
        csrr s3, mepc
        addi s3, s3, 4
        csrw mepc, s3
        addi s0, s0, 1
        mret
TEST_DATA
