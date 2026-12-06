// EXPECT: PASS
// Writing a read-only CSR is illegal; reading it, or CSRRS with x0, is not.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
        csrr a0, mvendorid
        csrrs a0, mhartid, x0
        csrrci a0, marchid, 0
fault:  csrrw a0, mimpid, a0
        FAIL_END
TEST_DATA
