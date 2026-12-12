// EXPECT: PASS
// Two stores that retire in the same cycle. The out-of-order core lets a
// second store go into its store buffer from behind the head of the
// reorder buffer (docs/OOO.md, "A second store a cycle"): both are then
// written into the data cache in one cycle, the younger over the older
// where they meet, and both are owed to the bus, in order. Everything
// that reads memory afterwards must find both. On the pipeline, which
// writes every store before it retires, this is one more test of loads
// behind stores.
//
// The stores wait behind a long divide, so that they are ready together
// when it retires. Which two of them then retire in one cycle depends on
// what is at the head: behind the divide the first store retires with
// it, and the second in the next cycle with whatever follows. So every
// case is run twice: as it stands, and with one more store in front (to
// a word nothing reads), which retires with the divide and leaves the
// two stores of the case to retire together. They are read back three
// times: at once (from the
// stores, or the cache), behind another divide (from the cache, when
// both have long retired) and from memory (after another address has
// taken the line in the cache).
//
//   A  two stores to the same word: both all of it; a word and then one
//      byte of it; a byte and then the word; two bytes beside each other;
//      a half and a byte inside it; into a word the cache has, and into
//      one it has not (only the line);
//   B  two stores to two words of one line, and to two lines; with an
//      instruction between them, and with two; three and four stores in
//      a row;
//   C  the first store's line in the cache and the second's not, and the
//      other way round (the one whose line is not there is written to
//      the bus before it retires, as every store once was);
//   D  a pair, and a load of another address that wants the second
//      store's line in the cache, its address out of a chain of
//      multiplications and additions about as long as the divide: the
//      answer takes the line around the cycle the pair retires, and the store's word must not be left there under
//      the other address, nor the other address's word be the store's;
//   E  a pair to one word, and a load of that word from the bus (the
//      cache has the line, not the word) zero to seven cycles on: its
//      answer is older than the stores, or not, and what is read later
//      must be the stores';
//   G  a store of one byte behind a divide, and a load of the byte beside
//      it whose address comes out of a chain of multiplications and
//      additions that is done a few cycles before the divide, or after
//      it: the load's read is on the bus when the store goes into the
//      buffer, its answer is older than the store, and the store's byte
//      read later must be the store's;
//   H  twenty-four stores one behind the other behind a divide, into
//      three lines the cache has whole (no refill is under way): two a
//      cycle go into the buffer and one a cycle leaves it, so it fills,
//      and the stores must wait for room; read back from the cache and
//      from memory;
//   F  forty turns of a loop that stores bytes, halves and words through
//      two lines that want the same place in the cache and folds what
//      it reads back.
//
// D and E meet their moment only on some bus timings; the gate runs
// this test with bus wait states and with the memory model's latency
// as well.
#include "directed.h"
#define FAR 0x4000                      /* same line of the data cache, another tag (512 lines of 32 bytes) */

// A fresh line at a0: its last word written (again: all were at the
// start, see there). The cache has the line, and of its words that one
// or all of them.
#define FRESH(n)                                                        \
        la a0, lines + 32 * (BASE + (n));                               \
        sw t6, 28(a0);

// The same, and its first two words read too (the whole line comes).
#define FRESHW(n)                                                       \
        FRESH(n)                                                        \
        lw t0, 0(a0);                                                   \
        lw t0, 4(a0);

// a1 = a0, known only when a long divide is done (t6 = 1).
#define LATE    divu a1, a0, t6
// The same in front of a case's stores; in the second pass with a store
// behind it that takes the place beside the divide.
#define LATES   divu a1, a0, t6; FRONT
// (In the first pass nothing; in the second: a store to word 6.)
#define FRONT   .if PASS2; sw t6, 24(a0); .endif

// Expect the word at \off(\base) to be \v.
.macro EXPECT base, off, v
        lw t5, \off(\base)
        li t0, \v
        bne t5, t0, bad
.endm

