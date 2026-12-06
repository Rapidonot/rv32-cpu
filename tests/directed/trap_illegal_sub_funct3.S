// EXPECT: PASS
// funct7=0x20 is only legal for SUB and SRA; here with funct3=XOR.
#define EXPECT_CAUSE 2

#include "directed.h"
TEST_BEGIN
fault:  .word 0x40a54533
        FAIL_END
TEST_DATA
