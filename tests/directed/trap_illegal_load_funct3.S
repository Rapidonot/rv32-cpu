// EXPECT: TRAP
// LOAD funct3=3 (LD) and 6 (LWU) do not exist in RV32.
#include "directed.h"
TEST_BEGIN
        la a0, data
        .word 0x00053503        // ld a0, 0(a0)
        FAIL_END
TEST_DATA
