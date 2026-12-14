// Peterson's lock between harts 0 and 1, with plain stores and loads and
// FENCE, around a section that is not atomic: a counter is read,
// incremented and written back 300 times by each of the two. The lock
// stores (flag[me] = 1, turn = other) and then loads (flag[other], turn),
// and it is a lock only if the stores are in memory before the loads are
// made: on a core with a store buffer that is what FENCE is for, and
// without it both harts can find the other's flag still 0. At the end
// the counter must be 600 (300 with one hart); inside the section the
// second word must equal the counter. Harts above 1 only say they are
// done.
#include "mp.h"
#define N 300
        MP_BEGIN
        la a0, flags
        la a5, pair
        la a7, turn
        li a2, 1
        li a6, 2
        bgeu s0, a6, finished       // harts 2 and up take no part
        li a1, N
        slli t0, s0, 2
        add t0, t0, a0              // my flag
        xori t1, s0, 1              // the other's number: what turn is set to
        slli t2, t1, 2
        add t2, t2, a0              // the other's flag
again:  sw a2, 0(t0)                // flag[me] = 1
        sw t1, 0(a7)                // turn = other
        fence rw, rw
wait:   lw a3, 0(t2)
        beqz a3, inside             // the other is not interested
        lw a4, 0(a7)
        beq a4, t1, wait            // ... and it is the other's turn
inside: lw a3, 0(a5)
        lw a4, 4(a5)
        bne a3, a4, fail
        addi a3, a3, 1
        sw a3, 0(a5)
        addi a4, a4, 1
        sw a4, 4(a5)
        sw zero, 0(t0)              // flag[me] = 0
        addi a1, a1, -1
        bnez a1, again
finished:
        la a0, done
        amoadd.w zero, a2, (a0)
        bnez s0, idle
        li a3, NHARTS
1:      lw a1, 0(a0)
        bne a1, a3, 1b
        lw a3, 0(a5)
        lw a4, 4(a5)
#if NHARTS > 1
        li a1, N * 2
#else
        li a1, N
#endif
        bne a3, a1, fail2
        bne a4, a1, fail2
        MP_PASS
idle:   MP_IDLE
fail:   MP_FAIL(1)
fail2:  MP_FAIL(2)
        MP_DATA
flags:  .word 0, 0
turn:   .word 0
done:   .word 0
pair:   .word 0, 0
