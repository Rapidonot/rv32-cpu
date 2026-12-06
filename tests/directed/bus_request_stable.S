// EXPECT: PASS
// A data-bus request that is offered and not accepted must be offered again
// unchanged (docs/ARCHITECTURE.md, bus protocol, rule 5), write data
// included, also when the request is a read. A load has no rs2, but the
// bits of its immediate that lie where rs2 would be name a register all the
// same; if that register is being written by the load in front, its
// forwarded value arrives one cycle later, and whatever is derived from it
// must not reach the bus. Here: lw t0 (x5), then a load with offset 5..7,
// 37 or 0x145 (bits 24:20 of the instruction = 5), with t0 getting a new
// value every time. Only shows with bus wait states ('make stall'): the
// testbench then refuses requests one cycle in four and checks the rule.
// Found by 'make random-long' (seed 4981 with wait states), 2026-12-06.
#include "directed.h"
TEST_BEGIN
        la a0, data
        li a1, 64
        li a3, 0
loop:   lw t0, 0(a0)
        lbu t1, 5(a0)
        lw t0, 4(a0)
        lhu t2, 5(a0)
        lw t0, 8(a0)
        lw t3, 5(a0)                    // misaligned: two requests
        lw t0, 12(a0)
        lb t4, 37(a0)
        lw t0, 0(a0)
        lbu t5, 0x145(a0)
        // The same behind an AMO and an LR, which also deliver read data.
        amoor.w t0, x0, (a0)
        lbu t6, 6(a0)
        lr.w t0, (a0)
        lhu a2, 7(a0)
        add a3, a3, t1
        add a3, a3, t2
        add a3, a3, t3
        add a3, a3, t4
        add a3, a3, t5
        add a3, a3, t6
        add a3, a3, a2
        addi a1, a1, -1
        bnez a1, loop
        // t1 = 0x77, t2 = 0x6677, t3 = 0xcc556677, t4 = 0x02, t5 = 0x5a,
        // t6 = 0x66, a2 = 0xcc55: 64 times their sum, modulo 2^32.
        li t0, 0x15a69f00
        bne a3, t0, bad
        PASS_END
bad:    FAIL_END
TEST_DATA
        .fill 6, 4, 0x04030201          // data + 16 (TEST_DATA has the first four words)
        .fill 80, 4, 0x5a5a5a5a
