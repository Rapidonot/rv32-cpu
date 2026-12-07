// EXPECT: PASS
// REQUIRES: SMODE=0
// SRET does not exist without supervisor mode.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
fault:  .word 0x10200073        // sret
        FAIL_END
TEST_DATA
