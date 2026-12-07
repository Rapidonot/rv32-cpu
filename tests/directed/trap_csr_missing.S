// EXPECT: PASS
// REQUIRES: SMODE=0
// Access to a CSR that does not exist (satp: there is no supervisor mode).
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
fault:  csrr a0, satp
        FAIL_END
TEST_DATA
