# tiny.S - the smallest program worth loading: it prints "tiny", waits for
# one byte on the UART and then sends 0x04, the byte that exit() sends last.
# For testing the bootloader where a C program would take too long to send
# (scripts/run_board.py). It replaces crt0: no stack, no C.
        .section .text.init
        .globl _start
_start:
        li   s0, 0x10000000         # UART
        li   s1, 0x10010000         # GPIO
        li   t0, 0x15
        sw   t0, 0(s1)              # LEDs 0, 2 and 4
        la   s2, text
1:      lbu  a0, 0(s2)
        beqz a0, 2f
        jal  putc
        addi s2, s2, 1
        j    1b
2:      lw   a0, 4(s0)              # RXDATA: bit 31 = empty
        bltz a0, 2b
        li   a0, 4
        jal  putc
3:      j    3b

putc:   lw   t0, 0(s0)              # TXDATA: bit 31 = busy
        bltz t0, putc
        sw   a0, 0(s0)
        ret

        .section .rodata
text:   .asciz "tiny\n"
