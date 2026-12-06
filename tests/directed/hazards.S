// EXPECT: PASS
// Forwarding and load-use cases written out by hand (the random tests also hit these).
#include "directed.h"
TEST_BEGIN
        la s0, data
        li t0, 5
        addi t1, t0, 1          // MEM -> EX forward (rs1)
        add t2, t1, t0          // MEM -> EX (rs1) and WB -> EX (rs2)
        add t3, t0, t2          // WB bypass (rs1), MEM -> EX (rs2)
        sw t3, 0(s0)            // store data forwarded from MEM
        lw t4, 0(s0)
        addi t5, t4, 1          // load-use: stall, then WB -> EX
        lw t4, 4(s0)
        sw t4, 8(s0)            // load-use into store data
        addi t6, x0, 12
        add  t6, t6, t6         // youngest writer of t6 must win
        add  t6, t6, t6
        add  a2, t6, t6         // MEM and WB both hold t6: take MEM
        la a0, 1f
        lw a1, 12(s0)           // load, then branch on it
        bne a1, x0, 1f
        FAIL_END
1:      la a0, data
        lw a0, 0(s0)            // overwrite a0 by a load ...
        beq a0, t3, 2f          // ... and compare it straight away
        FAIL_END
2:      addi a3, x0, 96
        bne a2, a3, 3f
        PASS_END
3:      FAIL_END
TEST_DATA
