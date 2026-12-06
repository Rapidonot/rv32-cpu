// EXPECT: FAIL
// The FAIL path itself: a non-1 value written to tohost reports FAIL.
#include "directed.h"
TEST_BEGIN
        FAIL_END
TEST_DATA
