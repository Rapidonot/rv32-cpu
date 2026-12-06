// EXPECT: PASS
// REQUIRES: RVC=1
// Fetch faults with 16-bit alignment. A 32-bit instruction whose second
// half cannot be fetched traps with mepc at the instruction and mtval at the
// half that failed (pc + 2); a compressed instruction in the last two bytes
// before such a place runs normally. Tried at the end of RAM (bus error) and
// at the start of a locked PMP region without execute permission.
#define CUSTOM_HANDLER
#include "directed.h"

#define FAULT(epc, tval)    li t4, 1; bne s1, t4, bad; bne s3, epc, bad; bne s2, tval, bad; li s1, 0

TEST_BEGIN
        li s0, 0
        li s1, 0

        // ---- the end of RAM (1 MiB at 0x80000000)
        li a0, 0x80100000
        addi a1, a0, -2
        addi a2, a0, -4
        // A 32-bit instruction, "addi a5, x0, 1", starting two bytes before
        // the end.
        li t0, 0x00010001               // c.nop, c.nop
        sw t0, -8(a0)
        li t0, 0x07930001               // c.nop; low half of addi a5, x0, 1 (0x00100793)
        sw t0, -4(a0)
        fence.i
        li a5, 0
        la s4, 1f
        jr a2                           // c.nop at end-4, then the half instruction
1:      FAULT(a1, a0)                   // mepc = end - 2, mtval = end
        bnez a5, bad

        // The same place holding a compressed instruction: it runs, and the
        // fetch after it fails at the end of RAM itself.
        li t0, 0x07850001               // c.nop; c.addi a5, 1
        sw t0, -4(a0)
        fence.i
        la s4, 2f
        jr a2
2:      FAULT(a0, a0)
        li t4, 1
        bne a5, t4, bad
        // Jumping straight to the last half word works as well.
        la s4, 3f
        jr a1
3:      FAULT(a0, a0)
        li t4, 2
        bne a5, t4, bad

        // ---- PMP: the word at `wall` may not be executed
        la a0, wall
        addi a1, a0, -2
        srli t0, a0, 2
        csrw pmpaddr0, t0
        li t0, 0x93                     // L, NA4, R W, no X
        csrw pmpcfg0, t0
        li a5, 0
        la s4, 4f
        j before1
4:      FAULT(a1, a0)                   // the 32-bit instruction ending behind the wall
        bnez a5, bad
        li t0, 0x07850001               // in front of the wall now: c.nop; c.addi a5, 1
        sw t0, -4(a0)
        fence.i
        la s4, 5f
        j before1
5:      FAULT(a0, a0)                   // the compressed one ran; the next fetch failed
        li t4, 1
        bne a5, t4, bad
        li t4, 5
        bne s0, t4, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr s1, mcause
        csrr s2, mtval
        csrr s3, mepc
        addi s0, s0, 1
        csrw mepc, s4
        mret

        // Code that runs into the wall. (PMP works in whole words.)
        .balign 8
        nop
before1:
        .2byte 0x0001                   // c.nop
        .2byte 0x0793                   // addi a5, x0, 1: second half is behind the wall
wall:   .2byte 0x0010
        .2byte 0x0001
        .balign 8
TEST_DATA
