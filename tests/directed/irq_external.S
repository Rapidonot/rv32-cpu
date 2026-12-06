// EXPECT: PASS
// External interrupt: mcause 0x8000000b, mip.MEIP follows the request line.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0
        li t0, 0x03000000               // extirq (testbench device)
        li t1, 0x800
        csrw mie, t1                    // MEIE
        csrsi mstatus, 8
        li t2, 1
        sw t2, 0(t0)
after:  li t3, 1                        // <- interrupted here
        bne s0, t3, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        li t6, 0x8000000b
        bne t5, t6, bad
        csrr t5, mepc
        la t6, after
        bne t5, t6, bad
        csrr t5, mip
        li t6, 0x800
        bne t5, t6, bad
        sw x0, 0(t0)
        csrr t5, mip
        bnez t5, bad
        addi s0, s0, 1
        mret
TEST_DATA
