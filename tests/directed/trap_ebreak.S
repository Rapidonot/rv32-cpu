// EXPECT: TRAP
// EBREAK is not implemented before M3: the core must stop on it.
#include "directed.h"
TEST_BEGIN
        ebreak
        FAIL_END
TEST_DATA
