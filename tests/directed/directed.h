// Shared scaffolding for the directed tests in this directory.
//
// The first line of each test says which RESULT the run must produce, e.g.
//     // EXPECT: PASS
// scripts/run_directed.py checks that, and also that the RTL's RESULT line
// and retire trace are identical to the reference model's.
//
// Traps: TEST_BEGIN points mtvec at a handler defined by TEST_DATA.
//   * A test that must not trap defines nothing; any trap then ends the run
//     with FAIL testnum = 0x100 + mcause.
//   * A test that must trap defines, before including this file,
//         #define EXPECT_CAUSE <mcause value>
//     and labels the instruction that traps `fault:` (or defines EXPECT_EPC
//     to the expected mepc). The handler then reports PASS if mcause and
//     mepc are as stated, FAIL testnum = 0x100 + mcause for a wrong cause
//     and FAIL testnum = 0x200 for a wrong mepc.
//   * A test that handles traps itself defines CUSTOM_HANDLER and provides
//     the label trap_handler (4-byte aligned).
// The handler uses t5, t6 and gp.
#ifndef DIRECTED_H
#define DIRECTED_H

#ifndef EXPECT_EPC
#define EXPECT_EPC fault
#endif

#define TEST_BEGIN                                                      \
        .section .text.init;                                            \
        .globl _start;                                                  \
_start:                                                                 \
        la t6, trap_handler;                                            \
        csrw mtvec, t6;                                                 \
        li t6, 0;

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

#define REPORT_GP                                                       \
        slli gp, gp, 1;                                                 \
        ori gp, gp, 1;                                                  \
        la t5, tohost;                                                  \
        sw gp, 0(t5);                                                   \
        j .;

#if defined(CUSTOM_HANDLER)
#define TRAP_HANDLER    /* the test defines trap_handler itself */
#elif defined(EXPECT_CAUSE)
#define TRAP_HANDLER                                                    \
        .balign 4;                                                      \
trap_handler:                                                           \
        csrr t5, mcause;                                                \
        addi gp, t5, 0x100;                                             \
        li t6, EXPECT_CAUSE;                                            \
        bne t5, t6, 9f;                                                 \
        li gp, 0x200;                                                   \
        csrr t5, mepc;                                                  \
        la t6, EXPECT_EPC;                                              \
        bne t5, t6, 9f;                                                 \
        PASS_END                                                        \
9:      REPORT_GP
#else
#define TRAP_HANDLER                                                    \
        .balign 4;                                                      \
trap_handler:                                                           \
        csrr t5, mcause;                                                \
        addi gp, t5, 0x100;                                             \
        REPORT_GP
#endif

#define TEST_DATA                                                       \
        TRAP_HANDLER                                                    \
        .pushsection .tohost,"aw",@progbits;                            \
        .align 6; .globl tohost; tohost: .dword 0;                      \
        .popsection;                                                    \
        .data;                                                          \
        .align 4;                                                       \
data:   .word 0x11223344, 0x55667788, 0x99aabbcc, 0xddeeff00

#endif
