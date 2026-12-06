// EXPECT: PASS
// WFI is legal in machine mode and may complete at once; here it is a no-op.
#include "directed.h"
TEST_BEGIN
        li a0, 1
        wfi
        addi a0, a0, 1
        wfi
        li a1, 2
        bne a0, a1, bad
        PASS_END
bad:    FAIL_END
TEST_DATA
