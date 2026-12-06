// EXPECT: TRAP
// SW to addr%4 == 2 traps and must not change memory.
#include "directed.h"
TEST_BEGIN
        la t0, data
        sw t0, 2(t0)
        FAIL_END
TEST_DATA
