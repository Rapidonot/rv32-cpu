// EXPECT: PASS
// PMP on loads and stores. In machine mode only locked entries restrict;
// the lowest-numbered matching entry decides; an access across a word
// boundary is checked word by word (a store may write its first half and
// then fault on the second).
#define CUSTOM_HANDLER
#include "directed.h"

// The instruction just executed must not have trapped / must have trapped
// with this cause and this address in mtval (which is in a register).
#define NO_FAULT            bnez s1, bad
#define FAULT(cause, areg)  li t4, cause; bne s1, t4, bad; bne s2, areg, bad; li s1, 0

TEST_BEGIN
        li s0, 0                        // traps taken
        li s1, 0                        // last mcause (0: none since last check)
        la a0, area                     // 64 bytes, 64-byte aligned
        addi a1, a0, 4
        addi a2, a0, 8
        addi a3, a0, 16
        addi a4, a0, 28
        addi a5, a0, 32

        // Entry 0: the word at area+4, no permissions, but not locked:
        // machine mode ignores it.
        srli t0, a1, 2
        csrw pmpaddr0, t0
        li t0, 0x10                     // NA4
        csrw pmpcfg0, t0
        lw t1, 4(a0)
        NO_FAULT
        sw t1, 4(a0)
        NO_FAULT

        // Lock it read-only.
        li t0, 0x91                     // L, NA4, R
        csrw pmpcfg0, t0
        lw t1, 4(a0)
        NO_FAULT
        li t3, 0x55667788
        bne t1, t3, bad
        sw x0, 4(a0)
        FAULT(7, a1)
        lbu t1, 7(a0)                   // any byte of the word
        NO_FAULT
        sb x0, 7(a0)
        addi t5, a0, 7                  // mtval is the address of the access
        FAULT(7, t5)
        lw t1, 4(a0)                    // nothing was written
        bne t1, t3, bad
        lw t1, 0(a0)                    // the neighbours are free
        sw t1, 0(a0)
        lw t1, 8(a0)
        sw t1, 8(a0)
        NO_FAULT

        // Entry 1: NAPOT, the 8 bytes at area+8, locked with no permissions.
        srli t0, a2, 2
        csrw pmpaddr1, t0
        li t0, 0x9800                   // L, NAPOT
        csrs pmpcfg0, t0
        lw t1, 8(a0)
        FAULT(5, a2)
        sw t1, 12(a0)
        addi t5, a0, 12
        FAULT(7, t5)
        lhu t1, 14(a0)
        addi t5, a0, 14
        FAULT(5, t5)
        lw t1, 16(a0)                   // just past the region
        NO_FAULT

        // Across word boundaries.
        lw t1, 2(a0)                    // area+0 (free) and area+4 (readable)
        NO_FAULT
        li t3, 0x77881122
        bne t1, t3, bad
        li t1, 0xa1b2c3d4
        sw t1, 2(a0)                    // first half written, second half refused
        FAULT(7, a1)
        lw t1, 0(a0)
        li t3, 0xc3d43344
        bne t1, t3, bad
        lw t1, 6(a0)                    // area+4 (readable), area+8 (refused)
        FAULT(5, a2)
        lw t1, 14(a0)                   // first half refused: mtval is the access address
        addi t5, a0, 14
        FAULT(5, t5)

        // Entry 2: NAPOT, all 64 bytes, locked read/write. The entries
        // below it still decide for their words.
        srli t0, a0, 2
        ori t0, t0, 7
        csrw pmpaddr2, t0
        li t0, 0x9b0000                 // L, NAPOT, W, R
        csrs pmpcfg0, t0
        sw x0, 4(a0)
        FAULT(7, a1)
        lw t1, 8(a0)
        FAULT(5, a2)
        lw t1, 16(a0)
        sw t1, 16(a0)
        lw t1, 60(a0)
        sw t1, 60(a0)
        NO_FAULT
        lw t1, 64(a0)                   // outside every entry
        sw t1, 64(a0)
        NO_FAULT

        // Entry 3: TOR from pmpaddr2 to area+32, locked, no permissions.
        // pmpaddr2 holds a NAPOT pattern; as a lower bound it is just a
        // number, (area >> 2) + 7, so the range starts at area+28. Entry 2
        // is lower-numbered and covers that range too: entry 3 never decides.
        srli t0, a5, 2
        csrw pmpaddr3, t0
        li t0, 0x88000000               // L, TOR
        csrs pmpcfg0, t0
        lw t1, 28(a0)
        sw t1, 28(a0)
        NO_FAULT

        li t3, 10                       // faults in all
        bne s0, t3, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr s1, mcause
        csrr s2, mtval
        csrr t6, mepc
        addi t6, t6, 4
        csrw mepc, t6
        addi s0, s0, 1
        mret

TEST_DATA
        .balign 64
area:   .word 0x11223344, 0x55667788, 0x99aabbcc, 0xddeeff00
        .word 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
        .word 13, 14, 15, 16
