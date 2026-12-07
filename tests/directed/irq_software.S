// EXPECT: PASS
// REQUIRES: SMODE=0
// Software interrupt: setting msip with MSIE and MIE on interrupts the very
// next instruction. The handler checks mcause, mepc, mtval, mip and the
// mstatus stacking, removes the request and returns.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0                        // times the handler ran
        li t0, 0x02000000               // msip
        li t1, 8
        csrw mie, t1                    // MSIE
        csrsi mstatus, 8                // MIE
        li t2, 1
        sw t2, 0(t0)                    // raise the request
after:  li t3, 1                        // <- interrupted here
        bne s0, t3, bad
        csrr t5, mstatus
        li t6, 0x1888                   // MPP=3, MPIE=1, MIE=1 again
        bne t5, t6, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        li t6, 0x80000003
        bne t5, t6, bad
        csrr t5, mepc
        la t6, after
        bne t5, t6, bad
        csrr t5, mtval
        bnez t5, bad
        csrr t5, mip
        li t6, 8                        // MSIP and nothing else
        bne t5, t6, bad
        csrr t5, mstatus
        li t6, 0x1880                   // MPP=3, MPIE=1, MIE=0
        bne t5, t6, bad
        sw x0, 0(t0)                    // remove the request
        csrr t5, mip
        bnez t5, bad
        addi s0, s0, 1
        mret
TEST_DATA
