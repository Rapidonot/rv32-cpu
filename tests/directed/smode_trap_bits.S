// EXPECT: PASS
// REQUIRES: SMODE=1
// What supervisor and user mode may not execute, and where the traps go.
//   - user mode: MRET, SRET, WFI, SFENCE.VMA and every machine or supervisor
//     CSR are illegal instructions;
//   - supervisor mode: MRET and machine CSRs are; SRET, WFI, SFENCE.VMA and
//     satp are not, until mstatus.TSR, TW and TVM (each alone) say so;
//   - with medeleg[2] set the illegal instructions of S and U mode arrive
//     in supervisor mode (scause, sepc, stval; sstatus.SPP = where from),
//     never those of machine mode.
// Each probe is one instruction at `probe`, run in the mode in a1 (0, 1, 3)
// by the machine-mode monitor below (which uses t0, t1, s1, s4); s1 says what came of it: 0 nothing,
// 2 illegal instruction taken in machine mode, 0x102 in supervisor mode.
#define CUSTOM_HANDLER
#include "directed.h"

#define PROBE(mode, word, expect)                                       \
        li a1, mode;                                                    \
        li a2, word;                                                    \
        li a3, expect;                                                  \
        jal ra, run_probe

TEST_BEGIN
        li t0, 0x7fffffff               // PMP: everything allowed below machine mode
        csrw pmpaddr0, t0
        li t0, 0x1f
        csrw pmpcfg0, t0
        la t0, s_handler
        csrw stvec, t0

        // ---- nothing delegated
        PROBE(0, 0x30200073, 2)         // U: mret
        PROBE(0, 0x10200073, 2)         //    sret
        PROBE(0, 0x10500073, 2)         //    wfi
        PROBE(0, 0x12000073, 2)         //    sfence.vma
        PROBE(0, 0x10002573, 2)         //    csrr a0, sstatus
        PROBE(0, 0x30002573, 2)         //    csrr a0, mstatus
        PROBE(0, 0xc0002573, 2)         //    csrr a0, cycle (mcounteren = 0)
        PROBE(0, 0x00000013, 0)         //    nop
        PROBE(1, 0x30200073, 2)         // S: mret
        PROBE(1, 0x30002573, 2)         //    csrr a0, mstatus
        PROBE(1, 0x34102573, 2)         //    csrr a0, mepc
        PROBE(1, 0x10500073, 0)         //    wfi
        PROBE(1, 0x12000073, 0)         //    sfence.vma
        PROBE(1, 0x18002573, 0)         //    csrr a0, satp
        PROBE(1, 0x10002573, 0)         //    csrr a0, sstatus
        PROBE(1, 0xc0202573, 2)         //    csrr a0, instret (mcounteren = 0)
        li s7, 4
        csrw mcounteren, s7             // instret for S, not for U
        PROBE(1, 0xc0202573, 0)
        PROBE(0, 0xc0202573, 2)
        PROBE(1, 0xc0002573, 2)         //    cycle still not
        csrw scounteren, s7
        PROBE(0, 0xc0202573, 0)         // U: instret now
        PROBE(3, 0x12000073, 0)         // M: sfence.vma

        // ---- TW, TVM, TSR, one at a time
        li s7, 0x200000                 // TW
        csrs mstatus, s7
        PROBE(1, 0x10500073, 2)         // S: wfi
        PROBE(1, 0x12000073, 0)
        PROBE(3, 0x10500073, 0)         // M: wfi
        csrc mstatus, s7
        li s7, 0x100000                 // TVM
        csrs mstatus, s7
        PROBE(1, 0x12000073, 2)         // S: sfence.vma
        PROBE(1, 0x18002573, 2)         //    csrr a0, satp
        PROBE(1, 0x18051073, 2)         //    csrw satp, a0
        PROBE(1, 0x10500073, 0)
        PROBE(3, 0x18002573, 0)         // M: satp
        csrc mstatus, s7
        li s7, 0x400000                 // TSR: SRET in S is illegal (tried last, below)
        csrs mstatus, s7
        PROBE(1, 0x10200073, 2)
        csrc mstatus, s7

        // ---- illegal instructions delegated
        li s7, 4
        csrw medeleg, s7
        PROBE(0, 0x30200073, 0x102)     // U: mret, to the supervisor handler
        PROBE(1, 0x30200073, 0x102)     // S: mret
        PROBE(3, 0x00000000, 2)         // M: an illegal instruction stays in machine mode
        PROBE(0, 0x00000013, 0)
        PASS_END
bad:    FAIL_END

// Run the instruction a2 in mode a1; fail unless the outcome is a3.
run_probe:
        la t0, probe
        sw a2, 0(t0)
        fence.i
        mv s4, a1
        li s1, 0
        li t0, 0x1800
        csrc mstatus, t0
        slli t1, a1, 11
        csrs mstatus, t1                // MPP = the mode
        la t0, probe
        csrw mepc, t0
        mret
        .balign 4
probe:  nop
        ecall                           // back to machine mode (cause 8, 9 or 11)
        j bad

        .balign 4
trap_handler:
        csrr t5, mcause
        addi t6, t5, -8
        sltiu t6, t6, 4
        bnez t6, 1f                     // the ECALL after the probe
        li t6, 2
        bne t5, t6, bad
        bnez s1, bad                    // only one trap per probe
        csrr t5, mepc
        la t6, probe
        bne t5, t6, bad
        csrr t5, mtval
        bne t5, a2, bad                 // the instruction itself
        csrr t5, mstatus                // MPP = where it came from
        srli t5, t5, 11
        andi t5, t5, 3
        bne t5, s4, bad
        li s1, 2
        la t5, probe + 4
        csrw mepc, t5
        mret
1:      addi t5, t5, -8                 // the ECALL's cause says which mode the probe ran in ...
        bne t5, s4, 2f
        j 3f
2:      // ... unless the supervisor handler took the trap: it returns with
        // SRET to where sstatus.SPP says, so the mode is as before.
        j bad
3:      bne s1, a3, bad
        la t5, 4f
        csrw mepc, t5
        li t5, 0x1800
        csrs mstatus, t5                // MPP = M
        mret
4:      ret

        .balign 4
s_handler:
        csrr t5, scause
        li t6, 2
        bne t5, t6, bad
        csrr t5, sepc
        la t6, probe
        bne t5, t6, bad
        csrr t5, stval
        bne t5, a2, bad
        csrr t5, sstatus                // SPP = where it came from (0 or 1)
        srli t5, t5, 8
        andi t5, t5, 1
        bne t5, s4, bad
        li s1, 0x102
        la t5, probe + 4
        csrw sepc, t5
        sret
TEST_DATA
