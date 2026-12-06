// EXPECT: PASS
// FENCE.I must make stores visible to the instructions directly behind it,
// which a pipeline has already fetched by the time the store happens.
#include "directed.h"
TEST_BEGIN
        la t0, patch1
        la t1, new_insn
        lw t2, 0(t1)
        li a0, 0
        sw t2, 4(t0)            // patch the second instruction after fence.i
        sw t2, 0(t0)            // ... and, last, the one right behind it: its
                                // fetch is already under way during this store
        fence.i
patch1: addi a0, a0, 1          // becomes addi a0, a0, 0x10
        addi a0, a0, 1          // becomes addi a0, a0, 0x10
        addi a0, a0, 1          // stays
        li t3, 0x21
        bne a0, t3, bad
        PASS_END
bad:    FAIL_END
new_insn:
        addi a0, a0, 0x10
TEST_DATA
