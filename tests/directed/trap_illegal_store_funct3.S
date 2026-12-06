// EXPECT: PASS
// STORE funct3=3 (SD) does not exist in RV32.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
        la a0, data
fault:  .word 0x00a53023        // sd a0, 0(a0)
        FAIL_END
TEST_DATA
