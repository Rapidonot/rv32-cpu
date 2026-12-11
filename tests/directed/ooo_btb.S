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
// Case 4, the fetch unit several jumps ahead of the core, and wrong at
// the first of them. One JALR goes to d_b and d_a in turn; a branch
// before it, taken every other round, lets the predictor tell the rounds
// apart, so the core expects the right target and the buffer has the one
// of the round before. In a round to d_a the fetch unit goes to d_b by
// the buffer and from there, by the jump at d_b's end, to d_a after all,
// where enough straight code follows to stop it. A division in every
// round, waiting for the last round's, holds the core up meanwhile. When
// the JALR is renamed, the unit has followed two jumps: to d_b, then to
// d_a, where the JALR is expected to go. What it says of the first must
// be d_b (a unit that reports the newest target for the oldest jump says
// d_a, is believed, and d_b's code runs as if it were d_a's).
//
// (The jumps through a register use a6: through t0 or ra they would be
// taken for returns and predicted by the return stack.)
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
2:      la a6, a_mid
        jalr ra, a6
        addi s1, s1, -1
        bnez s1, 2b
        // (and the branch again, and its second half again)
        jal ra, a_br
        la a6, a_mid
        jalr ra, a6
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
5:      la a6, c_t0
        andi t2, s5, 1
        beqz t2, 6f
        la a6, c_t1
6:      jal ra, c_j
        srli s5, s5, 1
        addi s1, s1, -1
        bnez s1, 5b

        // ---- case 4
        li s1, 64
        li s6, 0
        li s10, 0
        li s7, 0x12345
        li s8, 1
        la a6, d_a
        la t2, d_b
        xor t2, t2, a6
d_loop: div s7, s7, s8
        andi t4, s1, 1
        beqz t4, 1f
        addi s10, s10, 3
1:      xor a6, a6, t2
        jr a6
d_tail: addi s1, s1, -1
        bnez s1, d_loop
        li t3, 32 * 65 + 32 * 1
        bne s6, t3, bad
        li t3, 64 * 20 + 32 * 3
        bne s10, t3, bad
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
c_j:    jr a6
        .balign 32
c_t0:   addi s4, s4, 1
        ret
        .balign 32
c_t1:   addi s4, s4, 32
        ret
        .balign 32
d_b:    addi s6, s6, 64
        j d_a
        .balign 32
d_a:    addi s6, s6, 1
        .rept 20
        addi s10, s10, 1
        .endr
        j d_tail
TEST_DATA
