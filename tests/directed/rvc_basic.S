// EXPECT: PASS
// REQUIRES: RVC=1
// REQUIRES: SMODE=0
// Compressed instructions: each RV32C instruction once with its result
// checked, link values (pc + 2), jumps and MRET to addresses that are 2 mod
// 4, 32-bit instructions lying across a word boundary, a trap and an
// interrupt on a compressed instruction, and the HINT encodings, which do
// nothing. (rv32uc covers the instructions too; this adds the pipeline's
// side: instruction length, alignment, mepc.)
#define CUSTOM_HANDLER
#include "directed.h"
TEST_BEGIN
        .option rvc
        li s0, 0                        // traps taken
        li s4, 0                        // where the handler resumes (0: fail)
        la a0, data                     // 0x11223344, 0x55667788, 0x99aabbcc, 0xddeeff00
        c.mv s1, a0
        bne s1, a0, bad

        // ---- arithmetic
        c.li a1, -3
        c.addi a1, 5                    // 2
        c.slli a1, 4                    // 32
        li t4, 32
        bne a1, t4, bad
        c.lui a2, 0x1f                  // 0x0001f000
        c.srli a2, 12                   // 0x1f
        li t4, 0x1f
        bne a2, t4, bad
        c.lui a3, 0xfffe1               // 0xfffe1000
        c.srai a3, 12                   // 0xffffffe1
        li t4, -31
        bne a3, t4, bad
        c.andi a3, 0x13                 // 0x01
        li t4, 1
        bne a3, t4, bad
        c.li a4, 20
        c.li a5, 6
        c.mv a2, a4
        c.sub a2, a5                    // 14
        c.mv a3, a4
        c.xor a3, a5                    // 18
        c.or a4, a5                     // 22
        c.li a1, 20
        c.and a1, a5                    // 4
        c.add a1, a2                    // 18
        bne a1, a3, bad
        li t4, 22
        bne a4, t4, bad
        li t3, 100
        c.add t3, a4                    // any register
        li t5, 122
        bne t3, t5, bad
        c.mv t3, a4
        bne t3, t4, bad

        // ---- stack pointer forms and memory
        c.mv sp, a0
        c.addi4spn a3, sp, 8
        addi t4, a0, 8
        bne a3, t4, bad
        c.addi16sp sp, 32
        c.addi16sp sp, -48
        addi t4, a0, -16
        bne sp, t4, bad
        c.addi16sp sp, 16               // sp = data again
        c.lw a4, 4(a0)                  // 0x55667788
        c.sw a4, 8(a0)
        c.lwsp t0, 8(sp)
        bne t0, a4, bad
        c.swsp t0, 12(sp)
        c.lw a5, 12(a0)
        c.addi a5, 1                    // load-use into a compressed instruction
        addi t4, a4, 1
        bne a5, t4, bad

        // ---- jumps and branches
        c.li a1, 0
        c.j 1f
        c.addi a1, 1                    // skipped
1:      c.beqz a1, 2f                   // taken
        c.addi a1, 2
2:      c.bnez a1, lbad                 // not taken
        c.addi a1, 1
        c.bnez a1, 3f                   // taken
lbad:   j bad
3:      c.beqz a1, lbad                 // not taken
        .balign 4
        c.nop                           // the c.jal is at 2 mod 4
        c.jal 4f
jal_ret:
        c.j 5f
4:      la t4, jal_ret                  // link = pc + 2
        bne ra, t4, bad
        c.jr ra
        j bad
5:      la t0, 6f
        c.jalr t0
jalr_ret:
        c.j 7f
6:      la t4, jalr_ret
        bne ra, t4, bad
        ret
7:
        // ---- 32-bit instructions across word boundaries
        .balign 4
        c.nop
        lui t0, 0x12345                 // each of these lies across a boundary
        addi t0, t0, 0x678
        xori t1, t0, 0x7ff
        jal t2, 8f                      // a 32-bit jump from 2 mod 4
j32_ret:
        .word 0                         // never executed
        .balign 4
        c.nop
8:      la t4, j32_ret                  // ... to 2 mod 4, link = pc + 4
        bne t2, t4, bad
        li t4, 0x12345678
        bne t0, t4, bad
        li t4, 0x12345187
        bne t1, t4, bad
        li t0, 5
        bne t0, x0, 9f                  // a 32-bit branch to 2 mod 4
        j bad
        .balign 4
        c.nop
9:      addi t0, t0, 0x700              // 32 bits, across the boundary, first after a jump
        li t4, 0x705
        bne t0, t4, bad

        // ---- mepc and MRET with bit 1 set
        la t0, 10f
        csrw mepc, t0
        csrr t1, mepc
        bne t0, t1, bad                 // bit 1 is kept
        li a1, 0
        mret
        c.addi a1, 1                    // skipped
        .balign 4
        c.addi a1, 1                    // skipped
10:     bnez a1, bad

        // ---- a trap on a compressed instruction
        la s4, 11f
        li a1, 7
        .balign 4
        c.nop
brk:    c.ebreak
        c.li a1, 9                      // skipped by the handler
11:     li t4, 7
        bne a1, t4, bad
        li t4, 3
        bne s1, t4, bad                 // mcause
        bnez s2, bad                    // mtval
        la t4, brk
        bne s3, t4, bad                 // mepc: the c.ebreak, at 2 mod 4

        // ---- an interrupt on a compressed instruction
        li t6, 0x02000000               // msip
        li t5, 8
        csrw mie, t5
        csrsi mstatus, 8
        li a1, 1
        li s4, 0                        // the handler returns to mepc
        .balign 4
        c.nop
        sw a1, 0(t6)                    // 32 bits, so `here` is at 2 mod 4
here:   c.addi a1, 1                    // <- interrupted, then executed once
        li t4, 2
        bne a1, t4, bad
        la t4, here
        bne s3, t4, bad
        li t4, 0x80000003
        bne s1, t4, bad

        // ---- HINTs: legal, and nothing happens
        li a1, 0x55
        .2byte 0x0005                   // c.nop with a non-zero immediate (c.addi x0, 1)
        .2byte 0x4015                   // c.li x0, 5
        .2byte 0x6015                   // c.lui x0, 5
        .2byte 0x802e                   // c.mv x0, a1
        .2byte 0x902e                   // c.add x0, a1
        .2byte 0x0016                   // c.slli x0, 5
        .2byte 0x0582                   // c.slli a1, 0
        .2byte 0x8181                   // c.srli a1, 0
        .2byte 0x8581                   // c.srai a1, 0
        .2byte 0x0581                   // c.addi a1, 0
        li t4, 0x55
        bne a1, t4, bad
        li t4, 2
        bne s0, t4, bad                 // one exception, one interrupt
        PASS_END
bad:    FAIL_END

        .balign 4
        .option norvc
trap_handler:
        csrr s1, mcause
        csrr s2, mtval
        csrr s3, mepc
        addi s0, s0, 1
        bltz s1, 1f
        beqz s4, bad
        csrw mepc, s4
        mret
1:      sw x0, 0(t6)
        mret
TEST_DATA
