// EXPECT: PASS
// Multiply and divide with operands of every size class: the iterative
// multiplier and the divider take short cuts when a magnitude is below 2^8
// or 2^16 (rtl/rv32_muldiv.v), so this runs all eight M instructions on
// every pair from a list of values on both sides of those limits, of both
// signs, and zero. The results are checked through the retire trace against
// the reference model; the test itself only adds them up, so that every
// result is used.
#include "directed.h"
TEST_BEGIN
        la s0, values
        la s1, values_end
        li s4, 0                        // sum of all results
        mv s2, s0
outer:  lw a0, 0(s2)
        mv s3, s0
inner:  lw a1, 0(s3)
        mul    t0, a0, a1
        add s4, s4, t0
        mulh   t0, a0, a1
        add s4, s4, t0
        mulhsu t0, a0, a1
        add s4, s4, t0
        mulhu  t0, a0, a1
        add s4, s4, t0
        div    t0, a0, a1
        add s4, s4, t0
        divu   t0, a0, a1
        add s4, s4, t0
        rem    t0, a0, a1
        add s4, s4, t0
        remu   t0, a0, a1
        add s4, s4, t0
        addi s3, s3, 4
        bne s3, s1, inner
        addi s2, s2, 4
        bne s2, s1, outer
        la t1, sum
        sw s4, 0(t1)
        PASS_END
TEST_DATA
sum:    .word 0
values: .word 0, 1, 0xff, 0x100, 0x1ff, 0xffff, 0x10000, 0x12345, 0x7fffffff, 0x80000000, 0xffffffff, 0xffffff01, 0xffff0001, 0xffff0000, 0xfffeffff, 0xff000000
values_end:
