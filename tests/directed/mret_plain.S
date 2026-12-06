// EXPECT: PASS
// REQUIRES: RVC=0
// MRET outside a handler simply jumps to mepc (bits 1:0 ignored), and the
// instructions behind it are not executed.
#include "directed.h"
TEST_BEGIN
        la t0, target
        addi t0, t0, 2                  // mepc[1] is not writable
        csrw mepc, t0
        li a0, 0
        mret
        addi a0, a0, 1                  // must be skipped
        addi a0, a0, 1
target: bnez a0, bad
        PASS_END
bad:    FAIL_END
TEST_DATA
