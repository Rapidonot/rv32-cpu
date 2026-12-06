// EXPECT: PASS
// LW from an address with addr%4 != 0 traps without writing rd.
#define EXPECT_CAUSE 4

#include "directed.h"
TEST_BEGIN
        la t0, data
        li t1, 0x55
fault:  lw t1, 1(t0)
        FAIL_END
TEST_DATA
