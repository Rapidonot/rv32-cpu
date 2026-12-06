// EXPECT: TRAP
// The all-zero word is an illegal instruction.
#include "directed.h"
TEST_BEGIN
        nop
        .word 0x00000000
        FAIL_END
TEST_DATA
