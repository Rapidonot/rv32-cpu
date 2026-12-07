// EXPECT: PASS
// REQUIRES: SMODE=1
// Fields of the supervisor-related CSRs that are not writable, and two
// rules about mstatus:
//   - MPP holds 0, 1 or 3; a write of 2 leaves it as it was;
//   - MRET to a mode below machine mode clears MPRV, MRET to machine mode
//     does not; SRET clears it.
#define CUSTOM_HANDLER
#include "directed.h"
#define EXPECT(csr, value)                                              \
        csrr a1, csr;                                                   \
        li a2, value;                                                   \
        bne a1, a2, bad
TEST_BEGIN
        li a0, -1
        csrw medeleg, a0                // no bit for ECALL from machine mode (11), nor 10, 14
        EXPECT(medeleg, 0xb3ff)
        csrw medeleg, x0
        csrw mideleg, a0                // the three supervisor interrupts
        EXPECT(mideleg, 0x222)
        csrw mie, a0
        EXPECT(mie, 0xaaa)
        EXPECT(sie, 0x222)
        csrw mideleg, x0
        EXPECT(sie, 0)                  // sie shows only what is delegated
        csrw sie, a0                    // ... and changes only that
        csrw mie, x0
        csrw mcounteren, a0
        EXPECT(mcounteren, 7)
        csrw scounteren, a0
        EXPECT(scounteren, 7)
        csrw satp, a0                   // MODE and a 22-bit page number; no ASID
        EXPECT(satp, 0x803fffff)
        csrw satp, x0
        csrw stvec, a0
        EXPECT(stvec, 0xfffffffd)
        csrw sepc, a0
        EXPECT(sepc, 0xfffffffe)
        csrw scause, a0
        EXPECT(scause, 0x8000001f)
        csrw mstatus, a0                // every writable bit; MPP = 3
        EXPECT(mstatus, 0x007e19aa)
        EXPECT(sstatus, 0x000c0122)
        csrw sstatus, x0                // clears SIE, SPIE, SPP, SUM, MXR and nothing else
        EXPECT(mstatus, 0x00721888)
        csrw mstatus, x0

        // ---- MPP
        li a0, 0x0800
        csrw mstatus, a0                // S
        li a0, 0x1000
        csrw mstatus, a0                // 2: MPP stays S (the other bits are written)
        EXPECT(mstatus, 0x0800)
        li a0, 0x1088
        csrw mstatus, a0
        EXPECT(mstatus, 0x0888)
        csrw mstatus, x0                // U
        li a0, 0x1000
        csrs mstatus, a0                // would make 2: stays U
        EXPECT(mstatus, 0)

        // ---- MPRV and the returns
        li a0, 0x7fffffff               // PMP: user mode may run the ECALL below
        csrw pmpaddr0, a0
        li a0, 0x1f
        csrw pmpcfg0, a0
        li a0, 0x21800                  // MPRV, MPP = M
        csrw mstatus, a0
        la a0, 1f
        csrw mepc, a0
        mret                            // to machine mode: MPRV stays
1:      EXPECT(mstatus, 0x20080)        // (MPP is U now, MPIE set)
        la a0, 2f
        csrw mepc, a0
        la s3, 3f
        mret                            // to user mode: MPRV cleared
2:      ecall                           // back (the handler below continues at s3)
3:      EXPECT(mstatus, 0x80)           // MPRV = 0 (MPIE and MPP = U are from the handler's MRET)
        li a0, 0x20000
        csrs mstatus, a0                // MPRV again
        li a0, 0x100
        csrc sstatus, a0                // SPP = U
        la a0, 4f
        csrw sepc, a0
        la s3, 5f
        sret                            // from machine mode to user mode: MPRV cleared
4:      ecall
5:      csrr a1, mstatus
        li a2, 0x20000
        and a1, a1, a2
        bnez a1, bad
        PASS_END
bad:    FAIL_END

        .balign 4
trap_handler:
        csrr t5, mcause
        li t6, 8
        bne t5, t6, bad                 // only the ECALLs from user mode
        csrw mepc, s3
        li t5, 0x1880                   // return to machine mode, with MPIE clear so that
        csrc mstatus, t5                // mstatus reads the same whatever MIE was
        li t5, 0x1800
        csrs mstatus, t5
        mret
TEST_DATA
