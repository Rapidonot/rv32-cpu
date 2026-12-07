// EXPECT: PASS
// REQUIRES: SMODE=0
// Fields that are not writable must read back as specified. The values read
// are compared with the reference model through the trace; the important
// ones are also checked here.
#include "directed.h"
TEST_BEGIN
        li a0, -1
        csrr s1, mtvec                  // keep the handler address
        csrw mepc, a0                   // bit 0 is always zero; so is bit 1
        csrr a1, mepc                   // unless the core has the C extension
#if RVC
        li a2, 0xfffffffe
#else
        li a2, 0xfffffffc
#endif
        bne a1, a2, bad
        csrw mtvec, a0                  // mode: bit 1 is always zero
        csrr a1, mtvec
        li a2, 0xfffffffd
        bne a1, a2, bad
        csrw mtvec, s1
        csrw mcause, a0
        csrr a1, mcause
        csrw mcause, x0
        csrw mtval, a0
        csrr a1, mtval
        bne a1, a0, bad
        csrw mie, a0                    // only MEIE, MTIE, MSIE exist
        csrr a1, mie
        li a2, 0x888
        bne a1, a2, bad
        csrw mie, x0
        csrr a3, misa                   // read-only in effect: writes ignored
        csrw misa, x0
        csrr a1, misa
        bne a1, a3, bad
#if RVC
        li a2, 0x40001105               // RV32IMAC
#else
        li a2, 0x40001101               // RV32IMA
#endif
        bne a1, a2, bad
        csrw mip, a0                    // no interrupt sources: stays 0
        csrr a1, mip
        bnez a1, bad
        csrr a1, mstatus                // MPP is always 3: there is only M-mode
        li a2, 0x1800
        bne a1, a2, bad
        csrw mstatus, x0
        csrr a1, mstatus
        bne a1, a2, bad
        li a0, 0xffffff77               // everything except MIE and MPIE
        csrw mstatus, a0
        csrr a1, mstatus
        bne a1, a2, bad
        li a0, 0x80                     // MPIE alone (interrupts stay off)
        csrw mstatus, a0
        csrr a1, mstatus
        li a2, 0x1880
        bne a1, a2, bad
        csrw mstatush, a0
        csrr a1, mstatush
        bnez a1, bad
        csrw tselect, a0                // no debug triggers
        csrr a1, tselect
        bnez a1, bad
        csrw tdata1, a0
        csrr a1, tdata1
        bnez a1, bad
        csrr a1, mvendorid
        csrr a1, marchid
        csrr a1, mimpid
        csrr a1, mhartid
        bnez a1, bad
        csrr a1, mconfigptr
        PASS_END
bad:    FAIL_END
TEST_DATA
