// EXPECT: PASS
// The testbench's device registers read back what was written, with byte
// strobes, and addresses next to them are still access faults. (mtime is
// left alone: it counts clock cycles and reads differently in the reference
// model.)
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0
        li a2, 0x02004000               // mtimecmp
        li t1, 0x11223344
        sw t1, 4(a2)
        sb t1, 5(a2)                    // byte 1 of the high word
        lw t3, 4(a2)
        li t4, 0x11224444
        bne t3, t4, bad
        lhu t3, 6(a2)
        li t4, 0x1122
        bne t3, t4, bad
        lw t3, 0(a2)
        li t4, -1                       // reset value of the low word
        bne t3, t4, bad
        li t0, 0x02000000               // msip: one bit
        li t1, 0xfffffffe
        sw t1, 0(t0)
        lw t3, 0(t0)
        bnez t3, bad
        lw t3, 4(t0)                    // nothing there: access fault
        sw t3, 8(a2)                    // nor here
        li t3, 2
        bne s0, t3, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        addi t6, s0, 0
        slli t6, t6, 1
        addi t6, t6, 5                  // 5 (load) first, then 7 (store)
        bne t5, t6, bad
        csrr t5, mepc
        addi t5, t5, 4
        csrw mepc, t5
        addi s0, s0, 1
        mret
TEST_DATA
