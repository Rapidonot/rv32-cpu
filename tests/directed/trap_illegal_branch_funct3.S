// EXPECT: PASS
// BRANCH funct3=2 is reserved.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
fault:  .word 0x00002463
        FAIL_END
TEST_DATA
