// EXPECT: PASS
// Jumping outside RAM raises an instruction access fault at the target.
#define EXPECT_CAUSE 1
#define EXPECT_EPC 0x7ffffffc
#include "directed.h"
TEST_BEGIN
        li t0, 0x7ffffffc
        jr t0
        FAIL_END
TEST_DATA