// Read words 0 and 4 of the line at a0 back three times.
.macro BACK3 v0, v4
        EXPECT a0, 0, \v0
        EXPECT a0, 4, \v4
        LATE
        EXPECT a1, 0, \v0
        EXPECT a1, 4, \v4
        li t3, FAR
        add a2, a0, t3
        lw t5, 0(a2)                    // the line leaves the cache
        EXPECT a0, 0, \v0
        EXPECT a0, 4, \v4
.endm

// D: a pair behind a divide, and a load of the other address that wants
// the line, sent \muls multiplications by one and \adds additions of
// nothing after the divide began.
// (The divide takes 34 cycles on the out-of-order core and the stores
// go into the buffer in the two cycles after it; a multiplication in a
// chain takes four cycles there. Six to eight of them and up to three
// additions put the load's read on the bus from seven cycles before
// that to three after. On another core the numbers mean something
// else, and the case is one more pair of stores and a load.)
// \first: which of the two words the load reads first (0 or 4): its
// answer is the one that takes the line. \op: the first store of the
// pair, sw or sb (a store of part of a word does not hold the line
// against the answer; a store of a whole word does). With sb there is
// no second store: a whole word stored to the line afterwards takes the
// line back, and whatever the first left under the other address is
// gone before anything can read it.
.macro TAKEN n, muls, adds, first, op
        la a0, lines + 32 * (BASE + \n)
        li t1, 0xd1000000 + (\n << 8) + (\muls << 2) + \adds + (\first << 12)
        sw t1, 0(a0)                    // what the word is before
        FRESHW(\n)
        li t3, FAR
        add a2, a0, t3
        li t2, 0xd2a500ff ^ ((\n << 8) + (\muls << 2) + \adds + (\first << 12))
        mv a3, a2
        divu a1, a0, t6
        FRONT
        \op t2, 0(a0)
        .ifc \op, sw
        sw t2, 4(a0)
        .endif
        .rept \muls
        mul a3, a3, t6
        .endr
        .rept \adds
        addi a3, a3, 0
        .endr
        lw t4, \first(a3)               // the other address's word at a store's place
        li t0, 0x6b6b6b6b
        bne t4, t0, bad
        lw t4, 4 - \first(a3)
        bne t4, t0, bad
        lw t4, \first(a3)               // again, from the cache now: not what a store left there
        bne t4, t0, bad
        .ifc \op, sb
        xori t1, t1, 0xff               // (the low bytes of the two differ in every bit)
        .else
        lw t5, 4(a0)
        bne t5, t2, bad
        mv t1, t2
        .endif
        lw t5, 0(a0)
        bne t5, t1, bad
        lw t4, 4(a3)
        bne t4, t0, bad
.endm

// E: a pair to one word the cache has not, and a load of the word from
// the bus \stages cycles after the divide.
.macro RACE n, stages
        FRESH(\n)
        li t1, 0xe1000000 + \stages
        li t2, 0xe2
        divu a1, a0, t6
        FRONT
        sw t1, 0(a0)
        sb t2, 1(a0)
        .rept \stages
        addi a1, a1, 0
        .endr
        lw t4, 0(a1)
        li t0, 0xe100e200 + \stages
        bne t4, t0, bad
        LATE
        lw t4, 0(a1)
        bne t4, t0, bad
.endm

// G: \muls multiplications by one and \adds additions of nothing on the
// way to the load's address, beside the divide the store waits behind.
.macro UNDERWAY n, muls, adds
        FRESH(\n)
        li t1, 0x90 + \n
        mv a3, a0
        divu a1, a0, t6
        FRONT
        sb t1, 8(a0)
        .rept \muls
        mul a3, a3, t6
        .endr
        .rept \adds
        addi a3, a3, 0
        .endr
        lbu t2, 9(a3)                   // from the bus: the cache has the line, not the word
        li t0, 0x5a
        bne t2, t0, bad
        LATE
        lbu t2, 8(a1)
        bne t2, t1, bad
        lbu t2, 9(a1)
        bne t2, t0, bad
