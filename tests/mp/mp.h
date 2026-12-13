// Shared scaffolding for the tests of several harts in this directory
// (scripts/run_mp.py). Each test is assembled with -DNHARTS=<n> and run on
// n harts, which all start at _start; mhartid tells them apart.
//
// MP_BEGIN leaves the hart's number in s0 and points mtvec at trap_handler,
// which by default reports FAIL testnum = 0x100 + mcause from whichever hart
// trapped (a test with its own handler defines CUSTOM_HANDLER first).
// Hart 0 ends the run: MP_PASS and MP_FAIL(n) write tohost. A hart that has
// nothing more to do goes to MP_IDLE. t5, t6 and gp belong to these macros.
#ifndef MP_H
#define MP_H

#ifndef NHARTS
#error "assemble with -DNHARTS=<n>"
#endif

#define MP_BEGIN                                                        \
        .section .text.init;                                            \
        .globl _start;                                                  \
_start:                                                                 \
        la t6, trap_handler;                                            \
        csrw mtvec, t6;                                                 \
        csrr s0, mhartid;                                               \
        li t6, NHARTS;                                                  \
        bgeu s0, t6, mp_bad_hart;

#define MP_PASS                                                         \
        li gp, 1;                                                       \
        la t5, tohost;                                                  \
        sw gp, 0(t5);                                                   \
        j .;

// testnum n: 1 to 255
#define MP_FAIL(n)                                                      \
        li gp, 2 * (n) + 1;                                             \
        la t5, tohost;                                                  \
        sw gp, 0(t5);                                                   \
        j .;

#define MP_IDLE j .;

#ifdef CUSTOM_HANDLER
#define MP_HANDLER
#else
#define MP_HANDLER                                                      \
        .balign 4;                                                      \
trap_handler:                                                           \
        csrr t5, mcause;                                                \
        addi gp, t5, 0x100;                                             \
        slli gp, gp, 1;                                                 \
        ori gp, gp, 1;                                                  \
        la t5, tohost;                                                  \
        sw gp, 0(t5);                                                   \
        j .;
#endif

#define MP_DATA                                                         \
mp_bad_hart:                                                            \
        MP_FAIL(255)                                                    \
        MP_HANDLER                                                      \
        .pushsection .tohost,"aw",@progbits;                            \
        .align 6; .globl tohost; tohost: .dword 0;                      \
        .popsection;                                                    \
        .data;                                                          \
        .align 4;

#endif
