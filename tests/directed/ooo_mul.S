// EXPECT: PASS
// Multiplications under way while others start, and behind a branch that
// was guessed wrongly. The out-of-order core (rtl_ooo/) has since the
// twenty-sixth run a multiplier of its own (rtl_ooo/ooo_mul.v): a
// pipeline of three cycles that takes a new multiplication every cycle,
// beside the divider, which still does one division at a time. What that
// can get wrong and this test is for:
//
//  - several multiplications of each kind in the pipeline at once, each
//    feeding the next, with a division going on beside them and finishing
//    in the same cycle as one of them;
//  - a multiplication whose destination is x0;
//  - multiplications behind a forward branch that is taken one time in
//    four (so guessed wrongly, by a shift register's bits), the branch's
//    operand known 0 to 5 additions late or a division late: the branch is
//    then found wrong with a multiplication in each stage of the pipeline,
//    or just starting. Those must not deliver: the registers they would
//    have written are given out again at the branch's target, to
//    instructions that wait for a division there, and what reads those
//    registers must wait with them.
//
//  - a multiplication behind a load that traps (an access fault: nothing
//    is at that address), its operand ready a few additions after a
//    division that stands before the load, the additions before the
//    load or behind it, so that the multiplication starts before the
//    trap is taken, in its cycle, or would start after it. It must not
//    deliver: by then its entry in the
//    reorder buffer belongs to one of the handler's first instructions. (With
//    three cycles it would deliver before the handler is there, and
//    nothing would notice; `make ooo-mulp` runs this with eight.)
//
// The retire trace is compared with the reference model's, so a wrong
// product, a product delivered to a register that has passed to another
// instruction, or one that never arrives all fail. (For the pipeline it
// is one more test of multiplying around branches.)
#define CUSTOM_HANDLER
#include "directed.h"

// A 16-bit shift register with feedback, in s1.
.macro STEP
        srli t0, s1, 1
        andi t1, s1, 1
        neg  t1, t1
        li   t2, 0xb400
        and  t1, t1, t2
        xor  s1, t0, t1
.endm

// What stands behind the branch.
.macro M_CHAIN                          // each product is the next one's operand
        mul    a4, s2, s3
        mulh   a5, a4, s8
        mulhsu a6, a5, a4
        mulhu  a7, a4, s8
        add    s2, s2, a4
        xor    s2, s2, a5
        add    s2, s2, a6
        xor    s2, s2, a7
.endm
.macro M_FLAT                           // four at once, operands there already
        mul    a4, s3, s8
        mulh   a5, s8, s3
        mulhsu a6, s8, s9
        mulhu  a7, s8, s9
        add    s2, s2, a4
        add    s2, s2, a5
        add    s2, s2, a6
        add    s2, s2, a7
.endm
.macro M_X0                             // nothing may come of these two
        mul    x0, s3, s8
        mulh   x0, s8, s3
        add    s2, s2, x0
        mul    a4, s2, s3
        add    s2, s2, a4
.endm
.macro M_DIV                            // the divider busy beside the pipeline
        div    a4, s8, a3
        mul    a5, s2, s3
        mulhu  a6, s8, s8
        rem    a7, s9, a3
        mul    t3, a5, a6
        add    s2, s2, a4
        add    s2, s2, a5
        add    s2, s2, a6
        add    s2, s2, a7
        add    s2, s2, t3
.endm

// One case: 12 times round, the branch taken one time in four. `late`
// additions (or, with late = 9, a division) stand between the shift
// register and the branch's operand.
.macro CASE late, body
        li   s6, 12
3:      STEP
        andi t0, s1, 3
        .if \late == 9
        li   a2, 1000
        div  t4, a2, a3                 // 142, and late
        addi t4, t4, -142
        add  t0, t0, t4
        .else
        .rept \late
        add  t0, t0, x0
        .endr
        .endif
        beqz t0, 1f
        \body
        addi s2, s2, 0x11
        // The target: these take the registers the instructions behind
        // the branch had, when the branch was taken; the first two wait
        // for a division, the third multiplies at once.
