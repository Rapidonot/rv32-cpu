// Every hart adds 1 to a shared counter 500 times with LR/SC, trying again
// when SC fails. If another hart's store between the LR and the SC did not
// end the reservation, an addition would be lost.
#include "mp.h"
#define N 500
        MP_BEGIN
        la a0, counter
        li a1, N
1:      lr.w a3, (a0)
        addi a3, a3, 1
        sc.w a4, a3, (a0)
        bnez a4, 1b
        addi a1, a1, -1
        bnez a1, 1b
        la a0, done
        li a2, 1
        amoadd.w zero, a2, (a0)
        bnez s0, idle
        li a3, NHARTS
1:      lw a1, 0(a0)
        bne a1, a3, 1b
        la a0, counter
        lw a1, 0(a0)
        li a3, N * NHARTS
        bne a1, a3, fail
        MP_PASS
idle:   MP_IDLE
fail:   MP_FAIL(1)
        MP_DATA
counter: .word 0
done:   .word 0
