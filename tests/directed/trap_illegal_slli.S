// EXPECT: TRAP
// SLLI with a non-zero upper immediate field is illegal in RV32.
#include "directed.h"
TEST_BEGIN
        .word 0x02051513        // slli a0, a0, 32 (RV64 encoding)
        FAIL_END
TEST_DATA
