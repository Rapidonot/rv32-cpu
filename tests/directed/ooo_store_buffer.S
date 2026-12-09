// EXPECT: PASS
// Stores that are written after they have retired. The out-of-order core
// has a store buffer (docs/OOO.md, "The store buffer"): a store to a
// line the data cache knows retires into it and is put on the bus
// afterwards. Everything that reads memory after such a store has
// retired must still find it: a load from the cache, a load from the
// bus, a load done at retirement, the fetch after a FENCE.I. On the
// pipeline, which writes every store before it retires, this is one more
// test of loads behind stores.
//
//   A  a store, then a load across two words right behind it (done at
//      retirement, from the bus: it must not get there before the store);
//   B  twenty-four stores one behind the other, more than the buffer
//      holds, then the same words read back from memory (their lines are
//      first driven out of the cache); twice, because the first time the
//      instructions themselves arrive too slowly to fill anything;
//   C  two stores to the same bytes one behind the other, read back at
//      once (from the stores), later (from the cache) and from memory:
//      the later store's value every time; and with the read timed to
//      the moment the two have just retired;
//   D  a store of one byte that waits to retire behind a divide, and a
//      load of that byte whose address is the divide's result, zero to
//      seven cycles on: it is read from the bus (the cache has the line
//      but not the word), around the time the store goes into the buffer,
//      and must be the store's;
//   E  the same with the load reading the byte beside the store's: its
//      answer is older than the store, or not, and when the store's byte
//      is read later it must be the store's (whatever the cache kept);
//   F  the instruction behind a FENCE.I, written by the store in front of
//      the FENCE.I (into a line the data cache has), with six more stores
//      in front of that one: the new instruction runs.
//
// The cases of D and E meet their moment only on some bus timings; the
// gate runs this test with bus wait states and with the memory model's
// latency as well.
#include "directed.h"
#define FAR 0x4000                      /* same line of the data cache, another tag (512 lines of 32 bytes) */

// A fresh line at a0: one of its words read (so the cache has the line),
// its first word not.
#define FRESH(n)                                                        \
        la a0, lines + 32 * (n);                                        \
        lw t0, 28(a0);

// a1 = a0, known only when a long divide is done, and STAGES cycles later.
.macro LATE_A1 stages
        divu a1, a0, t6                 // (t6 = 1; a long divide)
        .rept \stages
        addi a1, a1, 0
        .endr
.endm

// D: the load of the byte the store wrote. The divide is older than the
// store, which cannot retire before it; the load's address comes out of
// the same divide.
.macro OVERTAKE n, stages
        FRESH(\n)
        li t1, 0xa0 + \stages
        divu a1, a0, t6
        sb t1, 0(a0)
        .rept \stages
        addi a1, a1, 0
        .endr
        lbu t2, 0(a1)
        bne t2, t1, bad
.endm

// E: the load of the byte beside it, then the store's own byte, late.
.macro BESIDE n, stages
        FRESH(\n)
        li t1, 0xc0 + \stages
        divu a1, a0, t6
        sb t1, 0(a0)
        .rept \stages
        addi a1, a1, 0
        .endr
        lbu t2, 1(a1)
        li t0, 0x5a
        bne t2, t0, bad
        LATE_A1 0                       // behind another divide: both have long retired
        lbu t2, 0(a1)
        bne t2, t1, bad
.endm

// C, timed: two stores to the same word behind a divide, and a load of
// the word whose address is the divide's result, STAGES cycles on: when
// both stores have just left for the buffer the load is answered by the
// cache, which must have the second one's value whichever of their
// writes the bus has taken by then.
.macro TWICE_LATE n, stages
        FRESH(\n)
        li t1, 0xe1e1e1e1
        li t2, 0xe2e2e200 + \stages
        divu a1, a0, t6
        sw t1, 0(a0)
        sw t2, 0(a0)
        .rept \stages
        addi a1, a1, 0
        .endr
        lw t5, 0(a1)
        bne t5, t2, bad
.endm

