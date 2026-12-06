// EXPECT: TRAP
// LHU from an odd address traps.
#include "directed.h"
TEST_BEGIN
        la t0, data
        lhu t1, 1(t0)
        FAIL_END
TEST_DATA