.endm

// Cases A to E, on the lines from BASE on (set before each use).
.macro CASES
        // ---- A: one word
        FRESHW(0)                       // the cache has the word
        li t1, 0xa1a1a1a1
        li t2, 0xa2a2a2a2
        LATES
        sw t1, 0(a0)
        sw t2, 0(a0)
        BACK3 0xa2a2a2a2, 0x5a5a5a5a

        FRESH(1)                        // ... and has not
        li t1, 0xa3a3a3a3
        li t2, 0xa4a4a4a4
        LATES
        sw t1, 0(a0)
        sw t2, 0(a0)
        BACK3 0xa4a4a4a4, 0x5a5a5a5a

        FRESH(2)                        // a word, then a byte of it
        li t1, 0xa5a5a5a5
        li t2, 0x11
        LATES
        sw t1, 0(a0)
        sb t2, 2(a0)
        BACK3 0xa511a5a5, 0x5a5a5a5a

        FRESHW(3)
        li t1, 0xa6a6a6a6
        li t2, 0x22
        LATES
        sw t1, 4(a0)
        sb t2, 7(a0)
        BACK3 0x5a5a5a5a, 0x22a6a6a6

        FRESH(4)                        // a byte, then the word
        li t1, 0x33
        li t2, 0xa7a7a7a7
        LATES
        sb t1, 1(a0)
        sw t2, 0(a0)
        BACK3 0xa7a7a7a7, 0x5a5a5a5a

        FRESHW(5)
        li t1, 0x44
        li t2, 0xa8a8a8a8
        LATES
        sb t1, 1(a0)
        sw t2, 0(a0)
        BACK3 0xa8a8a8a8, 0x5a5a5a5a

        FRESHW(6)                       // two bytes beside each other
        li t1, 0x55
        li t2, 0x66
        LATES
        sb t1, 1(a0)
        sb t2, 2(a0)
        BACK3 0x5a66555a, 0x5a5a5a5a

        FRESH(7)                        // (the word is not in the cache: nothing may appear there)
        li t1, 0x77
        li t2, 0x88
        LATES
        sb t1, 5(a0)
        sb t2, 6(a0)
        BACK3 0x5a5a5a5a, 0x5a88775a

        FRESHW(8)                       // a half and a byte inside it
        li t1, 0xb1b2
        li t2, 0x99
        LATES
        sh t1, 2(a0)
        sb t2, 3(a0)
        BACK3 0x99b25a5a, 0x5a5a5a5a

        FRESHW(9)
        li t1, 0xaa
        li t2, 0xb3b4
        LATES
        sb t1, 4(a0)
        sh t2, 4(a0)
        BACK3 0x5a5a5a5a, 0x5a5ab3b4

        // ---- B: two words, two lines
        FRESHW(10)
        li t1, 0xb5b5b5b5
        li t2, 0xb6b6b6b6
        LATES
        sw t1, 0(a0)
        sw t2, 4(a0)
        BACK3 0xb5b5b5b5, 0xb6b6b6b6

        FRESH(11)
        li t1, 0xb7b7b7b7
        li t2, 0xb8b8b8b8
        LATES
        sw t1, 4(a0)
        sw t2, 0(a0)
        BACK3 0xb8b8b8b8, 0xb7b7b7b7

        FRESH(12)                       // two lines
        lw t0, 32 + 28(a0)
        li t1, 0xb9b9b9b9
        li t2, 0xbabababa
        LATES
        sw t1, 0(a0)
        sw t2, 32(a0)
        BACK3 0xb9b9b9b9, 0x5a5a5a5a
        EXPECT a0, 32, 0xbabababa
        li t3, FAR
        add a2, a0, t3
        lw t5, 32(a2)
        EXPECT a0, 32, 0xbabababa

        FRESHW(14)                      // an instruction between them
        li t1, 0xbbbbbbbb
        li t2, 0xbcbcbcbc
        LATES
        sw t1, 0(a0)
        addi s5, t1, 1
        sw t2, 4(a0)
        BACK3 0xbbbbbbbb, 0xbcbcbcbc

        FRESH(15)                       // two
        li t1, 0xbdbdbdbd
        li t2, 0xbebebebe
        LATES
        sw t1, 0(a0)
        addi s5, t1, 1
        xor s6, s5, t2
        sw t2, 4(a0)
        addi s6, s6, 1
        BACK3 0xbdbdbdbd, 0xbebebebe

        FRESHW(16)                      // three in a row, four in a row
        li t1, 0xc1c1c1c1
        li t2, 0xc2c2c2c2
        li t3, 0xc3c3c3c3
        LATES
        sw t1, 0(a0)
        sw t2, 4(a0)
        sw t3, 0(a0)
        BACK3 0xc3c3c3c3, 0xc2c2c2c2

        FRESH(17)
        li t1, 0xc4c4c4c4
        li t2, 0xc5c5c5c5
        li t3, 0xc6
        li t4, 0xc7
        LATES
        sw t1, 0(a0)
        sw t2, 4(a0)
        sb t3, 0(a0)
        sb t4, 7(a0)
        BACK3 0xc4c4c4c6, 0xc7c5c5c5

        // ---- C: one of the two lines is not in the cache
        FRESHW(18)
        la a4, lines + 32 * (BASE + 40)  // never read
        li t1, 0xc8c8c8c8
        li t2, 0xc9c9c9c9
        LATES
        sw t1, 0(a0)
        sw t2, 0(a4)
        BACK3 0xc8c8c8c8, 0x5a5a5a5a
        EXPECT a4, 0, 0xc9c9c9c9

        FRESHW(19)
        la a4, lines + 32 * (BASE + 41)
        li t1, 0xcacacaca
        li t2, 0xcbcbcbcb
        LATES
        sw t1, 0(a4)
        sw t2, 0(a0)
        BACK3 0xcbcbcbcb, 0x5a5a5a5a
        EXPECT a4, 0, 0xcacacaca

        // ---- D
        // (Eight lines, used again and again: what is stored says which turn it was.)
        TAKEN 20, 6, 0, 0, sb
        TAKEN 21, 6, 0, 4, sw
        TAKEN 22, 6, 1, 0, sb
        TAKEN 23, 6, 1, 4, sw
        TAKEN 24, 6, 2, 0, sb
        TAKEN 25, 6, 2, 4, sw
        TAKEN 26, 6, 3, 0, sb
        TAKEN 27, 6, 3, 4, sw
        TAKEN 20, 7, 0, 0, sb
        TAKEN 21, 7, 0, 4, sw
        TAKEN 22, 7, 1, 0, sb
        TAKEN 23, 7, 1, 4, sw
        TAKEN 24, 7, 2, 0, sb
        TAKEN 25, 7, 2, 4, sw
        TAKEN 26, 7, 3, 0, sb
        TAKEN 27, 7, 3, 4, sw
        TAKEN 20, 8, 0, 0, sb
        TAKEN 21, 8, 0, 4, sw
        TAKEN 22, 8, 1, 0, sb
        TAKEN 23, 8, 1, 4, sw
        TAKEN 24, 8, 2, 0, sb
        TAKEN 25, 8, 2, 4, sw
        TAKEN 26, 8, 3, 0, sb
        TAKEN 27, 8, 3, 4, sw

        // ---- E
        RACE 28, 0
        RACE 29, 1
        RACE 30, 2
        RACE 31, 3
        RACE 32, 4
        RACE 33, 5
        RACE 34, 6
        RACE 35, 7


        // ---- G
        UNDERWAY 44, 5, 0
        UNDERWAY 45, 5, 1
        UNDERWAY 46, 5, 2
        UNDERWAY 47, 5, 3
        UNDERWAY 48, 6, 0
        UNDERWAY 49, 6, 1
        UNDERWAY 50, 6, 2
        UNDERWAY 51, 6, 3
        UNDERWAY 52, 7, 0
        UNDERWAY 53, 7, 1
        UNDERWAY 54, 7, 2
        UNDERWAY 55, 7, 3
        UNDERWAY 56, 8, 0
        UNDERWAY 57, 8, 1
        UNDERWAY 58, 8, 2
        UNDERWAY 59, 8, 3

        // ---- H
        la a0, lines + 32 * (BASE + 60)
        lw t0, 0(a0)
        lw t0, 32(a0)
        lw t0, 64(a0)
        LATE                            // (the three lines have come when it is done)
        li t1, 0x1b1b0000 + BASE
        li t2, 0x2b2b0000 + BASE
        li t3, 0x3b3b0000 + BASE
        divu a1, a1, t6
        FRONT
        .set OFF, 0
        .rept 8
        sw t1, OFF(a0)
        sw t2, OFF + 4(a0)
        sw t3, OFF + 8(a0)
        .set OFF, OFF + 12
        .endr
        .set OFF, 0
        .rept 8
        lw t5, OFF(a1)
        bne t5, t1, bad
        lw t5, OFF + 4(a1)
        bne t5, t2, bad
        lw t5, OFF + 8(a1)
        bne t5, t3, bad
        .set OFF, OFF + 12
        .endr
        li t4, FAR
        add a2, a0, t4
        lw t5, 0(a2)                    // the lines leave the cache
        lw t5, 32(a2)
        lw t5, 64(a2)
        .set OFF, 0
        .rept 8
        lw t5, OFF(a0)
        bne t5, t1, bad
        lw t5, OFF + 4(a0)
        bne t5, t2, bad
        lw t5, OFF + 8(a0)
        bne t5, t3, bad
        .set OFF, OFF + 12
        .endr
