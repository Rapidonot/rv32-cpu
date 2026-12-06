// EXPECT: PASS
// LHU from an odd address traps.
#define EXPECT_CAUSE 4

#include "directed.h"
TEST_BEGIN
        la t0, data
fault:  lhu t1, 1(t0)
        FAIL_END
TEST_DATA
