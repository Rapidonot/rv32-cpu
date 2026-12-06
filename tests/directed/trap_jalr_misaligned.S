// EXPECT: TRAP
// JALR to pc%4 == 2 must trap on the JALR, without writing rd.
#include "directed.h"
TEST_BEGIN
        la t0, target
        li ra, 0x55
        jalr ra, 2(t0)
target: FAIL_END
TEST_DATA
