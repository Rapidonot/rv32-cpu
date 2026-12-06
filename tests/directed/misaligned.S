// EXPECT: PASS
// Misaligned loads and stores work: every size at every byte offset,
// including those that cross a word boundary (two bus accesses).
// data: 44 33 22 11 88 77 66 55 cc bb aa 99 00 ff ee dd
// (expected values were worked out by hand from these bytes, not taken from
// the reference model)
#include "directed.h"
TEST_BEGIN
        la s0, data
        lh a0, 1(s0)
        li a1, 0x2233
        bne a0, a1, bad
        lhu a0, 3(s0)                   // crosses: 11 | 88
        li a1, 0x8811
        bne a0, a1, bad
        lh a0, 3(s0)                    // sign-extended
        li a1, 0xffff8811
        bne a0, a1, bad
        lw a0, 1(s0)                    // 33 22 11 | 88
        li a1, 0x88112233
        bne a0, a1, bad
        lw a0, 2(s0)
        li a1, 0x77881122
        bne a0, a1, bad
        lw a0, 3(s0)
        li a1, 0x66778811
        bne a0, a1, bad
        lw a0, 7(s0)                    // 55 | cc bb aa
        li a1, 0xaabbcc55
        bne a0, a1, bad
        lh a0, 7(s0)
        li a1, 0xffffcc55
        bne a0, a1, bad
        lw a0, 3(s0)                    // load-use straight into a store
        sw a0, 5(s0)                    // 11 88 77 66 -> bytes 5..8
        lw a1, 4(s0)
        li a2, 0x77881188
        bne a1, a2, bad
        lw a1, 8(s0)
        li a2, 0x99aabb66
        bne a1, a2, bad
        li a0, 0xa1b2c3d4
        sh a0, 11(s0)                   // d4 | c3 -> bytes 11, 12
        lw a1, 8(s0)
        li a2, 0xd4aabb66
        bne a1, a2, bad
        lw a1, 12(s0)
        li a2, 0xddeeffc3
        bne a1, a2, bad
        sw a0, 2(s0)                    // d4 c3 | b2 a1 -> bytes 2..5
        lw a1, 0(s0)
        li a2, 0xc3d43344
        bne a1, a2, bad
        lw a1, 4(s0)
        li a2, 0x7788a1b2
        bne a1, a2, bad
        sw a0, 1(s0)                    // back-to-back split stores
        sw a0, 6(s0)
        sh a0, 3(s0)
        lw a1, 0(s0)
        li a2, 0xd4c3d444
        bne a1, a2, bad
        lw a1, 4(s0)
        li a2, 0xc3d4a1c3
        bne a1, a2, bad
        lhu a1, 9(s0)                   // back-to-back split loads
        lw a2, 7(s0)
        lw a3, 9(s0)
        li a4, 0xaaa1
        bne a1, a4, bad
        li a4, 0xaaa1b2c3
        bne a2, a4, bad
        li a4, 0xc3d4aaa1
        bne a3, a4, bad
        PASS_END
bad:    FAIL_END
TEST_DATA
