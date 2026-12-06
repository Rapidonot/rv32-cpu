// EXPECT: PASS
// Shift-right immediate with funct7 other than 0 / 0x20 is illegal.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
fault:  .word 0x20055513
        FAIL_END
TEST_DATA
