// No core waits for ever while others pass the bus lock between them
// (rtl_mp/mp_bus.v's header has the fault this is the test of). Hart 1
// makes 256 plain stores. Every hart from 2 on tries without end to take a
// software lock that is never free, an AMOSWAP in a loop, so with four
// harts the bus lock goes from one of them to the other with one cycle
// between, the only cycle in which a plain request is served. Hart 0 reads
// in a loop until hart 1 is through, and counts its reads: with the plain
// requests taking turns it makes about as many as hart 1 makes stores;
// when hart 0 was served in every such cycle hart 1 never finished (the
// run timed out).
#include "mp.h"
#define STORES 256
        MP_BEGIN
        la a0, done
        la a1, word
        la a2, held
        li a3, 1
        beqz s0, poll
        beq s0, a3, store
spin:   amoswap.w a4, a3, (a2)
        bnez a4, spin
        MP_FAIL(2)                  // nobody ever released it
store:  li a5, STORES
1:      sw a5, 0(a1)
        addi a5, a5, -1
        bnez a5, 1b
        sw a3, 0(a0)
        MP_IDLE
poll:   li a6, 0
1:      lw a4, 0(a0)
        addi a6, a6, 1
        beqz a4, 1b
        li t1, 4096
        bgeu a6, t1, fail
        MP_PASS
fail:   MP_FAIL(1)
        MP_DATA
        .if NHARTS == 1
done:   .word 1
        .else
done:   .word 0
        .endif
word:   .word 0
held:   .word 1
