// EXPECT: PASS
// PMP on instruction fetch: code in a locked region without X cannot be
// executed, whether it is reached by a jump or by running into it; it can
// still be read. The trap is an instruction access fault with mepc = mtval =
// the address of the instruction.
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        li s0, 0                        // faults taken
        la a1, blk
        la a2, blk2
        jal ra, blk                     // executable so far
        li t3, 7
        bne a0, t3, bad

        srli t0, a1, 2
        ori t0, t0, 1                   // NAPOT, 16 bytes
        csrw pmpaddr0, t0
        li t0, 0x99                     // L, NAPOT, R only
        csrw pmpcfg0, t0

        li a0, 0
        la s3, back1                    // where the handler resumes
        jal ra, blk                     // jump into the region
        j bad
back1:  bnez a0, bad                    // nothing in it ran
        bne s2, a1, bad                 // mepc = first instruction of the block
        lw t1, 0(a1)                    // still readable
        li t3, 0x00700513               // li a0, 7
        bne t1, t3, bad
        li t3, 1
        bne s0, t3, bad

        // Run into a refused region from the instruction before it.
        srli t0, a2, 2                  // NAPOT, 8 bytes
        csrw pmpaddr1, t0
        li t0, 0x9b00                   // L, NAPOT, W R
        csrs pmpcfg0, t0
        la s3, back2
        li a0, 0
        j pre
back2:  li t3, 1
        bne a0, t3, bad                 // `pre` ran, blk2 did not
        bne s2, a2, bad
        li t3, 2
        bne s0, t3, bad
        PASS_END
bad:    FAIL_END

        .balign 16
blk:    li a0, 7
        ret
        nop
        nop

        .balign 8
        nop
pre:    addi a0, a0, 1
blk2:   addi a0, a0, 16                 // 8-byte aligned: refused
        addi a0, a0, 32
        j bad

        .balign 4
trap_handler:
        csrr t5, mcause
        li t6, 1
        bne t5, t6, bad
        csrr s2, mepc
        csrr t5, mtval
        bne t5, s2, bad
        csrw mepc, s3
        addi s0, s0, 1
        mret
TEST_DATA