1:      div  t5, s9, a3
        add  t6, t5, s2
        mul  t4, s2, s3
        xor  s4, s4, t6
        add  s4, s4, t4
        xor  s4, s4, t5
        addi s3, s3, 3
        addi s6, s6, -1
        bnez s6, 3b
.endm

// A multiplication behind a load that traps. Its operand comes from a
// division before the load through `before` additions that stand before
// the load (the load cannot retire before them: the multiplication then
// always starts a fixed time before the trap) and `behind` additions
// that stand behind it (it then starts earlier or later than the trap
// is taken, by that many cycles).
.macro TRAPCASE before, behind
        li   a2, 1000
        div  t0, a2, a3                 // 142, and late
        mv   t1, t0
        .rept \before
        addi t1, t1, 1
        .endr
        lw   t3, 4(s10)                 // nothing there: access fault
        .rept \behind
        addi t1, t1, 1
        .endr
        mul  t2, t1, s8
        mulhu t4, t1, s9
        add  s2, s2, t2
        xor  s2, s2, t4
        // What the handler's first instructions wrote, read only here:
        // long after a product that should have been dropped would
        // have landed on one of them.
        add  s4, s4, s11
        add  s4, s4, a4
        add  s4, s4, a5
        add  s4, s4, a6
        add  s4, s4, a7
        add  s4, s4, s5
        add  s4, s4, s7
        add  s4, s4, tp
        add  s4, s4, ra
.endm

.macro ALL body
        CASE 0, \body
        CASE 1, \body
        CASE 2, \body
        CASE 3, \body
        CASE 4, \body
        CASE 5, \body
        CASE 9, \body
.endm

TEST_BEGIN
        li   s1, 0xace1
        li   s2, 0x1234
        li   s3, 0x7654321
        li   s4, 0
        li   s8, 0x87654321             // negative as a signed number
        li   s9, 0x7edcba98
        li   a3, 7
        ALL  M_CHAIN
        ALL  M_FLAT
        ALL  M_X0
        ALL  M_DIV
        // Sixteen multiplications one behind the other with nothing
        // between them, twice: the pipeline full for a while.
        li   s6, 2
6:
        .rept 4
        mul    a4, s2, s3
        mulh   a5, s2, s8
        mulhsu a6, s8, s2
        mulhu  a7, s8, s3
        xor    s2, a4, a5
        xor    s3, a6, a7
        .endr
        addi s6, s6, -1
        bnez s6, 6b
        add  s4, s4, s2
        add  s4, s4, s3
        li   s10, 0x02000000            // the timer's registers; nothing at 4 behind msip
        li   s0, 0
        li   s6, 3
7:      TRAPCASE 0, 0
        TRAPCASE 1, 0
        TRAPCASE 2, 0
        TRAPCASE 5, 0
        TRAPCASE 0, 1
        TRAPCASE 0, 2
        TRAPCASE 0, 3
        TRAPCASE 0, 4
        TRAPCASE 0, 5
        TRAPCASE 0, 6
        TRAPCASE 0, 7
        TRAPCASE 2, 1
        TRAPCASE 2, 3
        addi s6, s6, -1
        bnez s6, 7b
        li   t0, 39
        bne  s0, t0, bad
        PASS_END
bad:    FAIL_END

// Every trap here is that load's. The first instructions take the
// entries and registers of what stood behind the load; each writes a
// register of its own that nothing writes again before the case reads
// it.
        .balign 4
trap_handler:
        addi s0, s0, 1
        add  s11, s0, s2
        xor  a4, s0, s4
        slli a5, s2, 3
        sub  a6, s4, s2
        ori  a7, s0, 0x700
        add  s5, s2, s2
        xori s7, s2, 0x155
        sub  tp, s0, s4
        slli ra, s0, 7
        // (Nothing that empties the core again for a while: a CSR
        // instruction does when it retires, and a product arriving in
        // that cycle is dropped by it whatever the pipeline does.)
        .rept 12
        addi t6, t6, 1
        .endr
        csrr t5, mcause
        li   t6, 5
        bne  t5, t6, bad
        csrr t5, mepc
        addi t5, t5, 4
        csrw mepc, t5
        mret
TEST_DATA
