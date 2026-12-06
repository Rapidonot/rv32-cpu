// EXPECT: PASS
// SYSTEM with funct3=4 is reserved.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
fault:  .word 0x34004073
        FAIL_END
TEST_DATA
