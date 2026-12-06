// EXPECT: TRAP
// funct7=0x20 is only legal for SUB and SRA; here with funct3=XOR.
#include "directed.h"
TEST_BEGIN
        .word 0x40a54533
        FAIL_END
TEST_DATA
