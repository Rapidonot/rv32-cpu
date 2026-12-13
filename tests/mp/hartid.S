// Every hart reads its own mhartid, below NHARTS and unlike the others':
// each sets its bit in a shared word with AMOOR (and must find it clear),
// and hart 0 waits until all the bits are there.
#include "mp.h"
        MP_BEGIN
        la a0, seen
        li a1, 1
        sll a1, a1, s0
        amoor.w a2, a1, (a0)
        and a2, a2, a1
        bnez a2, twice              // another hart had this number
        bnez s0, idle
        li a3, (1 << NHARTS) - 1
1:      lw a2, 0(a0)
        bne a2, a3, 1b
        MP_PASS
idle:   MP_IDLE
twice:  MP_FAIL(1)
        MP_DATA
seen:   .word 0
