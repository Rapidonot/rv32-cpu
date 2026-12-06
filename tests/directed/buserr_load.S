// EXPECT: BUSERR
// A load outside RAM is reported as a bus error by the testbench.
#include "directed.h"
TEST_BEGIN
        li t0, 0x40000000
        lw t1, 0(t0)
        FAIL_END
TEST_DATA
