# chipcheck.S - a self-checking program small enough for the chip's 512
# bytes of RAM (asic/chip_top.v, make chip): it runs a signature through
# every kind of instruction of RV32IMAC (the assembler compresses what it
# can), a trap and its return, CSRs, and loads and stores of every width,
# aligned and not, and prints the signature as it goes. Its expected output
# is the reference model's (scripts/chip_expected.py writes expected.txt).
# Ends by sending 0x04, which ends the board testbench's run. No C, no
# stack: the RAM is too small for crt0 and the library.
        .section .text.init
        .globl _start
_start:
        li   s0, 0x10000000         # UART
        li   s1, 0x10010000         # GPIO
        la   t0, trap
        csrw mtvec, t0
        li   s3, 0x12345678         # the signature
        li   s4, 0                  # iteration
        la   s5, buf
loop:
        # Multiplier and divider, signed and unsigned, with the signature
        # and a constant.
        li   t1, 0x9e3779b1
        mul  t2, s3, t1
        mulh t3, s3, t1
        mulhu t4, s3, t1
        mulhsu t5, s3, t1
        xor  s3, s3, t2
        add  s3, s3, t3
        sub  s3, s3, t4
        xor  s3, s3, t5
        ori  t1, s3, 1
        srli t1, t1, 7
        div  t2, s3, t1
        divu t3, s3, t1
        rem  t4, s3, t1
        remu t5, s3, t1
        add  s3, s3, t2
        xor  s3, s3, t3
        sub  s3, s3, t4
        add  s3, s3, t5
        # Shifts by the signature's own low bits, and comparisons.
        andi t1, s4, 31
        sll  t2, s3, t1
        srl  t3, s3, t1
        sra  t4, s3, t1
        or   t2, t2, t3
        xor  s3, s3, t2
        and  t4, t4, s3
        add  s3, s3, t4
        slt  t2, s3, t3
        sltu t3, s3, t3
        slti t4, s3, -5
        sltiu t5, s3, 2047
        add  t2, t2, t3
        add  t2, t2, t4
        add  t2, t2, t5
        slli t2, t2, 3
        xor  s3, s3, t2
        srai t3, s3, 13
        add  s3, s3, t3
        # Branches of every kind, each adding a bit.
        mv   t2, zero
        blt  s3, t1, 1f
        addi t2, t2, 1
1:      bge  s3, t1, 1f
        addi t2, t2, 2
1:      bltu s3, t1, 1f
        addi t2, t2, 4
1:      bgeu s3, t1, 1f
        addi t2, t2, 8
1:      beq  t2, t1, 1f
        addi t2, t2, 16
1:      bne  t2, t1, 1f
        addi t2, t2, 32
1:      add  s3, s3, t2
        # Stores of every width into the buffer at an offset from the
        # signature, loads back of every width, one word misaligned.
        andi t1, s3, 12
        add  t1, s5, t1
        sw   s3, 0(t1)
        sh   s4, 6(t1)
        sb   s3, 9(t1)
        mv   t2, zero
        li   t3, 0                  # every byte offset, every width
4:      add  t4, t1, t3
        lb   t5, 0(t4)
        lbu  t6, 1(t4)
        lh   a2, 0(t4)              # misaligned at offset 1 and 3
        lhu  a3, 2(t4)
        lw   a4, 0(t4)              # misaligned at offsets 1 to 3
        add  t2, t2, t5
        xor  t2, t2, t6
        add  t2, t2, a2
        xor  t2, t2, a3
        add  t2, t2, a4
        slli t2, t2, 1
        addi t3, t3, 1
        andi t5, t3, 4
        beqz t5, 4b
        slli t3, t2, 5
        srli t4, t2, 27
        or   t2, t3, t4
        xor  s3, s3, t2
        # A CSR, and a trap every fourth time round.
        csrrw t2, mscratch, s3
        add  s3, s3, t2
        andi t1, s4, 3
        bnez t1, 1f
        ecall                       # trap adds mcause and mepc's low bits
        li   t1, 0x0ffffffc         # a load from nowhere: an access fault
        and  t1, s3, t1             # whose mtval is the address
        lui  t2, 0x40000
        or   t1, t1, t2
        lw   t2, 0(t1)
1:      addi s4, s4, 1
        andi t1, s4, 7
        bnez t1, 2f
        mv   a1, s3
        jal  hex
2:      li   t1, 48
        blt  s4, t1, loop
        sw   s3, 0(s1)              # the low bits on the LEDs
        li   a0, 4
        jal  putc
3:      j    3b

        .balign 4                   # mtvec's low bits are its mode
trap:   csrr t1, mcause
        csrr t2, mepc
        add  s3, s3, t1
        andi t2, t2, 0xff
        xor  s3, s3, t2
        csrr t2, mtval
        add  s3, s3, t2
        csrr t2, mepc
        addi t2, t2, 4
        csrw mepc, t2
        mret

# hex: a1 as eight hex digits and a newline. Uses a0, t0, t5, t6, s6.
hex:    mv   s6, ra
        li   t5, 8
1:      srli a0, a1, 28
        slli a1, a1, 4
        addi a0, a0, '0'
        li   t6, '9'
        ble  a0, t6, 2f
        addi a0, a0, 'a' - '9' - 1
2:      jal  putc
        addi t5, t5, -1
        bnez t5, 1b
        li   a0, '\n'
        jal  putc
        jr   s6

putc:   lw   t0, 0(s0)              # TXDATA: bit 31 = busy
        bltz t0, putc
        sw   a0, 0(s0)
        ret

        .section .bss
        .balign 4
buf:    .space 32
