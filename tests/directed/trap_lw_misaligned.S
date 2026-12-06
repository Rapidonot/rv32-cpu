// EXPECT: TRAP
// LW from an address with addr%4 != 0 traps without writing rd.
#include "directed.h"
TEST_BEGIN
        la t0, data
        li t1, 0x55
        lw t1, 1(t0)
        FAIL_END
TEST_DATA
