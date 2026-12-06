// EXPECT: PASS
// JALR to an odd address clears bit 0 and does not trap.
#include "directed.h"
TEST_BEGIN
        la t0, target
        jalr ra, 1(t0)
        FAIL_END
target: PASS_END
TEST_DATA
