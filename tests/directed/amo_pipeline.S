// EXPECT: PASS
// The A extension inside the pipeline: results forwarded out of LR, SC and
// the AMOs and operands forwarded into them, rd equal to a source register,
// rd = x0, several in a row, the reservation rules this core implements
// (set by LR; cleared by every SC; SC succeeds only for the reserved word),
// and an AMO on a device register. (What each AMO computes is rv32ua's
// business; this is about the two bus requests and the waiting in EX.)
#include "directed.h"
TEST_BEGIN
        la a0, data                     // 0x11223344, 0x55667788, 0x99aabbcc, 0xddeeff00

        // AMO: rd gets the old value, memory the new one; both forwarded.
        li t0, 0x100
        amoadd.w t1, t0, (a0)           // operand forwarded from the li
        addi t2, t1, 1                  // old value forwarded: 0x11223345
        lw t3, 0(a0)                    // 0x11223444
        li t4, 0x11223345
        bne t2, t4, bad
        li t4, 0x11223444
        bne t3, t4, bad

        // Straight after one another, each using the one before.
        amoswap.w t1, t1, (a0)          // rd == rs2: writes 0x11223344, reads 0x11223444
        amoadd.w t2, t1, (a0)           // mem = 0x11223344 + 0x11223444
        amoxor.w t3, t2, (a0)           // mem ^= 0x11223344
        lw t5, 0(a0)
        li t4, 0x11223444
        bne t1, t4, bad
        li t4, 0x11223344
        bne t2, t4, bad
        li t4, 0x22446788
        bne t3, t4, bad
        li t4, 0x336654cc
        bne t5, t4, bad

        // rd == rs1: the address register is replaced by the old value.
        mv t0, a0
        li t1, -1
        amoand.w t0, t1, (t0)
        bne t0, t5, bad
        // rd = x0: the word is still updated.
        li t1, 0x0f
        amoor.w x0, t1, (a0)
        lw t0, 0(a0)
        li t4, 0x336654cf
        bne t0, t4, bad
        // Address and operand straight from loads (load-use).
        sw a0, 12(a0)
        lw t0, 12(a0)
        amomaxu.w t1, t0, (t0)          // max(0x336654cf, &data) = &data (0x8000....)
        lw t2, 0(a0)
        bne t2, a0, bad
        bne t1, t4, bad

        // LR/SC. The SC right behind the LR must see its reservation.
        lr.w t0, (a0)
        sc.w t1, t0, (a0)
        bnez t1, bad
        sc.w t1, t0, (a0)               // the reservation is used up
        li t4, 1
        bne t1, t4, bad
        addi t2, t1, 5                  // SC's result is forwarded like any other
        li t4, 6
        bne t2, t4, bad

        // SC for another word fails, writes nothing, and still clears the
        // reservation.
        lr.w t0, (a0)
        li t3, 0x1234
        addi a2, a0, 4
        sc.w t1, t3, (a2)
        beqz t1, bad
        lw t2, 4(a0)
        li t4, 0x55667788
        bne t2, t4, bad
        sc.w t1, t3, (a0)
        beqz t1, bad
        lw t2, 0(a0)
        bne t2, a0, bad

        // A reservation survives ordinary loads, stores and AMOs, also to
        // the reserved word. (Allowed, and what this core does.)
        lr.w t0, (a0)
        sw t3, 0(a0)
        amoadd.w t2, t3, (a0)
        lw t2, 8(a0)
        sc.w t1, t2, (a0)
        bnez t1, bad
        lw t0, 0(a0)
        li t4, 0x99aabbcc
        bne t0, t4, bad

        // rd of the SC equal to its address or data register.
        lr.w t0, (a0)
        mv t1, a0
        sc.w t1, t3, (t1)
        bnez t1, bad
        lr.w t0, (a0)
        li t2, 0x777
        sc.w t2, t2, (a0)
        bnez t2, bad
        lw t0, 0(a0)
        li t4, 0x777
        bne t0, t4, bad

        // An AMO on a device register: msip has one bit.
        li a1, 0x02000000
        li t0, 3
        amoswap.w t1, t0, (a1)
        bnez t1, bad
        amoswap.w t1, x0, (a1)
        li t4, 1
        bne t1, t4, bad
        lr.w t1, (a1)
        bnez t1, bad
        PASS_END
bad:    FAIL_END
TEST_DATA
