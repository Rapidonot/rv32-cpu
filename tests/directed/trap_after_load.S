// EXPECT: PASS
// A trap directly behind a load: the load still retires with its data.
#define EXPECT_CAUSE 11

#include "directed.h"
TEST_BEGIN
        la t1, data
        lw t0, 0(t1)
        lw t2, 4(t1)
fault:  ecall
        FAIL_END
TEST_DATA
