// EXPECT: PASS
// A store whose address is known long before its data (the data waits
// for a divide), with loads right behind it. A core that looks at a
// store's address before it has the data (the out-of-order core does:
// docs/OOO.md, "Stores: the address first") may let a load to other
// bytes go ahead, and must hold a load to the same bytes until the data
// is there: whole words, single bytes at every place in the word, halves,
// a store over two words, and a load that takes some bytes from each of
// two such stores. The other way round too: the data at once and the
// address late. Every load's value is in the retire trace, compared with
// the reference model's.
#include "directed.h"

// \r = \v + 142 * 0, late.
.macro LATEV r, v
        li   a2, 1000
        li   a3, 7
        div  \r, a2, a3                 // 142
        addi \r, \r, -142
        li   a4, \v
        add  \r, \r, a4
.endm

// st: the store; so: its offset; ld: the load; lo: its offset
.macro DATA_LATE st, so, ld, lo, v
        lw   t0, 0(s0)                  // (in a cache, where there is one)
        lw   t0, 4(s0)
        LATEV t3, \v
        \st  t3, \so(s0)                // address at once, data late
        \ld  t2, \lo(s0)                // right behind it
        add  s2, s2, t2
        lw   t2, 8(s0)                  // other bytes: nothing to wait for
        add  s2, s2, t2
        \ld  t2, \lo(s0)
        add  s2, s2, t2
        addi s0, s0, 12
.endm

.macro ADDR_LATE st, so, ld, lo, v
        lw   t0, 0(s0)
        lw   t0, 4(s0)
        li   t3, \v
        LATEV t1, 0
        add  t1, t1, s0
        \st  t3, \so(t1)                // data at once, address late
        \ld  t2, \lo(s0)
        add  s2, s2, t2
        lw   t2, 8(s0)
        add  s2, s2, t2
        addi s0, s0, 12
.endm

// Two stores with late data, a load across both.
.macro TWO
        lw   t0, 0(s0)
        LATEV t3, 0x5a
        LATEV t4, 0xa5
        sb   t3, 1(s0)
        sb   t4, 2(s0)
        lw   t2, 0(s0)
        add  s2, s2, t2
        lhu  t2, 1(s0)
        add  s2, s2, t2
        lbu  t2, 2(s0)
        add  s2, s2, t2
        lbu  t2, 3(s0)                  // a byte neither wrote
        add  s2, s2, t2
        addi s0, s0, 12
.endm

.macro BOTH m
        \m   sw, 0, lw,  0, 0x12345678
        \m   sw, 0, lbu, 3, 0x9abcdef0
        \m   sw, 0, lh,  2, 0x0fedcba9
        \m   sb, 0, lw,  0, 0x11
        \m   sb, 1, lw,  0, 0x22
        \m   sb, 2, lw,  0, 0x33
        \m   sb, 3, lw,  0, 0x44
        \m   sb, 1, lbu, 1, 0x55
        \m   sb, 2, lbu, 1, 0x66
        \m   sb, 3, lhu, 2, 0x77
        \m   sh, 0, lw,  0, 0x8899
        \m   sh, 2, lw,  0, 0xaabb
        \m   sh, 2, lhu, 2, 0xccdd
        \m   sh, 0, lbu, 1, 0xeeff
        \m   sw, 4, lw,  4, 0x01020304
        \m   sw, 4, lw,  0, 0x05060708  // the word before: no bytes shared
        \m   sw, 2, lw,  4, 0x090a0b0c  // a store over two words; the load is in the second
        \m   sw, 3, lw,  0, 0x0d0e0f10
        \m   sh, 3, lw,  4, 0x1112
        \m   sw, 1, lw,  0, 0x13141516
.endm

TEST_BEGIN
        li   s2, 0
        la   s0, sdata
        BOTH DATA_LATE
        BOTH ADDR_LATE
        .rept 4
        TWO
        .endr
        PASS_END
TEST_DATA
        .balign 32
sdata:  .rept 3 * 48
        .word 0x5d000000 + (. - sdata) * 0x01010
        .endr
