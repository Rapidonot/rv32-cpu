// EXPECT: PASS
// A load outside RAM raises a load access fault.
#define EXPECT_CAUSE 5

#include "directed.h"
TEST_BEGIN
        li t0, 0x40000000
fault:  lw t1, 0(t0)
        FAIL_END
TEST_DATA
