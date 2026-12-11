// EXPECT: PASS
// The out-of-order core's data cache refills a line: a load that misses
// brings the other seven words of its line behind it, reads that belong
// to no instruction and whose answers are still on their way while the
// program goes on (docs/OOO.md, "The refill of a line"). What can go
// wrong is a store to one of those words meanwhile: an answer that was
// read before the store was written is the old word, and a cache that
// kept it would hand the old word to the next load.
//   A  the store is behind the load that misses, to word \k of the line,
//      and retires about \j / 4 cycles after it;
//   B  the store is in front of the load, waits behind a divide to
//      retire, and the load's address comes from the same divide: the
//      store retires around the cycle the refill begins;
//   C  lines of which a word was stored to before the miss (whole: the
//      cache has it; a byte: it has not);
//   D  a line where no memory is: every load there traps, also of a word
//      that a refill asked for behind another.
//   H  two lines that share a line of the cache (16 KiB apart, and 8
//      KiB for a smaller cache): the first is in the cache, a load of
//      word \k of the second misses, and a store to word \k of the first
//      retires around the cycle the answer arrives. If the answer takes
//      the line in the very cycle of the store, the store's data must
//      not land in it. (The data cache did that from the eighteenth run
//      to the twenty-second; `rsort` found it.)
// Whether a case meets its moment depends on how late the bus answers:
// hence the many cases, each on a line not touched before, and the test
// counts with wait states and with the memory model's latency as well.
// Every load's value is in the retire trace, which is compared with the
// reference model's. (For the pipeline these are more loads and stores.)
#define CUSTOM_HANDLER
#include "directed.h"

// \r = \base, but not before a divide has finished: by then everything
// before it has retired.
.macro LATE r, base
        li   a2, 1000
        li   a3, 7
        div  \r, a2, a3                 // 142
        addi \r, \r, -142
        add  \r, \r, \base
.endm

// The word the store wrote, twice, and a word beside it.
.macro LOOK k
        LATE t1, s0
        lw   t2, 4*\k(t1)
        add  s2, s2, t2
        lbu  t2, 4*\k+1(t1)
        add  s2, s2, t2
        lw   t2, 4*(\k^1)(t1)
        add  s2, s2, t2
        LATE t1, s0
        lw   t2, 4*\k(t1)
        add  s2, s2, t2
        addi s0, s0, 32
.endm

// ---- A
.macro AFTER k, j, st, off
        li   t3, 0x5a00 + \k * 16 + \j
        lw   t0, 0(s0)                  // misses: the refill begins
        .rept \j
        addi t4, t4, 1
        .endr
        \st  t3, 4*\k+\off(s0)
        add  s2, s2, t0
        LOOK \k
.endm

// ---- B
.macro AHEAD k, j, st, off
        li   a2, 1000
        li   a3, 7
        li   t3, 0x7b00 + \k * 16 + \j
        div  t0, a2, a3                 // at the head for a while
        .rept \j
        addi t4, t4, 1
        .endr
        \st  t3, 4*\k+\off(s0)
        addi t1, t0, -142
        add  t1, t1, s0
        lw   t2, 4*((\k+1)%8)(t1)       // another word of the line: misses
        add  s2, s2, t2
        LOOK \k
.endm

// ---- C
.macro BEFORE k, st, off
        li   t3, 0x3c00 + \k
        \st  t3, 4*\k+\off(s0)
        LATE t1, s0
        lw   t2, 4*((\k+3)%8)(t1)       // misses; word \k is or is not there
        add  s2, s2, t2
        LOOK \k
.endm

// ---- H: s1 = the line \d bytes behind s0's.
.macro SHARED k, j, d
        li   t1, \d
        add  s1, s0, t1
        lw   t2, 0(s0)                  // the near line, all of it, into the cache
        lw   t2, 4*\k(s0)
        LATE t1, s0
        lw   t2, 4*\k(t1)
        add  s2, s2, t2
        li   a2, 1000
        li   a3, 7
        li   t3, 0x8d00 + \k * 16 + \j
        div  t0, a2, a3                 // at the head for a while
        .rept \j
        addi t4, t4, 1
        .endr
        sw   t3, 4*\k(s0)               // a word of the near line
        addi t1, t0, -142
        add  t1, t1, s1
        lw   t2, 4*\k(t1)               // the far line's word at that place: misses
        add  s2, s2, t2
        LATE t1, s1
        lw   t2, 4*\k(t1)               // the far line's word, not the store's data
        add  s2, s2, t2
        LATE t1, s0
        lw   t2, 4*\k(t1)               // and the near line's is the store's
        add  s2, s2, t2
        addi s0, s0, 32
.endm

TEST_BEGIN
        li   s2, 0
        li   s4, 0
        li   t4, 0
        la   s0, lines
        .irp j, 0, 2, 4, 6, 8, 12, 16, 20
        .irp k, 1, 2, 3, 4, 5, 6, 7
        AFTER \k, \j, sw, 0
        AFTER \k, \j, sb, 1
        .endr
        .endr
        .irp j, 0, 4, 6, 8, 10, 12, 16, 20, 24
        .irp k, 0, 1, 2, 3, 5, 7
        AHEAD \k, \j, sw, 0
        AHEAD \k, \j, sh, 2
        .endr
        .endr
        .irp k, 0, 2, 5, 7
        BEFORE \k, sw, 0
        BEFORE \k, sb, 3
        .endr

        la   s0, near
        .irp d, 16384, 8192
        .irp j, 0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28
        .irp k, 1, 6
        SHARED \k, \j, \d
        .endr
        .endr
        .endr

        // ---- D
        li   s3, 0x8ff00100             // memory's region; nothing answers there
        .option push
        .option norvc
        lw   t2, 0(s3)                  // access fault (5)
        LATE t1, s3
        lw   t2, 4(t1)                  // and the word beside it
        add  s2, s2, t2
        lw   t2, 28(s3)
        add  s2, s2, t2
        LATE t1, s3
        lw   t2, 12(t1)
        add  s2, s2, t2
        lw   t2, 0(s3)
        .option pop
        li   t0, 6 * 5
        bne  s4, t0, bad
        PASS_END
bad:    FAIL_END

        // Each trap is counted by its cause, and the instruction skipped.
        .balign 4
trap_handler:
        csrr t5, mcause
        add  s4, s4, t5
        addi s4, s4, 1
        csrr t5, mepc
        addi t5, t5, 4
        csrw mepc, t5
        mret

TEST_DATA
        .balign 32
lines:  .rept 8 * (8 * 7 * 2 + 9 * 6 * 2 + 4 * 2 + 4)
        .word 0x11e50000 + (. - lines)
        .endr
        .balign 2048
near:   .rept 8 * 2 * 15 * 2 + 4096 + 8
        .word 0x4e000000 + (. - near)
        .endr
