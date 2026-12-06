// EXPECT: PASS
// Vectored mtvec: an interrupt enters at base + 4 * cause, an exception at
// the base.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0                        // bit per entry reached
        la t0, trap_handler
        ori t0, t0, 1
        csrw mtvec, t0
        li t0, 0x02000000               // msip
        li a1, 0x03000000               // extirq
        li a2, 0x02004000               // mtimecmp
        li t1, 0x888
        csrw mie, t1
        csrsi mstatus, 8
        li t2, 1
        sw t2, 0(t0)                    // software
        nop
        sw x0, 0(a2)
        sw x0, 4(a2)                    // timer
        nop
        sw t2, 0(a1)                    // external
        nop
        ecall                           // exception
        li t3, 0xf
        bne s0, t3, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        j v_exc                         // 0: all exceptions
        j bad
        j bad
        j v_soft                        // 3
        j bad
        j bad
        j bad
        j v_timer                       // 7
        j bad
        j bad
        j bad
        j v_ext                         // 11
        j bad

v_exc:  csrr t5, mcause
        li t6, 11
        bne t5, t6, bad
        csrr t5, mepc
        addi t5, t5, 4
        csrw mepc, t5
        ori s0, s0, 1
        mret
v_soft: csrr t5, mcause
        li t6, 0x80000003
        bne t5, t6, bad
        sw x0, 0(t0)
        ori s0, s0, 2
        mret
v_timer:
        csrr t5, mcause
        li t6, 0x80000007
        bne t5, t6, bad
        li t6, -1
        sw t6, 0(a2)
        sw t6, 4(a2)
        ori s0, s0, 4
        mret
v_ext:  csrr t5, mcause
        li t6, 0x8000000b
        bne t5, t6, bad
        sw x0, 0(a1)
        ori s0, s0, 8
        mret
TEST_DATA
