// EXPECT: PASS
// Multiply and divide inside the pipeline: results forwarded to the next
// instruction, operands forwarded from the previous one and from a load,
// several in a row, a divide that is discarded because the instruction
// before it traps or writes a CSR, and one that is interrupted. (What the
// operations compute is rv32um's business; this is about waiting in EX.)
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0                        // exceptions
        li s1, 0                        // interrupts
        la a0, data

        li t0, 1000
        li t1, 7
        div t2, t0, t1                  // 142
        addi t3, t2, 1                  // result forwarded: 143
        rem t4, t0, t1                  // 6, operands still intact
        mul a1, t3, t4                  // 858, both operands forwarded
        mul a2, a1, a1                  // 736164
        divu a3, a2, t3                 // 5148
        li t5, 143
        bne t3, t5, bad
        li t5, 858
        bne a1, t5, bad
        li t5, 5148
        bne a3, t5, bad

        lw t0, 0(a0)                    // 0x11223344
        mulhu t1, t0, t0                // load-use into a multiply
        li t5, 0x01258f60
        bne t1, t5, bad
        lw t0, 4(a0)                    // 0x55667788
        divu t1, t0, t2                 // load-use into a divide: / 142
        li t5, 0x0099f606
        bne t1, t5, bad

        // A divide behind an instruction that traps is started (it is in EX
        // while the ECALL is in MEM) and must leave no trace.
        li t2, 55
        li t0, 100
        li t1, 5
        ecall
        div t2, t0, t1                  // runs once, after the handler returns
        li t5, 20
        bne t2, t5, bad
        li t2, 55
        csrw mscratch, t0               // a CSR write also discards what is behind it
        div t2, t0, t1
        mul t3, t2, t2
        li t5, 400
        bne t3, t5, bad
        li t5, 1
        bne s0, t5, bad

        // An interrupt on a divide: taken first, the divide runs afterwards.
        li t6, 0x02000000               // msip
        li t5, 8
        csrw mie, t5
        csrsi mstatus, 8
        li t2, 55
        li t5, 1
        sw t5, 0(t6)
here:   div t2, t0, t1                  // <- interrupted
        li t5, 20
        bne t2, t5, bad
        li t5, 1
        bne s1, t5, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        bltz t5, h_irq
        li t3, 11
        bne t5, t3, bad
        li t3, 55
        bne t2, t3, bad                 // the divide behind the ECALL did nothing
        li t3, 91                       // nor may it leave its result behind
        li t4, 7                        // for a different divide
        divu t3, t3, t4
        li t4, 13
        bne t3, t4, bad
        csrr t5, mepc
        addi t5, t5, 4
        csrw mepc, t5
        addi s0, s0, 1
        mret
h_irq:  li t3, 55
        bne t2, t3, bad                 // the divide has not run
        csrr t5, mepc
        la t3, here
        bne t5, t3, bad
        sw x0, 0(t6)
        addi s1, s1, 1
        mret
TEST_DATA
