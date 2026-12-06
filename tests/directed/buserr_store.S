// EXPECT: BUSERR
// A store outside RAM is reported as a bus error by the testbench.
#include "directed.h"
TEST_BEGIN
        li t0, 0x80100000      // first byte after the 1 MiB RAM
        sb t0, 0(t0)
        FAIL_END
TEST_DATA
