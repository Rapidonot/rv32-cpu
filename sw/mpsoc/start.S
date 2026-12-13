# start.S - startup for sw/mpsoc: every hart begins here.
#
# Hart h gets the 4 KiB of stack below _stack_top - 4096*h. Hart 0 clears
# .bss and then lets the others go (the word `started`, in .data so that
# clearing .bss does not touch it); all of them then call
#     void hart_main(uint32_t hart);
# Traps and interrupts save the caller-saved registers on the hart's own
# stack and call trap_handler(mcause, mepc, mtval), as sw/common/crt0.S
# does.
        .section .text.init
        .globl _start
_start:
        csrr a0, mhartid
        la sp, _stack_top
        slli t0, a0, 12
        sub sp, sp, t0
        la t0, _trap_entry
        csrw mtvec, t0
        la t2, started
        bnez a0, 3f
        la t0, _bss_start
        la t1, _bss_end
1:      bgeu t0, t1, 2f
        sw zero, 0(t0)
        addi t0, t0, 4
        j 1b
2:      li t0, 1
        sw t0, 0(t2)
3:      lw t0, 0(t2)
        beqz t0, 3b
        call hart_main
4:      wfi
        j 4b

        .balign 4
_trap_entry:
        addi sp, sp, -64
        sw ra,  0(sp)
        sw t0,  4(sp)
        sw t1,  8(sp)
        sw t2, 12(sp)
        sw a0, 16(sp)
        sw a1, 20(sp)
        sw a2, 24(sp)
        sw a3, 28(sp)
        sw a4, 32(sp)
        sw a5, 36(sp)
        sw a6, 40(sp)
        sw a7, 44(sp)
        sw t3, 48(sp)
        sw t4, 52(sp)
        sw t5, 56(sp)
        sw t6, 60(sp)
        csrr a0, mcause
        csrr a1, mepc
        csrr a2, mtval
        call trap_handler
        csrw mepc, a0
        lw ra,  0(sp)
        lw t0,  4(sp)
        lw t1,  8(sp)
        lw t2, 12(sp)
        lw a0, 16(sp)
        lw a1, 20(sp)
        lw a2, 24(sp)
        lw a3, 28(sp)
        lw a4, 32(sp)
        lw a5, 36(sp)
        lw a6, 40(sp)
        lw a7, 44(sp)
        lw t3, 48(sp)
        lw t4, 52(sp)
        lw t5, 56(sp)
        lw t6, 60(sp)
        addi sp, sp, 64
        mret

        .data
        .balign 4
        .globl started
started: .word 0
