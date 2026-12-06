// EXPECT: PASS
// The all-ones word is an illegal instruction.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
fault:  .word 0xffffffff
        FAIL_END
TEST_DATA
