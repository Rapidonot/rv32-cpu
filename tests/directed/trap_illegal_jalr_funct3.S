// EXPECT: TRAP
// JALR with funct3 != 0 is reserved.
#include "directed.h"
TEST_BEGIN
        la t0, target
        .word 0x000290e7        // jalr ra, 0(t0) with funct3=1
target: FAIL_END
TEST_DATA
