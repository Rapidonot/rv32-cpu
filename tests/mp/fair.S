// No core waits for ever behind another. Hart 0 makes 1,024 stores one
// behind the other, a request in nearly every cycle; every other hart
// counts in a word of its own, a store every second instruction. When hart
// 0 is through, the last hart must have counted to 200 at least: with the
// bus going round it gets its share (a quarter of the cycles with four
// harts, several hundred stores); behind a core that is always served first
// it would get the few cycles hart 0 leaves.
#include "mp.h"
        MP_BEGIN
        la a0, counts
        slli t0, s0, 2
        add a0, a0, t0              // this hart's word
        la a2, ready
        li a1, 0
        beqz s0, hart0
        li t1, NHARTS - 1
        bne s0, t1, count
        li t1, 1
        sw t1, 0(a2)                // the last hart is about to count
count:
        .rept 16
        addi a1, a1, 1
        sw a1, 0(a0)
        .endr
        j count

hart0:  lw t1, 0(a2)
        beqz t1, hart0              // (with one hart: nobody to wait for)
        .if NHARTS == 1
        .else
        li a3, 32
1:
        .rept 32
        sw a3, 0(a0)
        .endr
        addi a3, a3, -1
        bnez a3, 1b
        la a0, counts
        lw a4, 4 * (NHARTS - 1)(a0)
        li t1, 200
        bltu a4, t1, fail
        .endif
        MP_PASS
fail:   MP_FAIL(1)
        MP_DATA
counts: .fill 8, 4, 0
        .if NHARTS == 1
ready:  .word 1
        .else
ready:  .word 0
        .endif
