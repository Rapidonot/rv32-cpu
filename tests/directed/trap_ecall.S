// EXPECT: TRAP
// ECALL is not implemented before M3: the core must stop on it.
#include "directed.h"
TEST_BEGIN
        nop
        ecall
        FAIL_END
TEST_DATA
