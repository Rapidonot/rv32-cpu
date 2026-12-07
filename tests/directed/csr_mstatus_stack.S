// EXPECT: PASS
// REQUIRES: SMODE=0
// Trap entry copies MIE to MPIE and clears MIE; MRET copies MPIE back to MIE
// and sets MPIE. mip has no sources yet, so MIE=1 cannot cause an interrupt.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        csrsi mstatus, 8                // MIE = 1
        csrr a0, mstatus
        li a1, 0x1808
        bne a0, a1, bad
        ecall                           // handler copies mstatus to s2
        li a1, 0x1880                   // inside: MIE = 0, MPIE = 1
        bne s2, a1, bad
        csrr a0, mstatus                // after MRET: MIE = 1, MPIE = 1
        li a1, 0x1888
        bne a0, a1, bad
        csrci mstatus, 8                // MIE = 0, MPIE still 1
        ecall
        li a1, 0x1800                   // inside: MIE = 0, MPIE = 0
        bne s2, a1, bad
        csrr a0, mstatus                // after MRET: MIE = 0, MPIE = 1
        li a1, 0x1880
        bne a0, a1, bad
        PASS_END
bad:    FAIL_END
        .balign 4
trap_handler:
        csrr s2, mstatus
        csrr t5, mepc
        addi t5, t5, 4
        csrw mepc, t5
        mret
TEST_DATA
