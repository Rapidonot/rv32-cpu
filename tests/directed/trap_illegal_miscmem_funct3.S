// EXPECT: PASS
// MISC-MEM with funct3 other than FENCE / FENCE.I is reserved.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
        fence
        fence.i
fault:  .word 0x0000200f
        FAIL_END
TEST_DATA
