// EXPECT: PASS
// A word of code that is on its way from memory when FENCE.I empties the
// instruction cache must not go into the cache when it arrives: it was
// read before the store that FENCE.I is there for.
//
// Each case: a store patches the instruction at x_<n>, a few words behind
// it in the same line of 32 bytes; FENCE.I; a jump to x_<n>. The
// out-of-order core's fetch unit asks memory for the whole line, one word
// behind the other, while the store is on its way to retirement. The
// line was loaded as data first, so the store goes through the store
// buffer and FENCE.I retires in the cycle after its write: with a memory
// that takes a few cycles (or a bus with wait states) the old word at
// x_<n>, asked for just before the write, arrives just after the cache
// was emptied. The fetch after FENCE.I reaches x_<n> by the jump, so its
// lookup starts there and a stale word in the cache is executed. The
// cases put x_<n> at each place from the fourth word of the line to the
// last, which moves its request cycle by cycle against the write; with
// every answer three cycles late it is the last case that meets it. (For
// the pipeline this is FENCE.I followed by a jump to patched code.)
#include "directed.h"

.macro CASE id, pos
        .balign 32
        la t0, x_\id
        lw t4, 0(t0)            // the line into the data cache
        .balign 32
        .rept 16                // (time for that)
        nop
        .endr
c_\id:  sw t2, 0(t0)
        fence.i
        j x_\id
        .rept \pos
        nop
        .endr
x_\id:  addi a0, a0, 1          // becomes addi a0, a0, 0x10
        j r_\id
        .balign 32
r_\id:
.endm

TEST_BEGIN
        la t1, new_insn
        lw t2, 0(t1)
        li a0, 0
        CASE 0, 0
        CASE 1, 1
        CASE 2, 2
        CASE 3, 3
        CASE 4, 4
        li t3, 0x50
        bne a0, t3, bad
        PASS_END
bad:    FAIL_END
new_insn:
        addi a0, a0, 0x10
TEST_DATA
