// EXPECT: PASS
// Interrupts and the A extension: an interrupt pending when an AMO, an LR or
// an SC reaches EX is taken first and the instruction runs once, afterwards;
// a reservation survives the interrupt (nothing but an SC clears it); and an
// AMO that itself raises the request (on msip) is not undone by it.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0                        // interrupts taken
        la a0, data
        li a1, 0x02000000               // msip
        li t5, 8
        csrw mie, t5
        csrsi mstatus, 8
        li t0, 5
        li t1, 1

        la s2, on_amo
        sw t1, 0(a1)
on_amo: amoadd.w t2, t0, (a0)           // <- interrupted, then executed once
        lw t3, 0(a0)
        li t4, 0x11223344
        bne t2, t4, bad
        li t4, 0x11223349
        bne t3, t4, bad
        li t4, 1
        bne s0, t4, bad

        la s2, on_lr
        sw t1, 0(a1)
on_lr:  lr.w t2, (a0)                   // <- interrupted
        la s2, on_sc
        sw t1, 0(a1)
on_sc:  sc.w t3, t0, (a0)               // <- interrupted; the reservation is still there
        bnez t3, bad
        lw t3, 0(a0)
        bne t3, t0, bad
        li t4, 3
        bne s0, t4, bad

        // The AMO sets msip itself: it completes, the interrupt is taken on
        // a later instruction, and the old value still arrives in rd.
        li s2, 0                        // any mepc
        li t2, 99
        amoswap.w t2, t1, (a1)
        nop
        nop
        nop
        bnez t2, bad
        li t4, 4
        bne s0, t4, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        bgez t5, bad
        csrr t5, mepc
        beqz s2, 1f
        bne t5, s2, bad
1:      sw x0, 0(a1)
        addi s0, s0, 1
        mret
TEST_DATA
