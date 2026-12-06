// EXPECT: BUSERR
// Jumping outside RAM is reported as a fetch bus error.
#include "directed.h"
TEST_BEGIN
        li t0, 0x7ffffffc
        jr t0
        FAIL_END
TEST_DATA
