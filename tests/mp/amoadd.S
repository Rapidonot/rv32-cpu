// Every hart adds 1 to a shared counter 1,000 times with AMOADD; none of
// the additions may be lost. The values AMOADD returns to one hart must
// rise strictly.
#include "mp.h"
#define N 1000
        MP_BEGIN
        la a0, counter
        li a1, N
        li a2, 1
        li a4, -1
1:      amoadd.w a3, a2, (a0)
        bge a4, a3, fail            // not above the one before
        mv a4, a3
        addi a1, a1, -1
        bnez a1, 1b
        la a0, done
        amoadd.w zero, a2, (a0)
        bnez s0, idle
        li a3, NHARTS
1:      lw a1, 0(a0)
        bne a1, a3, 1b
        la a0, counter
        lw a1, 0(a0)
        li a3, N * NHARTS
        bne a1, a3, fail2
        MP_PASS
idle:   MP_IDLE
fail:   MP_FAIL(1)
fail2:  MP_FAIL(2)
        MP_DATA
counter: .word 0
done:   .word 0