.endm

TEST_BEGIN
        li t6, 1
        // Every line gets its last word written, one line behind the
        // other. The first of them come into the cache whole (a store's
        // line is fetched); once the prefetcher has seen the stride it
        // fetches one word of the line ahead and no more, so most of
        // the lines are then in the cache with a word or two: "the
        // line, not the word" below.
        la a0, lines
        li t0, 128
1:      sw t6, 28(a0)
        addi a0, a0, 32
        addi t0, t0, -1
        bnez t0, 1b
        .set BASE, 0
        .set PASS2, 0
        CASES
        .set BASE, 64
        .set PASS2, 1
        CASES

        // ---- F
        la s1, lines + 32 * 36          // (lines the first pass's E has used)
        li s2, 0                        // the fold
        li s3, 0                        // the turn
        li s4, 0x4000
1:      andi t0, s3, 1                  // which of the two addresses
        mul t0, t0, s4
        add a0, s1, t0
        andi t1, s3, 12                 // which word of the line
        add a0, a0, t1
        lw t2, 0(a0)                    // the line comes into the cache, another leaves
        add s2, s2, t2
        slli t3, s3, 8
        xor t3, t3, s2
        LATE
        sw t3, 0(a1)
        sb s3, 1(a1)
        sh t3, 6(a1)
        sb s3, 4(a1)
        lw t2, 0(a0)
        lw t4, 4(a0)
        add s2, s2, t2
        slli t5, s2, 5
        xor s2, s2, t5
        add s2, s2, t4
        srli t5, s2, 7
        xor s2, s2, t5
        addi s3, s3, 1
        li t0, 40
        bne s3, t0, 1b
        la a0, lines + 32 * 39
        sw s2, 0(a0)                    // the fold, for the trace
        PASS_END
bad:    FAIL_END

TEST_DATA
        .balign 32
lines:  .fill 8 * 128, 4, 0x5a5a5a5a
        // The other address that wants the first lines' places in the
        // cache (FAR above them), for D.
        .balign 32
        .skip FAR - 32 * 128
far:    .fill 8 * 128, 4, 0x6b6b6b6b
