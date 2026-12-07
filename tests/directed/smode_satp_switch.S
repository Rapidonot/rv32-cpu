// EXPECT: PASS
// REQUIRES: SMODE=1
// A write to satp while the page-table walker is busy. Supervisor code runs
// to the end of a page and its last instruction there switches satp to
// another root table, under which the next page is a different physical
// page. The fetch unit is ahead of execution: it has already asked for
// the next page under the old table when the write commits. That walk must
// be dropped, not finished into the (just emptied) TLB: the instructions
// executed after the switch are the new table's.
//
// Four times, with the write held up in the pipeline for zero to three
// cycles, so that it commits at different points of the walk: when the
// walk's first read returns, between its two reads, when the second
// returns, after it. What holds it up are SC.W instructions without a
// reservation in front of it: each waits a cycle in EX for the instruction
// ahead to leave MEM, and none touches the data bus (a load would not do:
// it would wait for the walker and the write behind it could never commit
// during the walk).
#define CUSTOM_HANDLER
#include "directed.h"
#define VA 0x00400000                   /* root entry 1 */
TEST_BEGIN
        li t0, 0x7fffffff               // PMP: everything allowed below machine mode
        csrw pmpaddr0, t0
        li t0, 0x1f
        csrw pmpcfg0, t0

        // Both tables: entries 0, 2, 4, 6 = the four code pages, 15 = the data
        // page. Entries 1, 3, 5, 7 (the page after each code page): page_x in
        // table A, page_y in table B.
        la a0, root_a
        la a1, l0_a
        la a3, page_x
        jal ra, build
        la a0, root_b
        la a1, l0_b
        la a3, page_y
        jal ra, build

        la t0, root_b
        srli t0, t0, 12
        li t1, 0x80000000
        or a2, t0, t1                   // a2: satp for table B
        la t0, root_a
        srli t0, t0, 12
        or s6, t0, t1                   // s6: satp for table A
        li a4, VA + 15 * 0x1000         // where supervisor mode sees dpage

        li s9, 0                        // which code page
next:   csrw satp, s6
        sfence.vma
        li a0, 0
        li t0, 0x1800                   // MPP = S
        csrc mstatus, t0
        li t0, 0x0800
        csrs mstatus, t0
        slli t0, s9, 13
        li t1, VA + 0xfe0
        add s3, t0, t1
        csrw mepc, s3
        mret
bad:    FAIL_END

// a0: root table, a1: its second-level table, a3: the page after each code page
build:  srli t0, a1, 12
        slli t0, t0, 10
        ori t0, t0, 0x01
        sw t0, 4(a0)
        la t1, page_q0
        mv t2, a1
        li t3, 4
1:      srli t0, t1, 12                 // a code page: V R X A D, supervisor
        slli t0, t0, 10
        ori t0, t0, 0xcb
        sw t0, 0(t2)
        srli t0, a3, 12                 // the page after it
        slli t0, t0, 10
        ori t0, t0, 0xcb
        sw t0, 4(t2)
        li t0, 0x1000
        add t1, t1, t0
        addi t2, t2, 8
        addi t3, t3, -1
        bnez t3, 1b
        la t0, dpage                    // V R W A D
        srli t0, t0, 12
        slli t0, t0, 10
        ori t0, t0, 0xc7
        sw t0, 60(a1)
        ret

        .balign 4
trap_handler:
        csrr t5, mcause
        li t6, 9                        // the ECALL, from supervisor mode
        bne t5, t6, bad
        csrr t5, mepc
        addi t6, s3, 0x24               // 0xfe0 + 0x24: the second instruction of the next page
        bne t5, t6, bad
        li t6, 2                        // page_y's instruction ran, not page_x's
        bne a0, t6, bad
        csrr t5, satp
        bne t5, a2, bad
        addi s9, s9, 1
        li t6, 4
        bne s9, t6, next
        PASS_END
TEST_DATA
        .balign 4096
root_a: .fill 1024, 4, 0
root_b: .fill 1024, 4, 0
l0_a:   .fill 1024, 4, 0
l0_b:   .fill 1024, 4, 0
dpage:  .fill 1024, 4, 0
// The code pages: entered at 0xfe0, satp written by the instruction at 0xffc.
page_q0:
        .fill 1016, 4, 0x00000013       // nops
        lw t2, 0(a4)
        nop
        nop
        nop
        nop
        nop
        nop
        csrw satp, a2
page_q1:
        .fill 1016, 4, 0x00000013
        lw t2, 0(a4)
        nop
        nop
        nop
        nop
        nop
        sc.w t3, t3, (a4)
        csrw satp, a2
page_q2:
        .fill 1016, 4, 0x00000013
        lw t2, 0(a4)
        nop
        nop
        nop
        nop
        sc.w t3, t3, (a4)
        sc.w t3, t3, (a4)
        csrw satp, a2
page_q3:
        .fill 1016, 4, 0x00000013
        lw t2, 0(a4)
        nop
        nop
        nop
        sc.w t3, t3, (a4)
        sc.w t3, t3, (a4)
        sc.w t3, t3, (a4)
        csrw satp, a2
page_x: li a0, 1
        ecall
        .balign 4096
page_y: li a0, 2
        ecall
