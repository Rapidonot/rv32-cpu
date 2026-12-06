// EXPECT: PASS
// The six CSR instructions on mscratch, with their rd results checked here
// (and every CSR write compared with the reference model through the trace).
#include "directed.h"
TEST_BEGIN
        li a0, 0x12345678
        csrrw a1, mscratch, a0          // old value (0) -> a1
        bnez a1, bad
        csrrw a1, mscratch, x0          // reads 0x12345678, writes 0
        bne a1, a0, bad
        csrrw x0, mscratch, a0          // rd = x0: write only
        li a2, 0x0000ff00
        csrrs a1, mscratch, a2          // set bits
        bne a1, a0, bad
        li a3, 0x1234ff78
        csrrc a1, mscratch, a0          // clear bits; reads the set result
        bne a1, a3, bad
        li a3, 0x0000a900
        csrrs a1, mscratch, x0          // pure read, no write
        bne a1, a3, bad
        csrrc a1, mscratch, x0          // pure read, no write
        bne a1, a3, bad
        csrrwi a1, mscratch, 21         // immediate forms
        bne a1, a3, bad
        csrrsi a1, mscratch, 10
        li a3, 21
        bne a1, a3, bad
        csrrci a1, mscratch, 17
        li a3, 31
        bne a1, a3, bad
        csrrsi a1, mscratch, 0          // pure read
        li a3, 14
        bne a1, a3, bad
        csrrw a1, mscratch, a1          // rd == rs1
        bne a1, a3, bad
        csrr a4, mscratch
        addi a4, a4, 1                  // use the value read straight away
        li a3, 15
        bne a4, a3, bad
        csrw mscratch, a4               // back-to-back CSR instructions
        csrr a5, mscratch
        csrs mscratch, a5
        csrr a6, mscratch
        bne a6, a3, bad
        PASS_END
bad:    FAIL_END
TEST_DATA
