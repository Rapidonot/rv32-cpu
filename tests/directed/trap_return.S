// EXPECT: PASS
// A handler that returns: several different exceptions in a row, each
// recorded (mcause, mepc, mtval) and resumed behind the faulting instruction.
// Registers written by trapping instructions must keep their old values.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        la s0, data
        li s1, 0                        // number of traps taken
        li a0, 0x111
f1:     .word 0x04a50533                // illegal (OP, funct7 = 2): mtval = the instruction
        la t0, f1
        bne s3, t0, bad                 // mepc
        li t0, 2
        bne s2, t0, bad                 // mcause
        li t0, 0x04a50533
        bne s4, t0, bad                 // mtval
        li t0, 0x111
        bne a0, t0, bad                 // rd untouched
        li t1, 0x40000000
f2:     lw a0, 5(t1)                    // load access fault: mtval = address
        li t0, 5
        bne s2, t0, bad
        addi t0, t1, 5
        bne s4, t0, bad
        li t0, 0x111
        bne a0, t0, bad
f3:     ebreak
        li t0, 3
        bne s2, t0, bad
        bnez s4, bad                    // mtval = 0
        li t1, 0x40000000
f4:     sw a0, 8(t1)                    // store access fault: mtval = address
        li t0, 7
        bne s2, t0, bad
        addi t1, t1, 8
        bne s4, t1, bad
        la t0, f4
        bne s3, t0, bad
        li t0, 4
        bne s1, t0, bad
        lw a0, 0(s0)                    // memory still intact
        li t0, 0x11223344
        bne a0, t0, bad
        PASS_END
bad:    FAIL_END
        .balign 4
trap_handler:
        addi s1, s1, 1
        csrr s2, mcause
        csrr s3, mepc
        csrr s4, mtval
        addi t5, s3, 4
        csrw mepc, t5
        mret
TEST_DATA
