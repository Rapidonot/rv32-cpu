// EXPECT: PASS
// REQUIRES: RVC=1
// The out-of-order core's branch target buffer is only a hint: where its
// fetch unit goes by it, the core must still check (docs/OOO.md, "The
// branch target buffer"). The buffer remembers, for a word of code, in
// which half an instruction ends behind which the fetch goes elsewhere.
// Here the same bytes are run from two alignments, so that what it learnt
// is wrong for the other one. (For the pipeline and the reference model
// this is ordinary code.)
//
// Case 1, an instruction cut in two. a_br is a branch of four bytes,
// always taken, run until the buffer follows it. Its second half, with
// the two bytes behind it, is "addi a0, a0, 1" (a_mid). Run from a_mid,
// the buffer says the fetch goes elsewhere behind the parcel at a_mid,
// which now is the first half of an instruction: its second half must be
// fetched all the same.
//
// Case 2, a jump that is no jump. b_mid is "c.j b_tgt", run until the
// buffer follows it. With the two bytes before it, it is the second half
// of "lui t3, ..." (b_w). Run from b_w, the fetch has gone to b_tgt behind
// an instruction that does not jump.
//
// Case 3, a jump that goes elsewhere this time: one JALR with two targets
// by a pattern.
//
// Case 4, the same with the two targets strictly in turn, in a loop with
// exactly three jumps the buffer follows and nothing else: the buffer has
// the target of the time before, the predictor has the right one, and
// what the fetch unit says of where it went must be the first of the two
// (a unit that reports the target of an older jump it followed, here the
// one of two rounds ago, says the right one and brings the wrong code).
// A division in each round, waiting for the last round's, holds the core
// up so that the fetch unit is several jumps ahead of it.
#include "directed.h"

TEST_BEGIN
        li a0, 0
        li s0, 0
        li s2, 0
        li s3, 0
        li s4, 0
        li t1, 5
        li a7, 5
        // ---- case 1
        li s1, 6
1:      jal ra, a_br
        addi s1, s1, -1
        bnez s1, 1b
        li s1, 3
2:      la t0, a_mid
        jalr ra, t0
        addi s1, s1, -1
        bnez s1, 2b
        // (and the branch again, and its second half again)
        jal ra, a_br
        la t0, a_mid
        jalr ra, t0
        // ---- case 2
        li s1, 6
3:      jal ra, b_mid
        addi s1, s1, -1
        bnez s1, 3b
        li s1, 3
4:      jal ra, b_w
        addi s1, s1, -1
        bnez s1, 4b
        jal ra, b_mid
        jal ra, b_w
        // ---- case 3
        li s1, 24
        li s5, 0x5a3c96
5:      la t0, c_t0
        andi t2, s5, 1
        beqz t2, 6f
        la t0, c_t1
6:      jal ra, c_j
        srli s5, s5, 1
        addi s1, s1, -1
        bnez s1, 5b

        // ---- case 4
        li s1, 48
        li s6, 0
        li s7, 0x12345
        li s8, 1
        la t0, d_t0
        la t2, d_t1
        xor t2, t2, t0
d_loop: div s7, s7, s8          // (slow, and each waits for the one before: the
                                // buffer behind the fetch unit fills, with
                                // several jumps it followed)
        xor t0, t0, t2
        jr t0
d_mid:  addi s1, s1, -1
        bnez s1, d_loop
        li t3, 24 * 1 + 24 * 64
        bne s6, t3, bad
        li t3, 0x12345
        bne s7, t3, bad

        li t3, 4
        bne a0, t3, bad
        li t3, 7 + 4 * 16
        bne s0, t3, bad
        li t3, 7
        bne s2, t3, bad
        li t3, 4
        bne s3, t3, bad
        li t3, 12 * 1 + 12 * 32
        bne s4, t3, bad
        PASS_END
bad:    FAIL_END

        .balign 64
        .option push
        .option norvc
a_br:   beq t1, a7, a_tgt       // 0x05130463 with a_tgt 64 bytes on: its upper half is the lower half of addi a0, a0, 1
        .option pop
        .half 0x0015            // ... and this the upper half
        .option push
        .option rvc
        c.j a_after
        .option pop
        .balign 64
a_tgt:  addi s0, s0, 1
        ret
a_after:
        addi s0, s0, 16
        ret
        .equ a_mid, a_br + 2

        .balign 64
b_w:    .half 0x0e37            // the lower half of lui t3, ...
        .option push
        .option rvc
b_mid:  c.j b_tgt
        .option pop
        addi s3, s3, 1
        ret
        .balign 32
b_tgt:  addi s2, s2, 1
        ret

        .balign 32
c_j:    jr t0
        .balign 32
c_t0:   addi s4, s4, 1
        ret
        .balign 32
c_t1:   addi s4, s4, 32
        ret
        .balign 32
d_t0:   addi s6, s6, 1
        j d_mid
        .balign 32
d_t1:   addi s6, s6, 64
        j d_mid
TEST_DATA
