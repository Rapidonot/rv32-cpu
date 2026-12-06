// EXPECT: PASS
// EBREAK: cause 3, mepc at the EBREAK.
#define EXPECT_CAUSE 3

#include "directed.h"
TEST_BEGIN
fault:  ebreak
        FAIL_END
TEST_DATA
