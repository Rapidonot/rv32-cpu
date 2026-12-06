// EXPECT: PASS
// Requests that are not enabled must not interrupt: neither with their mie
// bit clear (whatever mstatus.MIE is) nor with mstatus.MIE clear. mip shows
// them all the same, and cannot be written. Any trap fails this test.
#include "directed.h"
TEST_BEGIN
        li t0, 0x02000000               // msip
        li a1, 0x03000000               // extirq
        li a2, 0x02004000               // mtimecmp
        li t2, 1
        sw t2, 0(t0)
        sw t2, 0(a1)
        sw x0, 0(a2)
        sw x0, 4(a2)
        li t1, 0x888
        csrr t3, mip
        bne t3, t1, bad
        csrsi mstatus, 8                // MIE on, mie = 0
        nop
        nop
        nop
        wfi                             // nothing enabled: still completes
        nop
        csrci mstatus, 8                // MIE off, mie = all
        csrw mie, t1
        nop
        nop
        wfi
        nop
        csrw mip, x0                    // mip is read-only here
        csrr t3, mip
        bne t3, t1, bad
        li t4, 0x080                    // only MTIE, and drop the timer request:
        csrw mie, t4
        li t4, -1
        sw t4, 0(a2)
        sw t4, 4(a2)
        csrr t3, mip
        li t4, 0x808
        bne t3, t4, bad
        csrsi mstatus, 8                // software and external pending, not enabled
        nop
        nop
        nop
        sw x0, 0(t0)
        sw x0, 0(a1)
        csrw mie, t1                    // everything enabled, nothing pending
        csrr t3, mip
        bnez t3, bad
        nop
        nop
        PASS_END
bad:    FAIL_END
TEST_DATA
