// EXPECT: PASS
// Two loads ready in the same cycle. A core that makes a second load a
// cycle (the out-of-order core does: docs/OOO.md, "A second load a
// cycle") answers the younger of the two beside the memory port, from
// its data cache or from an older store it still holds, and everything
// the memory port's load is careful about has to hold for that one too.
// Here, each time with the second load's word in the cache:
//   - loads of every width and sign at every place in a word, and loads
//     over two words, as the second of a pair;
//   - an older store with everything known, still held, to the second
//     load's word: all of it, some of its bytes, other bytes of the
//     word; and one whose data comes later than the load;
//   - a store whose address is known in the very cycle the second load
//     is made (both wait for the same late register): the load's word,
//     one byte of it, other bytes, the word beside it, a store over two
//     words;
//   - a store whose address comes long after both loads were made, to
//     the second load's word (a load that went ahead of it must be made
//     again), once and thirty times round a loop;
//   - an AMO and an SC to the second load's word in front of the pair;
//   - a store to a device register and its load as the second of a pair
//     (the register does not keep all the bits written);
//   - a word that PMP then closes to machine mode, still in the cache,
//     as the second of a pair: the load traps.
// Every load's value is in the retire trace, compared with the
// reference model's; s2 gathers them and is stored at the end.
#define CUSTOM_HANDLER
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

.macro FOLD
        add  s2, s2, t2
        slli a5, s2, 5
        xor  s2, s2, a5
        add  s2, s2, t4
        srli a5, s2, 7
        xor  s2, s2, a5
.endm

// Two loads that wait for the same late register.
.macro PAIR ld1, o1, ld2, o2
        LATEV t1, 0
        add  t1, t1, s0
        \ld1 t2, \o1(t1)
        \ld2 t4, \o2(t1)
        FOLD
.endm

// An older store with everything known (it cannot retire before the
// division in front of it), then the pair.
.macro HELD st, so, v, ld2, o2
        li   t3, \v
        LATEV t1, 0
        add  t1, t1, s0
        \st  t3, \so(s0)
        lw   t2, 32(t1)
        \ld2 t4, \o2(t1)
        FOLD
        addi s0, s0, 64
.endm

// The same, the store's data later than the loads.
.macro HELD_LATE_DATA v
        li   t3, \v
        LATEV t1, 0
        add  t1, t1, s0
        mul  a6, t1, t3
        mul  a6, a6, t3
        mul  a6, a6, t3
        sw   a6, 8(s0)
        lw   t2, 32(t1)
        lw   t4, 8(t1)
        FOLD
        addi s0, s0, 64
.endm

// A store whose address is known in the cycle the load behind it is
// ready: the store has the memory port, the load is the second.
.macro TOGETHER st, so, v, ld2, o2
        li   t3, \v
        LATEV t1, 0
        add  t1, t1, s0
        \st  t3, \so(t1)
        \ld2 t4, \o2(t1)
        lw   t2, 32(t1)
        FOLD
        \ld2 t4, \o2(s0)                // and once more, behind all that
        add  s2, s2, t4
        addi s0, s0, 64
.endm

// A store whose address comes long after the two loads behind it.
.macro LONG_AFTER st, so, v, ld2, o2
        li   t3, \v
        LATEV t1, 0
        add  t1, t1, s0
        \st  t3, \so(t1)
        lw   t2, 32(s0)
        \ld2 t4, \o2(s0)
        FOLD
        addi a5, t4, 3                  // what was read goes on
        sw   a5, 36(s0)
        lw   t2, 36(s0)
        add  s2, s2, t2
        addi s0, s0, 64
.endm

TEST_BEGIN
        li   s2, 0
        li   s1, 0                      // the last trap's cause
        la   s0, sdata
        // Every line used below, into the cache.
        mv   t0, s0
        la   t1, sdata_end
