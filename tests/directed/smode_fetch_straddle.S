// EXPECT: PASS
// REQUIRES: RVC=1
// REQUIRES: SMODE=1
// An instruction that lies across two pages, executed in supervisor mode
// under Sv32. Its first half is in a page that can be executed; the page
// with its second half is, in turn, not mapped, mapped without X, mapped
// as a user page, and mapped properly. Each of the first three is an
// instruction page fault with mepc = the instruction and mtval = the start
// of the second page (mepc + 2), and nothing of the instruction executes.
#define CUSTOM_HANDLER
#include "directed.h"
#define VA 0x00400000                   /* root entry 1 */
TEST_BEGIN
        li t0, 0x7fffffff               // PMP: everything allowed below machine mode
        csrw pmpaddr0, t0
        li t0, 0x1f
        csrw pmpcfg0, t0

        la s5, l0                       // root[1] -> l0
        srli t0, s5, 12
        slli t0, t0, 10
        ori t0, t0, 0x01
        la t1, root
        sw t0, 4(t1)
        la t0, page_a                   // l0[0] = page_a: V R X A D, supervisor
        srli t0, t0, 12
        slli t0, t0, 10
        ori t0, t0, 0xcb
        sw t0, 0(s5)
        la t0, page_b                   // s6 = the entry for page_b, without flags
        srli t0, t0, 12
        slli s6, t0, 10

        la t0, root
        srli t0, t0, 12
        li t1, 0x80000000
        or t0, t0, t1
        csrw satp, t0
        sfence.vma

        li s0, 0                        // faults taken
        li a0, 0
        li t0, 0x1800                   // MPP = S
        csrc mstatus, t0
        li t0, 0x0800
        csrs mstatus, t0
        li t0, VA + 0xffc
        csrw mepc, t0
        mret
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        li t6, 9                        // the ECALL at the end, from supervisor mode
        beq t5, t6, done
        li t6, 12
        bne t5, t6, bad
        csrr t5, mepc
        li t6, VA + 0xffe
        bne t5, t6, bad
        csrr t5, mtval
        li t6, VA + 0x1000
        bne t5, t6, bad
        li t6, 1                        // the c.addi in front of it has executed, once
        bne a0, t6, bad
        addi s0, s0, 1
        li t6, 1
        beq s0, t6, 1f
        li t6, 2
        beq s0, t6, 2f
        li t6, 3
        beq s0, t6, 3f
        j bad
1:      ori t5, s6, 0xc3                // V R A D: no X
        j 4f
2:      ori t5, s6, 0xdb                // V R X U A D: a user page
        j 4f
3:      ori t5, s6, 0xcb                // V R X A D
4:      sw t5, 4(s5)
        sfence.vma
        mret                            // again
done:   li t6, 3
        bne s0, t6, bad
        li t6, 0x101                    // 1 from the c.addi, 0x100 from the instruction across the pages
        bne a0, t6, bad
        PASS_END
TEST_DATA
        .balign 4096
root:   .fill 1024, 4, 0
l0:     .fill 1024, 4, 0
page_a: .fill 1023, 4, 0x00000013       // nops
        .2byte 0x0505                   // 0xffc: c.addi a0, 1
        .2byte 0x0513                   // 0xffe: addi a0, a0, 0x100 (0x10050513), low half
page_b: .2byte 0x1005                   //        ... high half
        .2byte 0x0001                   // c.nop
        .4byte 0x00000073               // ecall
