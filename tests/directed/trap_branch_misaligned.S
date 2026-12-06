// EXPECT: TRAP
// A taken branch to a misaligned address traps on the branch.
#include "directed.h"
TEST_BEGIN
        li t0, 1
        .word 0x00029163        // bne t0, x0, .+2
        FAIL_END
TEST_DATA
