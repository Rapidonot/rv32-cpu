// Minimal bare-metal environment for the official riscv-tests bodies.
//
// The official "p" environment (third_party/riscv-tests/env/p) needs CSRs and
// trap handling. Until the core has those (ROADMAP milestone M3), this header
// provides the same macros with no privileged-mode setup. Pass/fail is still
// reported the official way: a write to the `tohost` symbol (1 = pass,
// (testnum << 1) | 1 = fail).
#ifndef _ENV_BARE_H
#define _ENV_BARE_H

#define RVTEST_RV32U  .macro init; .endm
#define RVTEST_RV64U  .macro init; .endm
#define RVTEST_RV32M  .macro init; .endm
#define RVTEST_RV64M  .macro init; .endm

#define TESTNUM gp

#define RVTEST_CODE_BEGIN                                               \
        .section .text.init;                                            \
        .align  6;                                                      \
        .globl _start;                                                  \
_start:                                                                 \
        li x1, 0;  li x2, 0;  li x3, 0;  li x4, 0;  li x5, 0;           \
        li x6, 0;  li x7, 0;  li x8, 0;  li x9, 0;  li x10, 0;          \
        li x11, 0; li x12, 0; li x13, 0; li x14, 0; li x15, 0;          \
        li x16, 0; li x17, 0; li x18, 0; li x19, 0; li x20, 0;          \
        li x21, 0; li x22, 0; li x23, 0; li x24, 0; li x25, 0;          \
        li x26, 0; li x27, 0; li x28, 0; li x29, 0; li x30, 0;          \
        li x31, 0;                                                      \
        init;

// PASS and FAIL must not define numeric local labels: fence_i.S refers to
// `2f` across TEST_PASSFAIL and would bind to a label here instead of its own.
#define RVTEST_CODE_END                                                 \
        unimp

#define RVTEST_PASS                                                     \
        fence;                                                          \
        li TESTNUM, 1;                                                  \
        la t5, tohost;                                                  \
        sw TESTNUM, 0(t5);                                              \
        j .;

#define RVTEST_FAIL                                                     \
        fence;                                                          \
        beqz TESTNUM, .;                                                \
        sll TESTNUM, TESTNUM, 1;                                        \
        or TESTNUM, TESTNUM, 1;                                         \
        la t5, tohost;                                                  \
        sw TESTNUM, 0(t5);                                              \
        j .;

#define EXTRA_DATA

#define RVTEST_DATA_BEGIN                                               \
        EXTRA_DATA                                                      \
        .pushsection .tohost,"aw",@progbits;                            \
        .align 6; .global tohost; tohost: .dword 0; .size tohost, 8;    \
        .align 6; .global fromhost; fromhost: .dword 0; .size fromhost, 8; \
        .popsection;                                                    \
        .align 4; .global begin_signature; begin_signature:

#define RVTEST_DATA_END .align 4; .global end_signature; end_signature:

#endif
