// EXPECT: PASS
// REQUIRES: SMODE=0
// MRET that turns interrupts back on with a request pending: the interrupt
// is taken on the instruction MRET returns to, before it executes.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0
        li s1, 0
        li t0, 0x02000000               // msip
        li t1, 8
        csrw mie, t1
        li t2, 1
        sw t2, 0(t0)                    // pending, but MIE is off
        li t1, 0x80
        csrs mstatus, t1                // MPIE = 1
        la t1, target
        csrw mepc, t1
        mret
        j bad
target: addi s1, s1, 1                  // <- interrupted here, then executed once
        li t3, 1
        bne s0, t3, bad
        bne s1, t3, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        li t6, 0x80000003
        bne t5, t6, bad
        csrr t5, mepc
        la t6, target
        bne t5, t6, bad
        bnez s1, bad                    // target has not executed yet
        sw x0, 0(t0)
        addi s0, s0, 1
        mret
TEST_DATA
