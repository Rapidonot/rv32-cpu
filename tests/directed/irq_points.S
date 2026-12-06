// EXPECT: PASS
// An interrupt arriving on each kind of instruction: the interrupted
// instruction must have had no effect when the handler runs (a store has not
// written, a jump has not jumped) and must execute exactly once afterwards.
// An instruction that would raise an exception is interrupted first and
// raises its exception after the handler returns.
#define CUSTOM_HANDLER
#include "directed.h"

// Raise the software interrupt; the instruction that follows is interrupted.
#define RAISE   sw t2, 0(t0)
// The last interrupt must have been taken at `label`.
#define TAKEN_AT(label) la t3, label; bne s2, t3, bad

TEST_BEGIN
        li s0, 0                        // interrupts taken
        li s5, 0                        // exceptions taken
        li t0, 0x02000000               // msip
        li t2, 1
        la a0, data
        li a1, 0xabcd1234
        li t1, 8
        csrw mie, t1
        csrsi mstatus, 8

        RAISE
p1:     sw a1, 0(a0)                    // store
        TAKEN_AT(p1)
        li t3, 0x11223344               // the handler saw the old word
        bne s3, t3, bad
        lw t3, 0(a0)
        bne t3, a1, bad

        RAISE
p2:     sw a1, 6(a0)                    // store across a word boundary
        TAKEN_AT(p2)
        lw t3, 4(a0)
        li t4, 0x12347788
        bne t3, t4, bad
        lw t3, 8(a0)
        li t4, 0x99aaabcd
        bne t3, t4, bad

        RAISE
p3:     lw a2, 12(a0)                   // load
        TAKEN_AT(p3)
        li t3, 0xddeeff00
        bne a2, t3, bad

        RAISE
p4:     lw a2, 1(a0)                    // load across a word boundary, then its use
        addi a3, a2, 1
        TAKEN_AT(p4)
        li t3, 0x88abcd13
        bne a3, t3, bad

        RAISE
p5:     jal ra, p5t                     // jump
        j bad
p5t:    TAKEN_AT(p5)
        la t3, p5 + 4
        bne ra, t3, bad

        RAISE
p6:     beq x0, x0, p6t                 // taken branch
        j bad
p6t:    TAKEN_AT(p6)

        li a4, 5
        RAISE
p7:     addi a4, a4, 1                  // arithmetic: executes once, not twice
        TAKEN_AT(p7)
        li t3, 6
        bne a4, t3, bad

        RAISE
p8:     csrrw a5, mscratch, a1          // CSR instruction
        TAKEN_AT(p8)
        csrr t3, mscratch
        bne t3, a1, bad

        RAISE
p9:     ecall                           // interrupt first, then the exception
        TAKEN_AT(p9)
        li t3, 1
        bne s5, t3, bad

        RAISE
p10:    .word 0                         // the same with an illegal instruction
        TAKEN_AT(p10)
        li t3, 2
        bne s5, t3, bad

        li t3, 10
        bne s0, t3, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        bgez t5, h_exc
        li t6, 0x80000003
        bne t5, t6, bad
        csrr s2, mepc
        lw s3, 0(a0)
        sw x0, 0(t0)
        addi s0, s0, 1
        mret
h_exc:  csrr t6, mepc                   // the exception comes after the interrupt
        bne t6, s2, bad
        addi t6, t6, 4
        csrw mepc, t6
        addi s5, s5, 1
        mret
TEST_DATA
