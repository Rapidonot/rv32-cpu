// EXPECT: PASS
// Stores right behind an illegal instruction must not reach the bus.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
        la t1, data
fault:  .word 0x00000000
        sw t1, 0(t1)
        sw t1, 4(t1)
        sw t1, 8(t1)
        FAIL_END
TEST_DATA
