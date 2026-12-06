// EXPECT: TRAP
// LH from an odd address traps.
#include "directed.h"
TEST_BEGIN
        la t0, data
        lh t1, 2(t0)
        lh t1, 3(t0)
        FAIL_END
TEST_DATA
