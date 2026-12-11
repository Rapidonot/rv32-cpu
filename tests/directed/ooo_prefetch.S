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

// ---- D: the store is to word \k of the line \d steps of 32 ahead.
.macro RACE_BEHIND d, k, st, n
        li   s1, \n
1:      lw   t0, 0(s0)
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
        lw   t0, 0(t1)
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
        WALK lw, 4, 200
        WALK lw, 12, 100
        WALK lw, 32, 100
        WALK lhu, 36, 60
        WALK lw, 64, 80
        WALK lbu, 100, 60
        WALK lw, 256, 40
        WALK lw, 1024, 12
        WALK lw, -32, 100
        WALK lw, -4, 100
        WALK lb, -68, 60
        WALK lw, -512, 20

        // ---- B
        la   s0, area2
        FILL sw, 4, 150
        FILL sw, 32, 100
        FILL sh, 6, 100
        FILL sb, 1, 100
        FILL sw, 96, 60
        FILL sw, -32, 80
        FILL sb, -9, 100
        la   s0, area2
        WALK lw, 4, 2500
        la   s0, area2
        WALK lw, 32, 320

        // ---- C
        la   s0, area
        la   s3, area3
        COPY 4, 4, 300
        COPY 32, 4, 100
        COPY 4, 32, 100
        COPY 64, 64, 60
        COPY -32, 32, 100
        COPY 32, -32, 100
        la   s0, area3
        WALK lw, 4, 2000
        la   s0, area3
        WALK lw, 28, 500

        // ---- D
        .irp d, 15, 16, 17
        la   s0, area                   // the cache's lines taken by others
        WALK lw, 32, 512
        la   s0, area4
        .irp k, 0, 3, 7
        RACE_BEHIND \d, \k, sw, 40
        .endr
        RACE_BEHIND \d, 5, sb, 40
        .irp j, 0, 1, 2, 3, 5, 8
        RACE_AHEAD \d, 2, sw, \j, 24
        RACE_AHEAD \d, 6, sh, \j, 24
        .endr
        .endr
        la   s0, area4
        WALK lw, 4, 3700
        WALK lw, -32, 300

        // ---- E
        li   s0, 0x80000000 + 64 * 60
        WALK lw, -64, 61                // the last is the first word of memory
        li   s0, 0x80000000 + 4 * 300
        WALK lw, -4, 301
        li   s0, 0x80000000 + 100 * 30
        WALK lbu, -100, 31
        li   s0, 0x80000000 + 32 * 80
        WALK lw, -32, 81
        // (Stores there would overwrite the program; a store's walk down
        // to the first word of the data instead.)
        la   s0, area
        addi s0, s0, 1024
        WALK lw, -32, 33

        // ---- F
        la   s0, area
        li   s3, 30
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
        addi s3, s3, 2047
        addi s3, s3, 1                  // 200 steps of 8 down from here
        li   s1, 200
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
