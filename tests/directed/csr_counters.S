// EXPECT: PASS
// minstret counts retired instructions exactly, does not count instructions
// that trap, and a write to it replaces that instruction's own increment.
// (mcycle is not checked for a value: the reference model has no cycles.)
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        csrr a0, minstret               // instructions retired before this one
        csrr a1, minstret
        addi a0, a0, 1
        bne a0, a1, bad                 // consecutive reads differ by one
        csrr a0, instret                // the read-only shadow
        nop
        nop
        csrr a1, minstret
        addi a0, a0, 3
        bne a0, a1, bad
        csrwi minstret, 5               // the next instruction reads 5
        csrr a1, minstret
        li a2, 5
        bne a1, a2, bad
        csrr a1, minstret
        li a2, 8                        // csrr, li, bne in between
        bne a1, a2, bad
        csrw minstret, x0
        ecall                           // traps: not counted (handler: 4 instructions)
        csrr a1, minstret
        li a2, 4
        bne a1, a2, bad
        li a0, -1                       // carry from the low into the high word
        csrw minstret, a0
        csrw minstreth, x0              // minstret = 0x0_ffffffff, no increment
        nop                             // -> 0x1_00000000
        csrr a1, minstreth
        li a2, 1
        bne a1, a2, bad
        csrr a1, instreth
        bne a1, a2, bad
        csrr a1, minstret
        li a2, 4                        // nop, csrr, li, bne... : compared by the trace too
        csrw mcycle, a0                 // writable; value not checked
        csrw mcycleh, a0
        csrr x0, cycle                  // readable
        csrr x0, cycleh
        PASS_END
bad:    FAIL_END
        .balign 4
trap_handler:
        csrr t5, mepc
        addi t5, t5, 4
        csrw mepc, t5
        mret
TEST_DATA
