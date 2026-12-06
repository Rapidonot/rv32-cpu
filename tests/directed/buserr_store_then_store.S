// EXPECT: BUSERR
// The store right behind a faulting store must not reach the bus.
#include "directed.h"
TEST_BEGIN
        la t1, data
        li t0, 0x40000000
        sw t2, 0(t0)
        sw t0, 0(t1)
        sw t0, 4(t1)
        FAIL_END
TEST_DATA
