// A plain store by another hart ends a reservation, whatever the
// interleaving: each hart but 0 reserves its own word with LR, says so,
// waits until hart 0 has stored into that word (a word store in the first
// round, a store to its third byte in the second) and then tries SC, which
// must fail and must not have written. A third round without a store by
// hart 0: SC must succeed. The hart's own stores in between (the flags) do
// not end its reservation.
#include "mp.h"
        MP_BEGIN
        la a0, words
        la a1, ready
        la a2, stored
        slli t0, s0, 2
        beqz s0, hart0
        add a0, a0, t0              // this hart's word, and its two flags
        add a1, a1, t0
        add a2, a2, t0
        li s1, 1                    // the round
round:  lr.w a3, (a0)
        sw s1, 0(a1)                // ready = round
1:      lw a4, 0(a2)
        bne a4, s1, 1b              // until stored = round
        li a5, 0x5c5c5c5c
        sc.w a6, a5, (a0)
        lw a7, 0(a0)
        li t1, 3
        beq s1, t1, third
        beqz a6, fail               // rounds 1 and 2: SC must fail ...
        beq a7, a5, fail2           // ... and not write
        addi s1, s1, 1
        j round
third:  bnez a6, fail3              // round 3: nobody stored, SC succeeds
        bne a7, a5, fail4
        li s1, 4
        sw s1, 0(a1)                // ready = 4: this hart is done
        MP_IDLE

hart0:  li s1, 1
h0round:
        li s2, 1                    // the other hart
h0hart: li t1, NHARTS
        bgeu s2, t1, h0next
        slli t0, s2, 2
        add a3, a1, t0
1:      lw a4, 0(a3)
        bne a4, s1, 1b              // until that hart is ready for this round
        add a3, a0, t0
        li t1, 1
        bne s1, t1, 2f
        li a4, 0x11111111
        sw a4, 0(a3)                // round 1: the word
        j 3f
2:      li t1, 2
        bne s1, t1, 3f
        li a4, 0x22
        sb a4, 2(a3)                // round 2: one byte of it
3:      add a3, a2, t0
        sw s1, 0(a3)                // stored = round (round 3: nothing was stored)
        addi s2, s2, 1
        j h0hart
h0next: addi s1, s1, 1
        li t1, 4
        bne s1, t1, h0round
        li s2, 1                    // wait for every hart to be done
4:      li t1, NHARTS
        bgeu s2, t1, 5f
        slli t0, s2, 2
        add a3, a1, t0
6:      lw a4, 0(a3)
        li t1, 4
        bne a4, t1, 6b
        addi s2, s2, 1
        j 4b
5:      MP_PASS
fail:   MP_FAIL(1)
fail2:  MP_FAIL(2)
fail3:  MP_FAIL(3)
fail4:  MP_FAIL(4)
        MP_DATA
words:  .fill 8, 4, 0
ready:  .fill 8, 4, 0
stored: .fill 8, 4, 0
