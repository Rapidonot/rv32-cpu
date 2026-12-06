// EXPECT: PASS
// ECALL from machine mode: cause 11, mepc at the ECALL.
#define EXPECT_CAUSE 11

#include "directed.h"
TEST_BEGIN
        nop
fault:  ecall
        FAIL_END
TEST_DATA
