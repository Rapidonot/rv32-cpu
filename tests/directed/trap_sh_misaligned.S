// EXPECT: PASS
// SH to an odd address traps and must not change memory.
#define EXPECT_CAUSE 6

#include "directed.h"
TEST_BEGIN
        la t0, data
        sh t0, 2(t0)
fault:  sh t0, 1(t0)
        FAIL_END
TEST_DATA
