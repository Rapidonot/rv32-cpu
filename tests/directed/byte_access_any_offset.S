// EXPECT: PASS
// Byte accesses are legal at every offset; halves at offset 0 and 2.
#include "directed.h"
TEST_BEGIN
        la t0, data
        lb t1, 0(t0)
        lb t1, 1(t0)
        lbu t1, 2(t0)
        lbu t1, 3(t0)
        sb t1, 5(t0)
        sb t1, 7(t0)
        lh t2, 6(t0)
        sh t2, 10(t0)
        lw t3, 4(t0)
        lw t3, 8(t0)
        PASS_END
TEST_DATA
