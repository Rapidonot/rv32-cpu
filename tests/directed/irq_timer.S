// EXPECT: PASS
// Timer interrupt from the CLINT-style timer: mtime counts clock cycles and
// the request is mtime >= mtimecmp. The program arms the timer 300 cycles
// ahead and spins until the handler has run. How many times the loop runs
// depends on timing; the reference model follows the testbench's log. The
// testbench itself checks that the request was really there when the
// interrupt was taken.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0
        li s1, 0                        // loop count (not checked: it depends on timing)
        li a2, 0x02004000               // mtimecmp
        li a3, 0x0200bff8               // mtime
        sw x0, 0(a3)
        sw x0, 4(a3)                    // mtime = 0
        li t1, 300
        sw x0, 4(a2)
        sw t1, 0(a2)                    // mtimecmp = 300
        li t1, 0x80
        csrw mie, t1                    // MTIE
        csrsi mstatus, 8
loop:   addi s1, s1, 1
        beqz s0, loop
        li t3, 1
        bne s0, t3, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        li t6, 0x80000007
        bne t5, t6, bad
        li t6, -1
        sw t6, 0(a2)
        sw t6, 4(a2)                    // mtimecmp = never
        csrr t5, mip
        bnez t5, bad
        addi s0, s0, 1
        mret
TEST_DATA
