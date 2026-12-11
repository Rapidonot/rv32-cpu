// EXPECT: PASS
// The out-of-order core's stride prefetcher (docs/OOO.md, "The
// prefetcher"): an instruction whose accesses step by the same amount
// has the line sixteen steps ahead fetched before it gets there. Its
// reads belong to no instruction, like those of any refill, and nothing
// here can see that they were made; what can go wrong is
//  - a prefetched word that a store has changed meanwhile, kept and
//    handed to a later load (parts C and D: the stores go to the very
//    lines being fetched ahead);
//  - a read under the wrong address: the address ahead is not
//    translated, so the line fetched is the one at its place in the
//    page of the access itself, and only if the address ahead is in
//    that page (tests/directed/smode_prefetch.S, where the two differ).
//   A  loads by one instruction, steps of 4 to 1024 bytes, up and down;
//   B  stores by one instruction (words, halves, bytes), read back;
//   C  a copy: a load and a store, each with its own steps, read back;
//   D  a walk of loads and, in every round, a store to the line 15, 16
//      or 17 steps ahead, before or behind the load, the load's address
//      held back by a divide or not; then everything read back;
//   E  down to the first word of memory (the program itself);
//   F  steps that change: three of one, then another, and two
//      instructions that share the table's entry.
// Every load's value is in the retire trace, which is compared with the
// reference model's. (For the pipeline these are more loads and stores.)
// About 16,000 instructions: every directed test must end within
// 100,000 cycles on the pipeline with wait states too.
#include "directed.h"

// \n accesses by one instruction, \step bytes apart, from s0.
.macro WALK op, step, n
        li   s1, \n
1:      \op  t0, 0(s0)
        add  s2, s2, t0
        addi s0, s0, \step
        addi s1, s1, -1
        bnez s1, 1b
.endm

// The same, the value stored being the count.
.macro FILL op, step, n
        li   s1, \n
1:      \op  s1, 0(s0)
        addi s0, s0, \step
        addi s1, s1, -1
        bnez s1, 1b
.endm

// ---- C: \n words from s0 to s3.
.macro COPY step, dstep, n
        li   s1, \n
1:      lw   t0, 0(s0)
        add  t0, t0, s1
        sw   t0, 0(s3)
        addi s0, s0, \step
        addi s3, s3, \dstep
        addi s1, s1, -1
        bnez s1, 1b
.endm

// ---- D: the store is to word \k of the line \d steps of 32 ahead;
// the load reads that word of its own line, stored \d rounds before.
.macro RACE_BEHIND d, k, st, n
        li   s1, \n
1:      lw   t0, 4*\k(s0)
        add  s2, s2, t0
        \st  s1, 32*\d+4*\k(s0)
        addi s0, s0, 32
        addi s1, s1, -1
        bnez s1, 1b
.endm

// The store first, retiring when the divide does; the load's address
// comes from the divide.
.macro RACE_AHEAD d, k, st, j, n
        li   s1, \n
        li   a2, 1000
        li   a3, 7
1:      div  t1, a2, a3                 // 142
        \st  s1, 32*\d+4*\k(s0)
        .rept \j
        addi t4, t4, 1
        .endr
        addi t1, t1, -142
        add  t1, t1, s0
        lw   t0, 4*\k(t1)
        add  s2, s2, t0
        addi s0, s0, 32
        addi s1, s1, -1
        bnez s1, 1b
.endm

TEST_BEGIN
        li   s2, 0
        li   t4, 0

        // ---- A
        la   s0, area
        WALK lw, 4, 40
        WALK lw, 12, 30
        WALK lw, 32, 40
        WALK lhu, 36, 20
        WALK lw, 64, 30
        WALK lbu, 100, 20
        WALK lw, 256, 20
        WALK lw, 1024, 10
        WALK lw, -32, 40
        WALK lw, -4, 30
        WALK lb, -68, 20
        WALK lw, -512, 10

        // ---- B
        la   s0, area2
        FILL sw, 4, 50
        FILL sw, 32, 40
        FILL sh, 6, 30
        FILL sb, 1, 40
        FILL sw, 96, 20
        FILL sw, -32, 30
        FILL sb, -9, 30
        la   s0, area2
        WALK lw, 4, 300
        la   s0, area2
        WALK lw, 32, 100

        // ---- C
        la   s0, area
        la   s3, area3
        COPY 4, 4, 60
        COPY 32, 4, 30
        COPY 4, 32, 30
        COPY 64, 64, 20
        COPY -32, 32, 30
        COPY 32, -32, 30
        la   s0, area3
        WALK lw, 4, 250
        la   s0, area3
        WALK lw, 28, 100

        // ---- D (every round on lines nothing has touched but its own
        // stores, 15 to 17 rounds before)
        la   s0, area4
        .irp d, 15, 16, 17
        .irp k, 0, 3, 7
        RACE_BEHIND \d, \k, sw, 12
        .endr
        RACE_BEHIND \d, 5, sb, 12
        .irp j, 0, 2, 5
        RACE_AHEAD \d, 2, sw, \j, 12
        RACE_AHEAD \d, 6, sh, \j, 12
        .endr
        .endr
        la   s0, area4
        WALK lw, 4, 400

        // ---- E
        li   s0, 0x80000000 + 64 * 39
        WALK lw, -64, 40                // the last is the first word of memory
        li   s0, 0x80000000 + 4 * 99
        WALK lw, -4, 100
        li   s0, 0x80000000 + 100 * 19
        WALK lbu, -100, 20
        li   s0, 0x80000000 + 32 * 39
        WALK lw, -32, 40
        la   s0, area
        addi s0, s0, 1024
        WALK lw, -32, 33                // and down to the first word of the data

        // ---- F
        la   s0, area
        li   s3, 12
2:      WALK lw, 32, 3
        WALK lw, -64, 1
        WALK lw, 96, 4
        WALK lw, 4, 2
        addi s3, s3, -1
        bnez s3, 2b
        // Two loads 32 bytes of code apart: the table has sixteen
        // entries by the address's low bits, and these two share one.
        la   s0, area
        la   s3, area3
        addi s3, s3, 1024               // 60 steps of 8 down from here
        li   s1, 60
        .option push
        .option norvc
        .balign 4
3:      lw   t0, 0(s0)                  // steps of 32
        add  s2, s2, t0
        addi s0, s0, 32
        addi t4, t4, 1
        addi t4, t4, 1
        addi t4, t4, 1
        addi t4, t4, 1
        addi t4, t4, 1
        lw   t0, 0(s3)                  // steps of -8, from the same entry
        add  s2, s2, t0
        addi s3, s3, -8
        addi s1, s1, -1
        bnez s1, 3b
        .option pop
        PASS_END

TEST_DATA
        .balign 4096
area:   .rept 4096
        .word 0x5ead0000 + (. - area)
        .endr
area2:  .rept 4096
        .word 0x6ead0000 + (. - area2)
        .endr
area3:  .rept 4096
        .word 0x7ead0000 + (. - area3)
        .endr
area4:  .rept 4096
        .word 0x0ead0000 + (. - area4)
        .endr
