// EXPECT: PASS
// SLLI with a non-zero upper immediate field is illegal in RV32.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
fault:  .word 0x02051513        // slli a0, a0, 32 (RV64 encoding)
        FAIL_END
TEST_DATA
