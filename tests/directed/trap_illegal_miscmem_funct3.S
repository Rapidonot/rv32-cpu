// EXPECT: TRAP
// MISC-MEM with funct3 other than FENCE / FENCE.I is reserved.
#include "directed.h"
TEST_BEGIN
        fence
        fence.i
        .word 0x0000200f
        FAIL_END
TEST_DATA
