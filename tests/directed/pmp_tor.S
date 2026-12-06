// EXPECT: PASS
// A locked TOR entry: the range runs from the previous pmpaddr up to, not
// including, its own. Entry 0's lower bound is address 0. An empty or
// inverted range matches nothing.
#define CUSTOM_HANDLER
#include "directed.h"

#define NO_FAULT            bnez s1, bad
#define FAULT(cause, areg)  li t4, cause; bne s1, t4, bad; bne s2, areg, bad; li s1, 0

TEST_BEGIN
        li s0, 0
        li s1, 0
        la a0, area
        addi a1, a0, 8
        addi a2, a0, 20

        // Entry 0, TOR, top = 0x100: covers 0x0-0xff, where there is no
        // memory anyway. Locked with all permissions: RAM is not touched.
        li t0, 0x40
        csrw pmpaddr0, t0
        // Entry 1: off, but its address is entry 2's lower bound: area+8.
        srli t0, a1, 2
        csrw pmpaddr1, t0
        // Entry 2, TOR up to area+20, read only.
        srli t0, a2, 2
        csrw pmpaddr2, t0
        li t0, 0x89008f                 // entry 2: L TOR R; entry 0: L TOR XWR
        csrw pmpcfg0, t0

        sw x0, 4(a0)                    // below the range
        NO_FAULT
        sw x0, 8(a0)                    // first word of the range
        FAULT(7, a1)
        lw t1, 8(a0)
        NO_FAULT
        sw x0, 16(a0)                   // last word of the range
        addi t5, a0, 16
        FAULT(7, t5)
        sw x0, 20(a0)                   // the top address itself is outside
        NO_FAULT

        // Entry 3, TOR from pmpaddr2 (area+20) to area+12: inverted, so it
        // matches nothing, though it is locked without permissions.
        addi t0, a0, 12
        srli t0, t0, 2
        csrw pmpaddr3, t0
        li t0, 0x88000000
        csrs pmpcfg0, t0
        lw t1, 12(a0)                   // decided by entry 2: readable
        NO_FAULT
        lw t1, 20(a0)
        sw t1, 24(a0)
        NO_FAULT

        li t3, 2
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
area:   .word 1, 2, 3, 4, 5, 6, 7, 8
