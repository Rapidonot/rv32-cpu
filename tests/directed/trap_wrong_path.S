// EXPECT: PASS
// Illegal instructions and faulting accesses on the wrong path of a taken branch or jump do nothing.
#include "directed.h"
TEST_BEGIN
        la t1, data
        li t0, 0x40000000
        beq x0, x0, 1f
        .word 0x00000000
        sw t0, 0(t0)
1:      j 2f
        lw t0, 0(t0)
        .word 0xffffffff
2:      jal t2, 3f
        sw t1, 1(t1)
        ecall
3:      la t3, 4f
        jr t3
        sw t0, 0(t0)
        lw t2, 3(t1)
4:      PASS_END
TEST_DATA
