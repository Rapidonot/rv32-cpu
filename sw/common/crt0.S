# crt0.S - startup code for C programs on the SoC.
#
# Sets the stack, installs the trap entry, clears .bss, calls main and then
# exit with main's result. Traps and interrupts save the caller-saved
# registers and call
#     uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval);
# which returns the address to resume at (libc.c has a default that reports
# the trap and stops; a program may define its own).
        .section .text.init
        .globl _start
_start:
        la sp, _stack_top
        la t0, _trap_entry
        csrw mtvec, t0
        la t0, _bss_start
        la t1, _bss_end
1:      bgeu t0, t1, 2f
        sw zero, 0(t0)
        addi t0, t0, 4
        j 1b
2:      call main
        call exit
3:      j 3b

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