// C: two stores to the same bytes.
.macro TWICE n
        FRESH(\n)
        li t1, 0xc1c1c1c1
        li t2, 0xc2c2c2c2 + \n
        li t3, 0xd1
        li t4, 0xd2
        sw t1, 0(a0)
        sw t2, 0(a0)
        sb t3, 5(a0)
        sb t4, 5(a0)
        sb t3, 6(a0)
        lw t5, 0(a0)
        bne t5, t2, bad
        lw t5, 4(a0)
        li t0, 0x5ad1d25a
        bne t5, t0, bad
        LATE_A1 0                       // when all of them have long retired
        lw t5, 0(a1)
        bne t5, t2, bad
        lw t5, 4(a1)
        bne t5, t0, bad
        li t3, FAR
        add a2, a0, t3
        lw t5, 0(a2)                    // the line leaves the cache
        lw t5, 0(a0)
        bne t5, t2, bad
        lw t5, 4(a0)
        bne t5, t0, bad
.endm

TEST_BEGIN
        li t6, 1
        // ---- A
        FRESH(0)
        li t1, 0x11223344
        sw t1, 0(a0)
        lw t2, 2(a0)                    // bytes 2 and 3 of the store, 0 and 1 of the next word
        li t0, 0x5a5a1122
        bne t2, t0, bad
        li t1, 0x77
        sb t1, 7(a0)
        lw t2, 5(a0)                    // bytes 5, 6, 7 and 8
        li t0, 0x5a775a5a
        bne t2, t0, bad
        lh t2, 7(a0)                    // bytes 7 and 8
        li t0, 0x5a77
        bne t2, t0, bad

        // ---- B
        li s3, 0x0b000000
        jal ra, burst
        li s3, 0x1b000000
        jal ra, burst

        // ---- C
        TWICE 4
        TWICE 21
        TWICE 22
        TWICE 23
        TWICE_LATE 24, 0
        TWICE_LATE 25, 1
        TWICE_LATE 26, 2
        TWICE_LATE 27, 3
        TWICE_LATE 28, 4
        TWICE_LATE 29, 5
        TWICE_LATE 30, 6
        TWICE_LATE 31, 7

        // ---- D
        OVERTAKE 5, 0
        OVERTAKE 6, 1
        OVERTAKE 7, 2
        OVERTAKE 8, 3
        OVERTAKE 9, 4
        OVERTAKE 10, 5
        OVERTAKE 11, 6
        OVERTAKE 12, 7

        // ---- E
        BESIDE 13, 0
        BESIDE 14, 1
        BESIDE 15, 2
        BESIDE 16, 3
        BESIDE 17, 4
        BESIDE 18, 5
        BESIDE 19, 6
        BESIDE 20, 7

        // ---- F
        la s1, target
        la s4, lines + 32 * 32
        lw t0, 28(s4)
        li s2, 1
2:      lw t0, 0(s1)                    // the line of `target` is in the data cache
        slli t1, s2, 20
        li t2, 0x00000613               // addi a2, x0, 0
        or t2, t2, t1
        li a2, 0
        sw s2, 0(s4)                    // six stores in front of it: the buffer has
        sw s2, 4(s4)                    // them to write first, if the bus is slow
        sw s2, 8(s4)
        sw s2, 12(s4)
        sw s2, 16(s4)
        sw s2, 20(s4)
        sw t2, 0(s1)
        fence.i
target: addi a2, x0, 0x7ff              // never run as it stands here
        bne a2, s2, bad
        addi s2, s2, 1
        li t0, 13
        bne s2, t0, 2b
        PASS_END
bad:    FAIL_END

// Twenty-four stores of s3, s3 + 0x101, ... into three lines the cache
// has, and the same read back from memory.
burst:  la a0, lines + 32 * 1
        lw t0, 0(a0)
        lw t0, 32(a0)
        lw t0, 64(a0)
        mv t1, s3
        mv a1, a0
        .rept 24
        sw t1, 0(a1)
        addi t1, t1, 0x101
        addi a1, a1, 4
        .endr
        li t3, FAR
        add a2, a0, t3
        lw t0, 0(a2)                    // other lines take their places in the cache
        lw t0, 32(a2)
        lw t0, 64(a2)
        mv t1, s3
        li t4, 24
1:      lw t2, 0(a0)
        bne t2, t1, bad
        addi t1, t1, 0x101
        addi a0, a0, 4
        addi t4, t4, -1
        bnez t4, 1b
        ret
TEST_DATA
        .balign 32
lines:  .fill 8 * 33, 4, 0x5a5a5a5a
