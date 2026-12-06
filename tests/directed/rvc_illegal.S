// EXPECT: PASS
// REQUIRES: RVC=1
// 16-bit encodings that are not RV32C instructions trap as illegal
// instructions with the 16-bit word in mtval and nothing changed. A 32-bit
// illegal instruction at 2 mod 4 reports all 32 bits.
#define CUSTOM_HANDLER
#include "directed.h"

// Execute the 16-bit word `w` (padded to 4 bytes with a c.nop that is
// skipped) and require an illegal-instruction trap with mtval = w.
#define BAD16(w)                                                        \
        la s4, 1f;                                                      \
        li s5, w;                                                       \
        .2byte w;                                                       \
        .2byte 0x0001;                                                  \
1:      li t4, 2;                                                       \
        bne s1, t4, bad;                                                \
        bne s2, s5, bad;                                                \
        li s1, 0

TEST_BEGIN
        li s0, 0
        li s1, 0
        la a0, data
        mv sp, a0
        li a1, 0x123
        mv s6, a1                       // x8-x15 hold known values throughout
        li a2, 0x123
        li a3, 0x123
        li a4, 0x123
        li a5, 0x123
        BAD16(0x0000)                   // the defined illegal instruction
        BAD16(0x0004)                   // c.addi4spn with a zero immediate, rd' = x9
        BAD16(0x2188)                   // c.fld
        BAD16(0x6188)                   // c.flw
        BAD16(0x8188)                   // quadrant 0, funct3 = 4: reserved
        BAD16(0xa188)                   // c.fsd
        BAD16(0xe188)                   // c.fsw
        BAD16(0x6101)                   // c.addi16sp with a zero immediate
        BAD16(0x6581)                   // c.lui a1 with a zero immediate
        BAD16(0x9181)                   // c.srli a1 with shamt[5] set
        BAD16(0x9585)                   // c.srai a1 with shamt[5] set
        BAD16(0x9d8d)                   // c.subw a1, a1 (RV64)
        BAD16(0x9dad)                   // c.addw a1, a1 (RV64)
        BAD16(0x9dcd)                   // reserved
        BAD16(0x9ded)                   // reserved
        BAD16(0x1582)                   // c.slli a1 with shamt[5] set
        BAD16(0x4002)                   // c.lwsp with rd = x0
        BAD16(0x8002)                   // c.jr x0
        BAD16(0x2002)                   // c.fldsp
        BAD16(0x6002)                   // c.flwsp
        BAD16(0xa002)                   // c.fsdsp
        BAD16(0xe002)                   // c.fswsp
        // Nothing was written by any of them.
        li t4, 0x123
        bne a1, t4, bad
        bne a2, t4, bad
        bne a3, t4, bad
        bne a4, t4, bad
        bne a5, t4, bad
        bne sp, a0, bad
        lw t0, 0(a0)
        li t4, 0x11223344
        bne t0, t4, bad

        // A 32-bit illegal instruction across a word boundary.
        la s4, 2f
        .2byte 0x0001                   // c.nop
bad32:  .word 0x0000007f                // at 2 mod 4
        .2byte 0x0001
2:      li t4, 2
        bne s1, t4, bad
        li t4, 0x7f
        bne s2, t4, bad
        la t4, bad32
        bne s3, t4, bad
        li t4, 23
        bne s0, t4, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr s1, mcause
        csrr s2, mtval
        csrr s3, mepc
        addi s0, s0, 1
        csrw mepc, s4
        mret
TEST_DATA
