// EXPECT: PASS
// REQUIRES: RVC=0
// JAL to an address that is not a multiple of 4 traps on the JAL (cause 0).
#define EXPECT_CAUSE 0

#include "directed.h"
TEST_BEGIN
        li ra, 0x55
fault:  .word 0x002000ef        // jal ra, .+2
        FAIL_END
TEST_DATA
