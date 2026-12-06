// EXPECT: PASS
// CSRRS with a non-zero rs1 field writes, even if the register holds 0.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
        li a1, 0
fault:  csrrs a0, cycle, a1
        FAIL_END
TEST_DATA
