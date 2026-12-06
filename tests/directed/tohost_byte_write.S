// EXPECT: PASS
// A byte store of 1 to tohost counts; a zero byte in lane 0 does not end the run.
#include "directed.h"
TEST_BEGIN
        la t5, tohost
        li t0, 0x100
        sb t0, 0(t5)           // writes 0x00: not a result
        li t0, 1
        sb t0, 0(t5)
        j .
TEST_DATA
