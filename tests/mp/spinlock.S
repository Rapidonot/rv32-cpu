// A lock taken with AMOSWAP around a section that is not atomic: two words
// are read, compared, incremented and written back with plain loads and
// stores, 300 times by every hart. Inside the lock the two words must be
// equal and the lock must read as taken; at the end both are 300 * NHARTS.
#include "mp.h"
#define N 300
        MP_BEGIN
        la a0, lock
        la a5, pair
        li a1, N
        li a2, 1
again:  amoswap.w a3, a2, (a0)
        bnez a3, again              // taken by another: try again
        lw a3, 0(a5)
        lw a4, 4(a5)
        bne a3, a4, fail
        addi a3, a3, 1
        sw a3, 0(a5)
        lw a6, 0(a0)
        beqz a6, fail3              // somebody released our lock
        addi a4, a4, 1
        sw a4, 4(a5)
        amoswap.w a3, zero, (a0)    // release
        beqz a3, fail3
        addi a1, a1, -1
        bnez a1, again
        la a0, done
        amoadd.w zero, a2, (a0)
        bnez s0, idle
        li a3, NHARTS
1:      lw a1, 0(a0)
        bne a1, a3, 1b
        lw a3, 0(a5)
        lw a4, 4(a5)
        li a1, N * NHARTS
        bne a3, a1, fail2
        bne a4, a1, fail2
        MP_PASS
idle:   MP_IDLE
fail:   MP_FAIL(1)
fail2:  MP_FAIL(2)
fail3:  MP_FAIL(3)
        MP_DATA
lock:   .word 0
done:   .word 0
pair:   .word 0, 0
