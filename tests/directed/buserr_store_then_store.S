// EXPECT: PASS
// The stores right behind a faulting store must not reach the bus.
#define EXPECT_CAUSE 7

#include "directed.h"
TEST_BEGIN
        la t1, data
        li t0, 0x40000000
fault:  sw t2, 0(t0)
        sw t0, 0(t1)
        sw t0, 4(t1)
        FAIL_END
TEST_DATA
