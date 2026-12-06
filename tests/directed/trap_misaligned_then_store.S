// EXPECT: PASS
// Stores right behind a misaligned load must not reach the bus.
#define EXPECT_CAUSE 4

#include "directed.h"
TEST_BEGIN
        la t1, data
fault:  lw t0, 2(t1)
        sw t1, 0(t1)
        sw t1, 4(t1)
        FAIL_END
TEST_DATA
