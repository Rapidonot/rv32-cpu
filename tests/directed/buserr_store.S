// EXPECT: PASS
// A store outside RAM raises a store access fault.
#define EXPECT_CAUSE 7

#include "directed.h"
TEST_BEGIN
        li t0, 0x80100000      // first byte after the 1 MiB RAM
fault:  sb t0, 0(t0)
        FAIL_END
TEST_DATA
