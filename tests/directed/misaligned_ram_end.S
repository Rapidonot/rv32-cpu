// EXPECT: PASS
// Accesses that cross the end of RAM: the second bus access fails. mtval is
// the address of the first byte that could not be accessed. A store has
// already written its first half by then, which the spec allows.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0x80100000               // first address after the 1 MiB RAM
        li s1, 0                        // traps taken
        sw x0, -4(s0)
        li a0, 0x55
f1:     lw a0, -2(s0)                   // second half outside
        li t0, 5
        bne s2, t0, bad
        bne s4, s0, bad                 // mtval = 0x80100000
        la t0, f1
        bne s3, t0, bad
        li t0, 0x55
        bne a0, t0, bad                 // rd untouched
f2:     lhu a0, -1(s0)
        li t0, 5
        bne s2, t0, bad
        bne s4, s0, bad
        li a1, 0xa1b2c3d4
f3:     sw a1, -3(s0)                   // three bytes inside, one outside
        li t0, 7
        bne s2, t0, bad
        bne s4, s0, bad
        lw a2, -4(s0)                   // the first half was written
        li t0, 0xb2c3d400
        bne a2, t0, bad
        sw x0, -4(s0)
f4:     sh a1, -1(s0)                   // one byte inside, one outside
        li t0, 7
        bne s2, t0, bad
        bne s4, s0, bad
        lw a2, -4(s0)
        li t0, 0xd4000000
        bne a2, t0, bad
        li t1, 0x7ffffffd               // crossing into RAM from below: first half fails
f5:     lw a0, 0(t1)
        li t0, 5
        bne s2, t0, bad
        bne s4, t1, bad                 // mtval = the access address
        li t0, 5
        bne s1, t0, bad
        PASS_END
bad:    FAIL_END
        .balign 4
trap_handler:
        addi s1, s1, 1
        csrr s2, mcause
        csrr s3, mepc
        csrr s4, mtval
        addi t5, s3, 4
        csrw mepc, t5
        mret
TEST_DATA
