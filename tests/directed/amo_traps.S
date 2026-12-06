// EXPECT: PASS
// Exceptions of the A extension: a misaligned address (cause 4 for LR, 6 for
// SC and the AMOs, mtval = the address, checked before anything else), bus
// errors (5 for LR, 7 for an AMO even though it fails on its read), PMP
// (an AMO needs write permission and faults as a store without touching the
// word), and the encodings that are not instructions.
#define CUSTOM_HANDLER
#include "directed.h"

#define NO_FAULT            bnez s1, bad
#define FAULT(cause, areg)  li t4, cause; bne s1, t4, bad; bne s2, areg, bad; li s1, 0

TEST_BEGIN
        li s0, 0                        // traps taken
        li s1, 0                        // last mcause (0: none since last check)
        la a0, area                     // 64 bytes, 64-byte aligned
        li t3, 0x11223344

        // Misaligned, every offset.
        li t0, 0x5a
        li t1, 0x6b
        addi a1, a0, 1
        lr.w t1, (a1)
        FAULT(4, a1)
        amoadd.w t1, t0, (a1)
        FAULT(6, a1)
        addi a1, a0, 2
        amoswap.w t1, t0, (a1)
        FAULT(6, a1)
        sc.w t1, t0, (a1)               // no reservation: misaligned all the same
        FAULT(6, a1)
        addi a1, a0, 3
        amomin.w t1, t0, (a1)
        FAULT(6, a1)
        lr.w t1, (a1)
        FAULT(4, a1)
        li t4, 0x6b                     // rd was never written
        bne t1, t4, bad
        lw t2, 0(a0)                    // nor memory
        bne t2, t3, bad
        lw t2, 4(a0)
        li t4, 0x55667788
        bne t2, t4, bad
        // A misaligned address outside RAM is misaligned first.
        li a1, 0x40000002
        amoor.w t1, t0, (a1)
        FAULT(6, a1)

        // A misaligned LR makes no reservation.
        lr.w t2, (a0)                   // reserve area
        addi a1, a0, 1
        lr.w t2, (a1)
        FAULT(4, a1)
        sc.w t2, t3, (a0)               // the old reservation is intact
        bnez t2, bad

        // Bus errors.
        li a1, 0x40000000
        lr.w t1, (a1)
        FAULT(5, a1)
        amoadd.w t1, t0, (a1)
        FAULT(7, a1)
        sc.w t1, t0, (a1)               // no reservation: no access, no fault
        NO_FAULT
        li t4, 1
        bne t1, t4, bad
        // A failed LR makes no reservation and leaves an older one alone.
        lr.w t2, (a0)
        lr.w t2, (a1)
        FAULT(5, a1)
        sc.w t2, t3, (a0)
        bnez t2, bad

        // PMP: the word at area+8 read-only, the word at area+16 no access.
        addi a2, a0, 8
        addi a3, a0, 16
        srli t2, a2, 2
        csrw pmpaddr0, t2
        srli t2, a3, 2
        csrw pmpaddr1, t2
        li t2, 0x9091                   // entry 1: L NA4; entry 0: L NA4 R
        csrw pmpcfg0, t2
        li t1, 0x6b
        amoadd.w t1, t0, (a2)           // readable, but an AMO must write
        FAULT(7, a2)
        li t4, 0x6b
        bne t1, t4, bad
        lr.w t1, (a2)                   // LR only reads
        NO_FAULT
        li t4, 0x99aabbcc
        bne t1, t4, bad                 // ... so the AMO changed nothing
        sc.w t1, t0, (a2)               // with the reservation: refused
        FAULT(7, a2)
        // (SC trapped: it did not commit, so the reservation is still there.)
        sc.w t1, t0, (a0)               // for another word: fails, clears
        li t4, 1
        bne t1, t4, bad
        sc.w t1, t0, (a2)               // no reservation now: fails without a fault
        NO_FAULT
        bne t1, t4, bad
        lr.w t1, (a3)
        FAULT(5, a3)
        amoswap.w t1, t0, (a3)
        FAULT(7, a3)
        lw t1, 12(a0)                   // neighbours untouched
        li t4, 0xddeeff00
        bne t1, t4, bad

        // Not instructions (mtval = the word).
        li a1, 0x00a5352f               // amoadd.d: funct3 = 3
        .word 0x00a5352f
        FAULT(2, a1)
        li a1, 0x00a5052f               // funct3 = 0
        .word 0x00a5052f
        FAULT(2, a1)
        li a1, 0x1055252f               // lr.w with rs2 = x5
        .word 0x1055252f
        FAULT(2, a1)
        li a1, 0x28a5252f               // funct5 = 00101
        .word 0x28a5252f
        FAULT(2, a1)
        li a1, 0xf0a5252f               // funct5 = 11100 is AMOMAXU, 11110 is not
        .word 0xf0a5252f
        FAULT(2, a1)
        // aq and rl set: still legal.
        li t0, 1
        .word 0x0e55232f                // amoswap.w t1, t0, (a0) with aq and rl set
        NO_FAULT
        bne t1, t3, bad

        li t4, 20
        bne s0, t4, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr s1, mcause
        csrr s2, mtval
        csrr t5, mepc
        addi t5, t5, 4
        csrw mepc, t5
        addi s0, s0, 1
        mret
TEST_DATA
        .balign 64
area:   .word 0x11223344, 0x55667788, 0x99aabbcc, 0xddeeff00
        .word 0x01020304, 0x05060708, 0x090a0b0c, 0x0d0e0f00
        .fill 8, 4, 0