1:      lw   t2, 0(t0)
        add  s2, s2, t2
        addi t0, t0, 32
        bltu t0, t1, 1b

        PAIR lw, 0, lw,  4
        PAIR lw, 4, lb,  0
        PAIR lw, 4, lb,  1
        PAIR lw, 4, lb,  2
        PAIR lw, 4, lb,  3
        PAIR lw, 8, lbu, 0
        PAIR lw, 8, lbu, 1
        PAIR lw, 8, lbu, 2
        PAIR lw, 8, lbu, 3
        PAIR lw, 12, lh,  0
        PAIR lw, 12, lh,  1
        PAIR lw, 12, lh,  2
        PAIR lw, 12, lh,  3             // over two words
        PAIR lw, 16, lhu, 0
        PAIR lw, 16, lhu, 1
        PAIR lw, 16, lhu, 2
        PAIR lw, 16, lhu, 3             // over two words
        PAIR lw, 20, lw,  1             // over two words
        PAIR lw, 20, lw,  2
        PAIR lw, 20, lw,  3
        PAIR lbu, 5, lw,  24
        addi s0, s0, 64

        HELD sw, 0, 0x12345678, lw,  0
        HELD sw, 4, 0x9abcdef0, lbu, 7
        HELD sw, 4, 0x0fedcba9, lh,  6
        HELD sb, 1, 0x22,       lw,  0  // some of the load's bytes
        HELD sb, 2, 0x66,       lbu, 1  // another byte of the word
        HELD sh, 2, 0xaabb,     lw,  0
        HELD sh, 0, 0xccdd,     lhu, 0
        HELD sw, 8, 0x01020304, lw,  4  // the word beside it
        HELD_LATE_DATA 0x00010003
        HELD_LATE_DATA 0x00050007

        TOGETHER sw, 0, 0x13572468, lw,  0
        TOGETHER sw, 4, 0x600df00d, lbu, 6
        TOGETHER sb, 1, 0x77,       lw,  0
        TOGETHER sb, 1, 0x88,       lbu, 1
        TOGETHER sb, 0, 0x99,       lbu, 1  // another byte of the word
        TOGETHER sh, 2, 0x1221,     lh,  0  // the other half
        TOGETHER sw, 0, 0x0badcafe, lw,  4  // the word beside it
        TOGETHER sw, 2, 0x31415926, lw,  4  // a store over two words; the load is in the second
        TOGETHER sw, 3, 0x27182818, lw,  0  // ... in the first
        TOGETHER sh, 3, 0x1618,     lbu, 4

        LONG_AFTER sw, 0, 0x02030405, lw,  0
        LONG_AFTER sw, 4, 0x06070809, lhu, 6
        LONG_AFTER sb, 9, 0x5a,       lw,  8
        LONG_AFTER sw, 2, 0x0a0b0c0d, lw,  4
        LONG_AFTER sw, 8, 0x0e0f1011, lw,  4  // not the store's word
        LONG_AFTER sh, 3, 0x1213,     lw,  0

        // The same two loads behind the same late store, round a loop.
        li   t0, 30
loop:   LATEV t1, 0
        add  t1, t1, s0
        add  t3, t0, s2
        sw   t3, 0(t1)                  // late
        lw   t2, 32(s0)                 // never the store's
        lw   t4, 0(s0)                  // the store's word, every time
        FOLD
        slli t4, t0, 31
        beqz t4, 2f
        addi s0, s0, 4                  // every other time a new word
2:      addi t0, t0, -1
        bnez t0, loop
        andi s0, s0, -64
        addi s0, s0, 64

        // An AMO in front of the pair (it is done when it retires: the
        // pair is ready long before).
        li   t3, 0x1000
        LATEV t1, 0
        add  t1, t1, s0
        amoadd.w t0, t3, (t1)
        lw   t2, 32(s0)
        lw   t4, 0(s0)
        FOLD
        add  s2, s2, t0
        addi s0, s0, 64
        // An SC.
        LATEV t1, 0
        add  t1, t1, s0
        lr.w t0, (t1)
        addi t0, t0, 0x55
        sc.w t3, t0, (t1)
        lw   t2, 32(s0)
        lw   t4, 0(s0)
        FOLD
        add  s2, s2, t3
        addi s0, s0, 64

        // A device register that keeps one bit of what is written
        // (msip), written and read back behind a division, the read as
        // the second of a pair.
        li   a6, 0x02000000
        li   t3, 0xfffffffe
        LATEV t1, 0
        add  a7, t1, a6
        add  t1, t1, s0
        sw   t3, 0(a6)
        lw   t2, 32(t1)
        lw   t4, 0(a7)
        FOLD
        sw   t3, 0(a6)                  // and with nothing late
        lw   t2, 36(s0)
        lw   t2, 40(s0)
        lw   t4, 0(a6)
        FOLD
        addi s0, s0, 64

        bnez s1, bad                    // nothing has trapped so far

        // PMP: the eight bytes at s0+32, in the cache, are closed to
        // machine mode too (a locked entry without permissions). The
        // second load of the pair traps; the first does not.
        addi a0, s0, 32
        srli t0, a0, 2
        csrw pmpaddr0, t0
        li   t0, 0x98                   // L, NAPOT (8 bytes), no permissions
        csrw pmpcfg0, t0
        LATEV t1, 0
        add  t1, t1, s0
        li   t4, 0x5a5a
        lw   t2, 0(t1)
        lw   t4, 32(t1)                 // traps: t4 keeps its value
        FOLD
        li   t0, 5                      // load access fault
        bne  s1, t0, bad
        bne  s3, a0, bad                // mtval
        li   s1, 0
        // ... and with paging off and the same pair again, the other
        // way round.
        LATEV t1, 0
        add  t1, t1, s0
        li   t2, 0x6b6b
        lw   t2, 36(t1)                 // traps
        lw   t4, 4(t1)
        FOLD
        li   t0, 5
        bne  s1, t0, bad
        addi a0, a0, 4
        bne  s3, a0, bad

        la   t0, result
        sw   s2, 0(t0)
        lw   t2, 0(t0)
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr s1, mcause
        csrr s3, mtval
        csrr t6, mepc
        addi t6, t6, 4
        csrw mepc, t6
        mret

TEST_DATA
        .balign 32
result: .word 0
        .balign 64
sdata:  .rept 16 * 48
        .word 0x7e000000 + (. - sdata) * 0x02030
        .endr
sdata_end:
