// EXPECT: PASS
// JAL with offsets that exercise every field of the J immediate: bit 11,
// bits 19:12 and the sign, forward and backward across most of the RAM.
#include "directed.h"
TEST_BEGIN
        li t0, 1
        jal ra, far1                    // +0x55800: bits 18,16,14,12,11
        FAIL_END
back1:  addi t0, t0, 0x10
        jal s0, far2                    // +0xab000 - ...: bits 19,17,15,13
        FAIL_END
back2:  addi t0, t0, 0x100
        li t1, 0x137
        bne t0, t1, bad
        PASS_END
bad:    FAIL_END

        .org 0x55800
far1:   addi t0, t0, 2
        jal a0, mid                     // short hop, bit 11 clear
        FAIL_END
mid:    addi t0, t0, 4
        jal a1, back1                   // large negative offset
        FAIL_END

        .org 0xaa800
far2:   addi t0, t0, 0x20
        jal a2, back2                   // larger negative offset
        FAIL_END
TEST_DATA
