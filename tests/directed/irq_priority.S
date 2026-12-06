// EXPECT: PASS
// All three requests are raised while interrupts are globally off. Turning
// MIE on must deliver them in the order external, software, timer, each one
// on the same instruction (the one after the CSR write), since each handler
// run removes only its own request.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0                        // causes seen, one hex digit each
        li s1, 0                        // handler runs with the wrong mepc
        li t0, 0x02000000               // msip
        li a1, 0x03000000               // extirq
        li a2, 0x02004000               // mtimecmp
        li t1, 0x888
        csrw mie, t1
        li t2, 1
        sw t2, 0(t0)
        sw x0, 0(a2)
        sw x0, 4(a2)                    // mtimecmp = 0: timer request on
        sw t2, 0(a1)
        csrr t5, mip
        bne t5, t1, bad                 // all three pending
        nop
        nop
        csrsi mstatus, 8
after:  li t3, 0xb37                    // <- interrupted three times
        bne s0, t3, bad
        bnez s1, bad
        csrr t5, mip
        bnez t5, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        bgez t5, bad                    // exceptions are not expected
        andi t5, t5, 15
        slli s0, s0, 4
        or s0, s0, t5
        csrr t6, mepc
        la t4, after
        beq t6, t4, 1f
        addi s1, s1, 1
1:      li t6, 11
        beq t5, t6, h_ext
        li t6, 3
        beq t5, t6, h_soft
        li t6, -1                       // timer
        sw t6, 0(a2)
        sw t6, 4(a2)
        mret
h_ext:  sw x0, 0(a1)
        mret
h_soft: sw x0, 0(t0)
        mret
TEST_DATA
