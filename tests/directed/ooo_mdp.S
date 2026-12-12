// EXPECT: PASS
// Loads right behind a store whose address comes late (it waits for a
// divide). A core that lets a load go ahead of such a store (the
// out-of-order core does: docs/OOO.md, "Loads past stores") has read the
// old value whenever the store turns out to write the load's word, has
// handed it to what follows, and must take all of that back. Here:
//   - the load's word is in the cache, or is not and its read is still on
//     the bus when the store's address arrives (every case uses lines of
//     its own);
//   - the value read too early goes through arithmetic, into another
//     load's address, into a branch and into a store before the store's
//     address is there;
//   - an older store to the same word, with everything known, stands in
//     front of the late one: the load would take the older one's data;
//   - two late stores to the load's word; a late store over two words
//     with the load in the second; a late store of one byte of the word;
//   - the same load behind the same late store thirty times round a
//     loop (a core that remembers which loads were wrong stops
//     guessing), and a load that never is the store's beside it.
// Every load's value is in the retire trace, compared with the
// reference model's; s2 gathers them and is stored at the end.
#include "directed.h"

// \r = \v, late.
.macro LATEV r, v
        li   a2, 1000
        li   a3, 7
        div  \r, a2, a3                 // 142
        addi \r, \r, -142
        li   a4, \v
        add  \r, \r, a4
.endm

// What a load read goes on into at once.
.macro USE
        add  s2, s2, t2
        slli a5, t2, 3
        xor  s2, s2, a5
        andi a5, t2, 12
        add  a5, a5, s1
        lw   a5, 0(a5)                  // an address made of it
        add  s2, s2, a5
        andi a5, t2, 1
        beqz a5, 1f                     // a branch on it
        addi s2, s2, 77
1:      sw   t2, 16(s0)                 // a store of it
        lw   a5, 16(s0)
        add  s2, s2, a5
.endm

// st/so: the late store and its offset; ld/lo: the load behind it;
// warm: 1 to have the line in the cache first.
.macro CASE st, so, ld, lo, v, warm
        .if \warm
        lw   t0, 0(s0)
        lw   t0, 4(s0)
        .endif
        li   t3, \v
        LATEV t1, 0
        add  t1, t1, s0
        \st  t3, \so(t1)                // its address is late
        \ld  t2, \lo(s0)
        USE
        \ld  t2, \lo(s0)                // and once more, behind all that
        add  s2, s2, t2
        addi s0, s0, 64                 // two lines on
.endm

// An older store with everything known, then the late one.
.macro OLDER v
        lw   t0, 0(s0)
        li   t3, \v
        li   t4, ~\v
        LATEV t1, 0
        add  t1, t1, s0
        sw   t4, 0(s0)                  // known at once
        sw   t3, 0(t1)                  // late: the one the load must see
        lw   t2, 0(s0)
        USE
        addi s0, s0, 64
.endm

// Two late stores to the word.
.macro TWICE v
        lw   t0, 0(s0)
        li   t3, \v
        LATEV t1, 0
        add  t1, t1, s0
        LATEV t4, 4
        add  t4, t4, s0
        sw   t3, 0(t1)
        sh   t3, -2(t4)                 // the upper half again, later still
        lw   t2, 0(s0)
        USE
        addi s0, s0, 64
.endm

.macro ALL warm
        CASE sw, 0, lw,  0, 0x12345678, \warm
        CASE sw, 0, lbu, 3, 0x9abcdef0, \warm
        CASE sw, 0, lh,  2, 0x0fedcba9, \warm
        CASE sb, 1, lw,  0, 0x22, \warm
        CASE sb, 2, lbu, 1, 0x66, \warm       // the word, not the byte
        CASE sh, 2, lw,  0, 0xaabb, \warm
        CASE sw, 4, lw,  4, 0x01020304, \warm
        CASE sw, 4, lw,  0, 0x05060708, \warm // the word before: not the store's
        CASE sw, 8, lw,  0, 0x15161718, \warm // nor this
        CASE sw, 2, lw,  4, 0x090a0b0c, \warm // a store over two words; the load is in the second
        CASE sw, 3, lw,  0, 0x0d0e0f10, \warm // ... in the first
        CASE sh, 3, lw,  4, 0x1112, \warm
        CASE sw, 1, lbu, 4, 0x13141516, \warm
.endm

TEST_BEGIN
        li   s2, 0
        la   s0, sdata
        la   s1, table
        ALL  1
        ALL  0
        OLDER 0x600df00d
        OLDER 0x0badcafe
        TWICE 0x31415926
        TWICE 0x27182818

        // The same load behind the same late store, round a loop; t0
        // counts, s3 is a word the store never writes.
        la   s3, sdata
        li   t0, 30
loop:   LATEV t1, 0
        add  t1, t1, s0
        add  t3, t0, s2
        sw   t3, 0(t1)                  // late
        lw   t2, 0(s0)                  // the store's word, every time
        add  s2, s2, t2
        lw   t4, 0(s3)                  // never the store's
        add  s2, s2, t4
        slli t4, t0, 31
        beqz t4, 2f
        addi s0, s0, 4                  // every other time a new word
2:      addi t0, t0, -1
        bnez t0, loop

        la   t0, result
        sw   s2, 0(t0)
        lw   t2, 0(t0)
        PASS_END
TEST_DATA
        .balign 32
table:  .word 0x100, 0x2000, 0x30000, 0x400000
        .balign 32
result: .word 0
        .balign 32
sdata:  .rept 16 * 34
        .word 0x5d000000 + (. - sdata) * 0x01010
        .endr
