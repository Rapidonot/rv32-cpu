# fw_entry.S - machine-mode firmware: reset entry and trap entry.
#
# The firmware is the only code that runs in machine mode. It sets the
# machine up, starts the kernel in supervisor mode, and afterwards serves
# the kernel's calls (the legacy SBI functions, fw.c) and the two machine
# interrupts, timer and UART, which it turns into supervisor interrupts.
# It occupies the first FW_SIZE bytes of RAM, which PMP hides from
# everything below machine mode.
        .section .text.init
        .globl _start
_start:
        # Every hart starts here. Hart h has the 1 KiB of stack below
        # _fw_stack_top - 1024*h. Hart 0 sets the machine up and starts the
        # kernel; the others wait in fw_secondary until the kernel asks
        # for them (SBI_HART_START).
        csrr a0, mhartid
        la sp, _fw_stack_top
        slli t0, a0, 10
        sub sp, sp, t0
        la t0, fw_trap_entry
        csrw mtvec, t0
        csrw mscratch, sp           # the firmware's stack, for traps
        bnez a0, 3f
        la t0, _fw_bss_start
        la t1, _fw_bss_end
1:      bgeu t0, t1, 2f
        sw zero, 0(t0)
        addi t0, t0, 4
        j 1b
2:
        call fw_init                # returns the kernel's entry address
        csrw mepc, a0
        li a0, 0                    # hart 0
        mret
3:      call fw_secondary           # a0 = hart; returns where it is to start
        csrw mepc, a0
        csrr a0, mhartid
        mret

# Every trap from supervisor or user mode that is not delegated. Machine
# mode itself runs with interrupts off and must not fault; if it does the
# handler finds MPP = 3 and stops the machine.
        .balign 4
fw_trap_entry:
        csrrw sp, mscratch, sp      # sp = firmware stack, mscratch = caller's sp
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
        mv a0, sp                   # the saved registers: fw_trap may change a0
        call fw_trap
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
        csrrw sp, mscratch, sp
        mret
