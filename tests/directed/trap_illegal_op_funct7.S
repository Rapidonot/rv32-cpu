// EXPECT: PASS
// OP with a funct7 that is neither 0, 1 (M extension) nor 0x20. Until M4
// this test used MUL itself, which is now a legal instruction.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
        li a0, 3
fault:  .word 0x04a50533        // like add a0, a0, a0 but funct7 = 2
        FAIL_END
TEST_DATA
