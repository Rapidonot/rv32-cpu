// EXPECT: PASS
// LH from an odd address traps; from addr%4 == 2 it does not.
#define EXPECT_CAUSE 4

#include "directed.h"
TEST_BEGIN
        la t0, data
        lh t1, 2(t0)
fault:  lh t1, 3(t0)
        FAIL_END
TEST_DATA
