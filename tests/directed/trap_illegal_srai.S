// EXPECT: TRAP
// Shift-right immediate with funct7 other than 0 / 0x20 is illegal.
#include "directed.h"
TEST_BEGIN
        .word 0x20055513
        FAIL_END
TEST_DATA
