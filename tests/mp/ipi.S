// Inter-processor interrupts and the per-hart device registers. Every hart
// but 0 enables its software interrupt and waits; hart 0 writes 1 to each
// one's msip in turn and waits for its answer. The handler checks mcause
// and that its own msip reads 1 and nobody else's does, clears it, and
// counts. Hart 0, with interrupts enabled too, must never be interrupted:
// nobody writes its msip. Before that every hart writes its number into the
// upper word of its own mtimecmp (no timer interrupt is enabled) and hart 0
// checks them all at the end.
#define CUSTOM_HANDLER
#include "mp.h"
#define MSIP     0x02000000
#define MTIMECMP 0x02004000
        MP_BEGIN
        li a0, MTIMECMP
        slli t0, s0, 3
        add a0, a0, t0
        li t1, 0x7fff0000
        or t1, t1, s0
        sw t1, 4(a0)
        la a0, acks
        li t0, 8
        csrw mie, t0                // MSIE
        csrsi mstatus, 8            // MIE
        bnez s0, wait
        li s2, 1
next:   li t1, NHARTS
        bgeu s2, t1, check
        li a1, MSIP
        slli t0, s2, 2
        add a1, a1, t0
        li t1, 1
        sw t1, 0(a1)                // interrupt hart s2
1:      lw a2, 0(a0)
        bne a2, s2, 1b              // until it has answered
        lw a2, 0(a1)
        bnez a2, fail3              // and cleared its msip
        addi s2, s2, 1
        j next
check:  li s2, 0
2:      li t1, NHARTS
        bgeu s2, t1, 3f
        li a1, MTIMECMP
        slli t0, s2, 3
        add a1, a1, t0
        lw a2, 4(a1)
        li t1, 0x7fff0000
        or t1, t1, s2
        bne a2, t1, fail4
        lw a2, 0(a1)
        li t1, -1
        bne a2, t1, fail4           // the lower word is as reset left it
        addi s2, s2, 1
        j 2b
3:      MP_PASS
wait:   j wait

        .balign 4
trap_handler:
        beqz s0, fail               // hart 0 is never interrupted
        csrr t0, mcause
        li t1, 0x80000003
        bne t0, t1, fail2
        li a1, MSIP
        li s3, 0
4:      lw a2, 0(a1)                // msip of hart s3: 1 for this hart only
        xor a3, s3, s0
        seqz a3, a3
        bne a2, a3, fail5
        addi a1, a1, 4
        addi s3, s3, 1
        li t1, NHARTS
        bltu s3, t1, 4b
        li a1, MSIP
        slli t0, s0, 2
        add a1, a1, t0
        sw zero, 0(a1)
        li a2, 1
        amoadd.w zero, a2, (a0)
        mret
fail:   MP_FAIL(1)
fail2:  MP_FAIL(2)
fail3:  MP_FAIL(3)
fail4:  MP_FAIL(4)
fail5:  MP_FAIL(5)
        MP_DATA
acks:   .word 0
