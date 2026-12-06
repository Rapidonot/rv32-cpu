// EXPECT: TRAP
// JAL to an address that is not a multiple of 4 must trap on the JAL.
#include "directed.h"
TEST_BEGIN
        li ra, 0x55
        .word 0x002000ef        // jal ra, .+2
        FAIL_END
TEST_DATA
