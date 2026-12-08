// EXPECT: PASS
// A cache of memory's words in front of the data bus (the out-of-order
// core's, rtl_ooo/ooo_dcache.v) must never hand a load anything but what
// memory holds. The ways it could, one part each:
//   A  a store of some bytes of a word that is in the cache, read back
//      when the store has long retired (so that nothing but the cache or
//      memory can answer);
//   B  two addresses that share a line of the cache (16 KiB apart, and
//      2 KiB, 4 KiB and 8 KiB for smaller caches), one read after the
//      other, word for word and through neighbouring words;
//   C  (in ooo_dcache_race.S)
//   D  an address in memory's region where no memory is: a store and
//      loads there trap every time, however often they are tried;
//   E  a load right behind a store of some of its bytes that has not been
//      written yet.
// Every load's value is in the retire trace, which is compared with the
// reference model's. (For the pipeline, which has no such cache, these are
// more loads and stores.)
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

// ---- A
.macro PART st, off, val
        lw   t0, 0(s0)                  // the word is read: now in a cache, if there is one
        LATE t1, s0
        lw   t2, 0(t1)
        add  s2, s2, t2
        li   t3, \val
        \st  t3, \off(s0)
        LATE t1, s0
        lw   t2, 0(t1)                  // the store has retired
        add  s2, s2, t2
        lbu  t2, 1(t1)
        add  s2, s2, t2
        lh   t2, 2(t1)
        add  s2, s2, t2
        addi s0, s0, 4
.endm

// ---- B: \d bytes apart. Every load waits for a divide of its own, so
// that they reach the cache in the order written here.
.macro LLW off, base
        LATE t1, \base
        lw   t2, \off(t1)
        add  s2, s2, t2
.endm
.macro SHARE d
        li   t1, \d
        add  s1, s0, t1
        LLW  0, s0                      // the near line's first word
        LLW  4, s1                      // the far line's second
        LLW  0, s1                      // the far line's first: not the near one's
        LLW  12, s0                     // the near line again
        LLW  12, s1                     // the same word of the far one
        LLW  16, s0
        LLW  20, s0
        li   t3, 0x0badcafe
        sw   t3, 24(s1)                 // a whole word written into the far line
        LLW  16, s1
        LLW  24, s1
        LLW  24, s0                     // and the near line's word at that place
        LLW  20, s0
.endm

// ---- E: a store of one byte waits in the reorder buffer behind a
// divide; the load of its word right behind it must wait for it too,
// whether the word is in the cache (\warm: lw) or not (\warm: nop).
.macro BEHIND warm:vararg
        \warm
        li   a2, 1000
        li   a3, 7
        li   t3, 0x99
        div  t0, a2, a3                 // at the head for a while
        sb   t3, 1(s0)
        lw   t2, 0(s0)
        add  s2, s2, t2
        sh   t3, 2(s0)
        lhu  t2, 1(s0)                  // a byte of each of the two stores
        add  s2, s2, t2
        add  s2, s2, t0
        addi s0, s0, 4
.endm

TEST_BEGIN
        li   s2, 0
        li   s4, 0
        la   s0, adata
        PART sb, 0, 0x5a
        PART sb, 3, 0xa5
        PART sh, 0, 0x1234
        PART sh, 2, 0xfedc
        PART sw, 0, 0x89abcdef
        PART sb, 1, 0x81
        PART sb, 2, 0x7e

        la   s0, near
        SHARE 16384
        addi s0, s0, 32
        SHARE 8192
        addi s0, s0, 32
        SHARE 4096
        addi s0, s0, 32
        SHARE 2048

        la   s0, cdata
        .rept 4
        BEHIND lw t0, 0(s0)
        BEHIND nop
        .endr

        // ---- D
        li   s3, 0x8ff00000             // memory's region; nothing answers there
        li   t3, 0x1234
        .option push
        .option norvc
        sw   t3, 0(s3)                  // access fault (7)
        LATE t1, s3
        lw   t2, 0(t1)                  // access fault (5), and no 0x1234
        add  s2, s2, t2
        lw   t2, 0(s3)                  // again
        add  s2, s2, t2
        lw   t2, 0(s3)                  // and again
        add  s2, s2, t2
        sw   t3, 0(s3)
        lw   t2, 0(s3)
        .option pop
        li   t0, 8 + 6 + 6 + 6 + 8 + 6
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
adata:  .word 0x01020304, 0x11121314, 0x21222324, 0x31323334
        .word 0x41424344, 0x51525354, 0x61626364, 0x71727374
near:   .rept 32
        .word 0x4e000000 + (. - near)
        .endr
cdata:  .rept 64
        .word 0xc0de0000 + (. - cdata)
        .endr
        .balign 2048
far:    .rept 5120
        .word 0xfa000000 + (. - far)
        .endr
