// EXPECT: PASS
// Part C of ooo_dcache.S: a read on a mispredicted path that is still on
// the bus when a store to the same word, on the right path, is written.
// The read's answer is then the old word, and a cache that kept it would
// hand the old word to the next load. It takes bus wait states for the
// read to be out that long (make stall), and luck with them: hence the
// many cases, each on a word that has not been read before.
#include "directed.h"

.macro LATE r, base
        li   a2, 1000
        li   a3, 7
        div  \r, a2, a3                 // 142
        addi \r, \r, -142
        add  \r, \r, \base
.endm

// ---- C. The wrong path's read is sent about \j cycles before the branch
// is found out (as in ooo_wrong_path_load).
.macro RACE j, k
        li   a2, 1000
        li   a3, 7
        div  t0, a2, a3                 // 142, and late
        mv   t3, t0
        .rept \k
        addi t3, t3, 0
        .endr
        andi t3, t3, 1                  // 0
        add  t3, t3, s0
        mv   t1, t0
        .rept \j
        addi t1, t1, 1
        .endr
        li   t4, 0x6600 + \j * 16 + \k
        bnez t1, 1f                     // taken; never seen before
        lw   t2, 0(t3)                  // never retires; the word is in no cache yet
        j    bad
1:      sh   t4, 2(s0)                  // half of the same word
        LATE t1, s0
        lw   t2, 0(t1)                  // the store has retired
        add  s2, s2, t2
        addi s0, s0, 4
.endm

TEST_BEGIN
        li   s2, 0
        la   s0, cdata
        .rept 8
        .irp k, 0, 1, 2, 3
        .irp j, 0, 1, 2, 3, 4, 5, 6
        RACE \j, \k
        .endr
        .endr
        .endr
        PASS_END
bad:    FAIL_END
TEST_DATA
        .balign 32
cdata:  .rept 256
        .word 0xc0de0000 + (. - cdata)
        .endr
