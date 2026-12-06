// EXPECT: PASS
// JALR with funct3 != 0 is reserved.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
        la t0, target
fault:  .word 0x000290e7        // jalr ra, 0(t0) with funct3=1
target: FAIL_END
TEST_DATA
