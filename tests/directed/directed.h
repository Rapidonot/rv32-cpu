// Shared scaffolding for the directed tests in this directory.
//
// Each test is one short program whose interesting part is how it ENDS: the
// first line of the file says which RESULT the run must produce, e.g.
//     // EXPECT: TRAP
// scripts/run_directed.py checks that, and also that the RTL's RESULT line
// and retire trace are identical to the reference model's (so the trap is
// taken at the same pc, and nothing after it retires).
#ifndef DIRECTED_H
#define DIRECTED_H

#define TEST_BEGIN                                                      \
        .section .text.init;                                            \
        .globl _start;                                                  \
_start:

// Reaching PASS_END writes 1 to tohost (RESULT PASS).
#define PASS_END                                                        \
        li gp, 1;                                                       \
        la t5, tohost;                                                  \
        sw gp, 0(t5);                                                   \
        j .;

// Reaching FAIL_END writes 3 to tohost (RESULT FAIL testnum=1). Put it where
// execution must never arrive.
#define FAIL_END                                                        \
        li gp, 3;                                                       \
        la t5, tohost;                                                  \
        sw gp, 0(t5);                                                   \
        j .;

#define TEST_DATA                                                       \
        .pushsection .tohost,"aw",@progbits;                            \
        .align 6; .globl tohost; tohost: .dword 0;                      \
        .popsection;                                                    \
        .data;                                                          \
        .align 4;                                                       \
data:   .word 0x11223344, 0x55667788, 0x99aabbcc, 0xddeeff00

#endif
