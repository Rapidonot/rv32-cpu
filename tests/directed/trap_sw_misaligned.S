// EXPECT: PASS
// SW to addr%4 == 2 traps and must not change memory.
#define EXPECT_CAUSE 6

#include "directed.h"
TEST_BEGIN
        la t0, data
fault:  sw t0, 2(t0)
        FAIL_END
TEST_DATA
