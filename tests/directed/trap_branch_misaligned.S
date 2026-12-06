// EXPECT: PASS
// REQUIRES: RVC=0
// A taken branch to a misaligned address traps on the branch.
#define EXPECT_CAUSE 0

#include "directed.h"
TEST_BEGIN
        li t0, 1
fault:  .word 0x00029163        // bne t0, x0, .+2
        FAIL_END
TEST_DATA
