// EXPECT: PASS
// REQUIRES: RVC=0
// JALR to pc%4 == 2 traps on the JALR, without writing rd.
#define EXPECT_CAUSE 0

#include "directed.h"
TEST_BEGIN
        la t0, target
        li ra, 0x55
fault:  jalr ra, 2(t0)
target: FAIL_END
TEST_DATA
