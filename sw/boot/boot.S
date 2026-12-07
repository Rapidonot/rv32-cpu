# boot.S - the UART bootloader in the boot ROM (soc/soc_bootrom.v, at
# 0x0001_0000). The core starts here when the SoC is built with BOOT_ROM = 1,
# as it is for the board.
#
# It prints "boot\n" and waits for a frame on the UART:
#
#     "RV32"   four bytes
#     length   of the program in bytes, 32 bits, low byte first
#     program  that many bytes, stored from 0x8000_0000 on
#     sum      the sum of the program's bytes, 32 bits, low byte first
#
# and answers with one letter and a newline:
#
#     K  loaded; the program is started at 0x8000_0000
#     S  the length is zero or more than the RAM holds
#     C  the sum does not match
#     T  no byte for about 0.4 s in the middle of a frame (at 27 MHz)
#
# After S, C and T it waits for the next frame. Bytes in front of "RV32" are
# ignored. scripts/upload.py is the other end.
#
# LEDs (GPIO outputs): 0x01 while waiting, 0x03 while a program arrives,
# 0x00 when the program is started.
#
# The ROM can only be executed, not read as data, and no RAM is used before
# the program is stored: everything is in registers. Plain RV32I, so that it
# runs on every configuration of the core.

#define UART      0x10000000    /* +0 TXDATA (bit 31 busy), +4 RXDATA (bit 31 empty) */
#define GPIO      0x10010000
#define RAM       0x80000000
#ifndef RAM_BYTES
#error "RAM_BYTES must be defined: the size of the SoC's RAM"
#endif
#ifndef TIMEOUT_LOOPS
#define TIMEOUT_LOOPS 0x200000  /* about five clock cycles each */
#endif

        .section .text
        .globl _start
_start:
        li   s0, UART
        li   s1, GPIO
        li   a0, 'b'
        jal  putc
        li   a0, 'o'
        jal  putc
        li   a0, 'o'
        jal  putc
        li   a0, 't'
        jal  putc
answer_nl:
        li   a0, '\n'
        jal  putc

wait_frame:
        li   t0, 1
        sw   t0, 0(s1)
first:  lw   a0, 4(s0)                  # no timeout in front of a frame
        bltz a0, first
        andi a0, a0, 0xff
magic0: li   t0, 'R'
        bne  a0, t0, first
        jal  getc
        li   t0, 'V'
        bne  a0, t0, magic0             # perhaps this byte starts the magic
        jal  getc
        li   t0, '3'
        bne  a0, t0, magic0
        jal  getc
        li   t0, '2'
        bne  a0, t0, magic0

        li   t0, 3
        sw   t0, 0(s1)
        jal  get32
        mv   s2, a1                     # length
        li   a0, 'S'
        beqz s2, answer
        li   t0, RAM_BYTES
        bgtu s2, t0, answer

        li   s3, RAM                    # where the next byte goes
        add  s4, s3, s2                 # end
        li   s5, 0                      # sum
store:  jal  getc
        sb   a0, 0(s3)
        add  s5, s5, a0
        addi s3, s3, 1
        bne  s3, s4, store

        jal  get32
        li   a0, 'C'
        bne  a1, s5, answer

        li   a0, 'K'
        jal  putc
        li   a0, '\n'
        jal  putc
sent:   lw   t0, 0(s0)                  # let the last byte leave first
        bltz t0, sent
        sw   zero, 0(s1)
        li   t0, RAM
        jr   t0

answer: jal  putc                       # the letter in a0, then a newline
        j    answer_nl

# Send the byte in a0. Uses t0.
putc:   lw   t0, 0(s0)
        bltz t0, putc
        sw   a0, 0(s0)
        ret

# Receive a byte into a0, or give up after TIMEOUT_LOOPS polls. Uses t1.
getc:   li   t1, TIMEOUT_LOOPS
1:      lw   a0, 4(s0)
        bgez a0, 2f
        addi t1, t1, -1
        bnez t1, 1b
        li   a0, 'T'
        j    answer
2:      andi a0, a0, 0xff
        ret

# Receive 32 bits, low byte first, into a1. Uses a0, a2, t0, t1, s6.
get32:  mv   s6, ra
        li   a1, 0
        li   a2, 0
1:      jal  getc
        sll  a0, a0, a2
        or   a1, a1, a0
        addi a2, a2, 8
        li   t0, 32
        bne  a2, t0, 1b
        jr   s6
