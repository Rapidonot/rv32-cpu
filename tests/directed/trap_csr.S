// EXPECT: TRAP
// CSR instructions are not implemented before M3.
#include "directed.h"
TEST_BEGIN
        .word 0x34202573        // csrr a0, mcause
        FAIL_END
TEST_DATA
