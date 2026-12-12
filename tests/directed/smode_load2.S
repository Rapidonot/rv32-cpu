// EXPECT: PASS
// REQUIRES: SMODE=1
// The out-of-order core's second load of a cycle under paging (docs/OOO.md,
// "A second load a cycle"; tests/directed/ooo_load2.S for the rest). There
// is one TLB port, and in any cycle it shows the page of one access: the
// memory port's, or the retiring instruction's. The second load may only
// be made if that is its own page. Its address is never looked up for
// itself: a second load that took the frame the port shows for a page
// that is not its own would read the right place in the wrong page.
//
// Four virtual pages at 0x00400000 are four physical pages in another
// order, every word of them different, all of it read into the data
// cache under its physical address first. Machine mode then reads with
// MPRV set (its loads are translated as supervisor mode's): two loads
// that become ready in the same cycle, in the same page and in two
// pages, in every order of the four, and the same behind a store to a
// third page. Every load's value is in the retire trace, compared with
// the reference model's.
#include "directed.h"
#define VA 0x00400000                   /* root entry 1 */

// \r = \v, late.
.macro LATEV r, v
        li   a2, 1000
        li   a3, 7
        div  \r, a2, a3                 // 142
        addi \r, \r, -142
        li   a4, \v
        add  \r, \r, a4
.endm

// Two loads ready together: page \p at \o1, page \q at \o2.
.macro PAIR p, o1, q, o2, ld2
        li   s3, VA + 4096 * \p + \o1
        li   s4, VA + 4096 * \q + \o2
        LATEV t1, 0
        add  a6, t1, s3
        add  a7, t1, s4
        lw   t2, 0(a6)
        \ld2 t4, 0(a7)
        add  s2, s2, t2
        xor  s2, s2, t4
.endm

// The same behind a store to page \w whose address is ready with them.
.macro PAIR_ST p, o1, q, o2, w
        li   s3, VA + 4096 * \p + \o1
        li   s4, VA + 4096 * \q + \o2
        li   s6, VA + 4096 * \w + 128
        LATEV t1, 0
        add  a6, t1, s3
        add  a7, t1, s4
        add  s7, t1, s6
        sw   s2, 0(s7)
        lw   t2, 0(a6)
        lw   t4, 0(a7)
        add  s2, s2, t2
        xor  s2, s2, t4
.endm

.macro ROUND ld2
        PAIR 0, 0,   0, 4,   \ld2
        PAIR 0, 8,   1, 8,   \ld2
        PAIR 1, 12,  0, 16,  \ld2
        PAIR 2, 20,  3, 24,  \ld2
        PAIR 3, 28,  2, 28,  \ld2
        PAIR 1, 32,  3, 36,  \ld2
        PAIR 3, 40,  1, 40,  \ld2
        PAIR 2, 44,  0, 48,  \ld2
        PAIR 0, 52,  2, 52,  \ld2
        PAIR 1, 56,  2, 60,  \ld2
        PAIR 2, 64,  1, 64,  \ld2
        PAIR 3, 68,  0, 72,  \ld2
        PAIR 0, 76,  3, 76,  \ld2
        PAIR 1, 80,  1, 84,  \ld2
        PAIR 2, 88,  2, 92,  \ld2
        PAIR 3, 96,  3, 100, \ld2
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
        // Virtual page i is physical page (3 * i + 1) mod 4 of `pages`.
        li   t3, 0
1:      slli t1, t3, 1
        add  t1, t1, t3
        addi t1, t1, 1
        andi t1, t1, 3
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
        li   t0, 4
        bne  t3, t0, 1b

        // The first 256 bytes of each page into the cache.
        li   s2, 0
        la   s0, pages
        li   t3, 4
2:      li   t0, 0
3:      add  t1, s0, t0
        lw   t2, 0(t1)
        add  s2, s2, t2
        addi t0, t0, 32
        li   t1, 256
        bne  t0, t1, 3b
        li   t1, 4096
        add  s0, s0, t1
        addi t3, t3, -1
        bnez t3, 2b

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

        ROUND lw
        ROUND lbu
        ROUND lw
        PAIR_ST 0, 104, 1, 104, 2
        PAIR_ST 1, 108, 0, 112, 3
        PAIR_ST 2, 116, 2, 120, 0
        PAIR_ST 3, 124, 1, 124, 1
        PAIR_ST 0, 132, 0, 136, 0
        PAIR_ST 2, 140, 3, 140, 3
        ROUND lh

        csrc mstatus, s5
        la   t0, pages
        sw   s2, 0(t0)
        lw   t2, 0(t0)
        PASS_END

TEST_DATA
        .balign 4096
root:   .fill 1024, 4, 0
l0:     .fill 1024, 4, 0
pages:  .rept 4 * 1024
        .word 0x2b5d0000 + (. - pages) * 5
        .endr
