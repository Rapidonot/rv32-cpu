// EXPECT: TRAP
// BRANCH funct3=2 is reserved.
#include "directed.h"
TEST_BEGIN
        .word 0x00002463
        FAIL_END
TEST_DATA
