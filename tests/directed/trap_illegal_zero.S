// EXPECT: PASS
// The all-zero word is an illegal instruction.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
        nop
fault:  .word 0x00000000
        FAIL_END
TEST_DATA
