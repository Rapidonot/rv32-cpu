// EXPECT: PASS
// REQUIRES: SMODE=1
// A write to satp while the page-table walker is busy. Supervisor code runs
// to the end of a page and its last instruction there switches satp to
// another root table, under which the next page is a different physical
// page. The fetch unit is ahead of execution: it has already asked for
// the next page under the old table when the write commits. That walk must
// be dropped, not finished into the (just emptied) TLB: the instructions
// executed after the switch are the new table's.
#define CUSTOM_HANDLER
#include "directed.h"
#define VA 0x00400000                   /* root entry 1 */
TEST_BEGIN
        li t0, 0x7fffffff               // PMP: everything allowed below machine mode
        csrw pmpaddr0, t0
        li t0, 0x1f
        csrw pmpcfg0, t0

        // root_a[1] -> l0_a = { page_q, page_x };  root_b[1] -> l0_b = { page_q, page_y }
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
        or a2, t0, t1                   // a2: satp for table B, used by the code in page_q
        la t0, root_a
        srli t0, t0, 12
        or t0, t0, t1
        csrw satp, t0
        sfence.vma

        li a0, 0
        li t0, 0x1800                   // MPP = S
        csrc mstatus, t0
        li t0, 0x0800
        csrs mstatus, t0
        li t0, VA + 0xff0
        csrw mepc, t0
        mret
bad:    FAIL_END

// a0: root table, a1: its second-level table, a3: the second page
build:  srli t0, a1, 12
        slli t0, t0, 10
        ori t0, t0, 0x01
        sw t0, 4(a0)
        la t0, page_q
        srli t0, t0, 12
        slli t0, t0, 10
        ori t0, t0, 0xcb                // V R X A D, supervisor
        sw t0, 0(a1)
        srli t0, a3, 12
        slli t0, t0, 10
        ori t0, t0, 0xcb
        sw t0, 4(a1)
        ret

        .balign 4
trap_handler:
        csrr t5, mcause
        li t6, 9                        // the ECALL, from supervisor mode
        bne t5, t6, bad
        csrr t5, mepc
        li t6, VA + 0x1004
        bne t5, t6, bad
        li t6, 2                        // page_y's instruction ran, not page_x's
        bne a0, t6, bad
        PASS_END
TEST_DATA
        .balign 4096
root_a: .fill 1024, 4, 0
root_b: .fill 1024, 4, 0
l0_a:   .fill 1024, 4, 0
l0_b:   .fill 1024, 4, 0
page_q: .fill 1023, 4, 0x00000013       // nops
        .4byte 0x18061073               // 0xffc: csrw satp, a2
page_x: .4byte 0x00100513               // li a0, 1
        .4byte 0x00000073               // ecall
        .balign 4096
page_y: .4byte 0x00200513               // li a0, 2
        .4byte 0x00000073               // ecall
