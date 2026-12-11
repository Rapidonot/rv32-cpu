// EXPECT: PASS
// REQUIRES: SMODE=1
// The out-of-order core's stride prefetcher under paging (docs/OOO.md,
// "The prefetcher"; tests/directed/ooo_prefetch.S for the rest). The
// address sixteen steps ahead of an access is a virtual address that
// nothing has translated. The prefetcher may only fetch the line at its
// place in the physical page of the access itself, and only when the
// address ahead is in that same virtual page: what it knows of any other
// page is nothing.
//
// Eight virtual pages at 0x00400000, one behind the other, are eight
// physical pages in another order, and machine mode walks over them with
// MPRV set (its loads and stores are translated as supervisor mode's),
// in steps of 4 to 256 bytes, up and down, loading, storing and reading
// back. A prefetcher that took the address ahead for a physical one
// would read at 0x004xxxxx, where no memory is: the testbench ends the
// run at a read marked speculative that is outside memory.
#include "directed.h"
#define VA 0x00400000                   /* root entry 1 */

.macro WALK op, step, n
        li   s1, \n
1:      \op  t0, 0(s0)
        add  s2, s2, t0
        addi s0, s0, \step
        addi s1, s1, -1
        bnez s1, 1b
.endm

.macro FILL op, step, n
        li   s1, \n
1:      \op  s1, 0(s0)
        addi s0, s0, \step
        addi s1, s1, -1
        bnez s1, 1b
.endm

TEST_BEGIN
        li   t0, 0x7fffffff             // PMP: everything allowed below machine mode
        csrw pmpaddr0, t0
        li   t0, 0x1f
        csrw pmpcfg0, t0

        la   a0, root
        la   a1, l0
        srli t0, a1, 12
        slli t0, t0, 10
        ori  t0, t0, 0x01
        sw   t0, 4(a0)
        // Virtual page i is physical page (5 * i + 3) mod 8 of `pages`.
        li   t3, 0
1:      slli t1, t3, 2
        add  t1, t1, t3
        addi t1, t1, 3
        andi t1, t1, 7
        slli t1, t1, 12
        la   t2, pages
        add  t1, t1, t2
        srli t1, t1, 12
        slli t1, t1, 10
        ori  t1, t1, 0xc7               // V R W A D
        slli t2, t3, 2
        add  t2, t2, a1
        sw   t1, 0(t2)
        addi t3, t3, 1
        li   t0, 8
        bne  t3, t0, 1b

        srli t0, a0, 12
        li   t1, 0x80000000
        or   t0, t0, t1
        csrw satp, t0
        sfence.vma
        li   t0, 0x1800                 // MPP = S
        csrc mstatus, t0
        li   t0, 0x0800
        csrs mstatus, t0
        li   s5, 0x20000                // MPRV
        csrs mstatus, s5

        li   s2, 0
        li   s0, VA
        WALK lw, 32, 150                // over a page boundary
        WALK lw, -64, 60
        WALK lw, 4, 200
        WALK lbu, 100, 60               // and another
        WALK lw, -256, 30
        li   s0, VA
        FILL sw, 32, 100
        FILL sb, 3, 150
        FILL sw, 64, 60                 // and a third
        FILL sh, -34, 80
        li   s0, VA
        WALK lw, 32, 300
        WALK lw, -32, 100
        WALK lw, 96, 60

        csrc mstatus, s5
        // The same words under their physical addresses.
        la   s0, pages
        WALK lw, 28, 200
        PASS_END

TEST_DATA
        .balign 4096
root:   .fill 1024, 4, 0
l0:     .fill 1024, 4, 0
pages:  .rept 8 * 1024
        .word 0x3ead0000 + (. - pages)
        .endr
