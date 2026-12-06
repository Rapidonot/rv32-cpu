// EXPECT: TRAP
// The all-ones word is an illegal instruction.
#include "directed.h"
TEST_BEGIN
        .word 0xffffffff
        FAIL_END
TEST_DATA
