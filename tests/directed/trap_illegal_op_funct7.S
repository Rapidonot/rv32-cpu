// EXPECT: TRAP
// OP with a funct7 that is neither 0 nor 0x20 (here MUL, absent before M4).
#include "directed.h"
TEST_BEGIN
        li a0, 3
        .word 0x02a50533        // mul a0, a0, a0
        FAIL_END
TEST_DATA
