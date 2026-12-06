// EXPECT: PASS
// A branch that is not taken never traps, whatever its target.
#include "directed.h"
TEST_BEGIN
        li t0, 1
        .word 0x00028163        // beq t0, x0, .+2
        .word 0x0002c163        // blt t0, x0, .+2
        PASS_END
TEST_DATA
