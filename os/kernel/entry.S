# entry.S - kernel entry, trap entry and exit, context switch.

# The firmware jumps here in supervisor mode, paging off, interrupts off.
        .section .text.entry
        .globl _kernel_entry
_kernel_entry:
        la sp, _boot_stack_top
        la t0, _bss_start
        la t1, _bss_end
1:      bgeu t0, t1, 2f
        sw zero, 0(t0)
        addi t0, t0, 4
        j 1b
2:      call kmain
3:      j 3b

# The harts after the first (smp_init has the firmware start them here):
# supervisor mode, paging off, interrupts off, a0 = the hart's number. Each
# has a page of stack for its scheduler in cpu_stacks.
        .globl _kernel_entry2
_kernel_entry2:
        la sp, cpu_stacks
        addi t0, a0, 1
        slli t0, t0, 12
        add sp, sp, t0
        call kmain2
4:      j 4b

        .text
        .equ TF_SIZE, 144
        .equ TF_SEPC, 124
        .equ TF_SSTATUS, 128
        .equ TF_CPU, 132

# All traps, from user mode and from the kernel. sscratch holds the top of
# the running process's kernel stack while user code runs and zero while
# the kernel runs: that is how the entry knows which stack to use. The
# registers go into a struct trapframe on that stack.
        .balign 4
        .globl trap_entry
trap_entry:
        csrrw sp, sscratch, sp
        bnez sp, 1f
        csrrw sp, sscratch, sp      # from the kernel: carry on on its stack
1:      addi sp, sp, -TF_SIZE
        sw ra,    0(sp)
        sw gp,    8(sp)
        sw tp,   12(sp)
        sw t0,   16(sp)
        sw t1,   20(sp)
        sw t2,   24(sp)
        sw s0,   28(sp)
        sw s1,   32(sp)
        sw a0,   36(sp)
        sw a1,   40(sp)
        sw a2,   44(sp)
        sw a3,   48(sp)
        sw a4,   52(sp)
        sw a5,   56(sp)
        sw a6,   60(sp)
        sw a7,   64(sp)
        sw s2,   68(sp)
        sw s3,   72(sp)
        sw s4,   76(sp)
        sw s5,   80(sp)
        sw s6,   84(sp)
        sw s7,   88(sp)
        sw s8,   92(sp)
        sw s9,   96(sp)
        sw s10, 100(sp)
        sw s11, 104(sp)
        sw t3,  108(sp)
        sw t4,  112(sp)
        sw t5,  116(sp)
        sw t6,  120(sp)
        csrr t0, sepc
        sw t0, TF_SEPC(sp)
        csrr t1, sstatus
        sw t1, TF_SSTATUS(sp)
        # The interrupted sp: in sscratch if the trap came from user mode
        # (sstatus.SPP = 0), else this stack before the frame was pushed.
        csrrw t0, sscratch, zero    # zero: the kernel runs now
        andi t1, t1, 0x100
        bnez t1, 2f
        # From user mode: tp was the program's (saved above); the kernel's
        # is this hart's struct cpu, which trap_return left in the frame.
        lw tp, TF_CPU(sp)
        j 3f
2:      addi t0, sp, TF_SIZE
3:      sw t0, 4(sp)
        mv a0, sp
        call trap
        # falls through

# Return through the trap frame at sp.
        .globl trap_return
trap_return:
        lw t0, TF_SSTATUS(sp)
        csrw sstatus, t0
        lw t1, TF_SEPC(sp)
        csrw sepc, t1
        andi t0, t0, 0x100
        bnez t0, 1f
        addi t1, sp, TF_SIZE        # to user mode: the next trap starts with
        csrw sscratch, t1           # an empty kernel stack
        sw tp, TF_CPU(sp)           # and finds the hart it is on
1:      lw ra,    0(sp)
        lw gp,    8(sp)
        lw tp,   12(sp)
        lw t0,   16(sp)
        lw t1,   20(sp)
        lw t2,   24(sp)
        lw s0,   28(sp)
        lw s1,   32(sp)
        lw a0,   36(sp)
        lw a1,   40(sp)
        lw a2,   44(sp)
        lw a3,   48(sp)
        lw a4,   52(sp)
        lw a5,   56(sp)
        lw a6,   60(sp)
        lw a7,   64(sp)
        lw s2,   68(sp)
        lw s3,   72(sp)
        lw s4,   76(sp)
        lw s5,   80(sp)
        lw s6,   84(sp)
        lw s7,   88(sp)
        lw s8,   92(sp)
        lw s9,   96(sp)
        lw s10, 100(sp)
        lw s11, 104(sp)
        lw t3,  108(sp)
        lw t4,  112(sp)
        lw t5,  116(sp)
        lw t6,  120(sp)
        lw sp,    4(sp)
        sret

# void idle_wait(uint32_t n): a scheduler with nothing to run waits here,
# interrupts on, until one arrives (trap() ends the loop by putting 1 into
# the saved a0 when it finds sepc between the two labels) or n rounds have
# passed. Interrupts go on with the first instruction of the range and one
# that was pending is taken behind it, so none can arrive before the loop
# and be missed. WFI is a no-op on this core; the reference model with one
# hart moves its clock to the next event there.
        .globl idle_wait
        .globl idle_wait_end
idle_wait:
        csrsi sstatus, 2            # SIE
1:      wfi
        addi a0, a0, -1
        bnez a0, 1b
idle_wait_end:
        csrci sstatus, 2
        ret

# void swtch(struct context *from, struct context *to)
        .globl swtch
swtch:
        sw ra,   0(a0)
        sw sp,   4(a0)
        sw s0,   8(a0)
        sw s1,  12(a0)
        sw s2,  16(a0)
        sw s3,  20(a0)
        sw s4,  24(a0)
        sw s5,  28(a0)
        sw s6,  32(a0)
        sw s7,  36(a0)
        sw s8,  40(a0)
        sw s9,  44(a0)
        sw s10, 48(a0)
        sw s11, 52(a0)
        lw ra,   0(a1)
        lw sp,   4(a1)
        lw s0,   8(a1)
        lw s1,  12(a1)
        lw s2,  16(a1)
        lw s3,  20(a1)
        lw s4,  24(a1)
        lw s5,  28(a1)
        lw s6,  32(a1)
        lw s7,  36(a1)
        lw s8,  40(a1)
        lw s9,  44(a1)
        lw s10, 48(a1)
        lw s11, 52(a1)
        ret
