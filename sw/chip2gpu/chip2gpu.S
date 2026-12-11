# chip2gpu.S - the test of the chip with the CPU and the GPU (roadmap X6,
# asic/chip2_top.v, make chip2; docs/CHIP.md). Small enough for its 1 KiB
# of RAM, so no C and no stack.
#
# Sets the palette, writes a 4 x 4 texture (also read as 8 x 2) and a 4 x 3 sprite into RAM,
# has the GPU draw list.inc (a fill with depth, three triangles: shaded
# and dithered, textured, flat with a depth test; a blit, a keyed copy, a
# fill), waits for it, then reads the top-left 32 x 16 pixels back through
# the processor's bus and prints them as hex digits, a row a line, and the
# GPU's control register. On the chip that is its whole framebuffer; on the
# reference model (160 x 120) the same pixels, found with the width that
# the video device's SIZE register gives. The output must equal the
# reference model's (scripts/chip2_expected.py writes expected.txt). Ends
# by sending 0x04, which ends the board testbench's run.
        .section .text.init
        .globl _start
_start:
        li   s0, 0x10000000         # UART
        li   s1, 0x20000000         # pixels
        li   s2, 0x20040000         # GPU
        li   t0, 0x20020040         # palette: entry i = i * 0x111, a grey ramp
        li   t1, 0
        li   t2, 0x111
        li   t3, 16
1:      mul  t4, t1, t2
        sw   t4, 0(t0)
        addi t0, t0, 4
        addi t1, t1, 1
        bne  t1, t3, 1b
        # The texture: a 4 x 4 checkerboard of 9 and 12, a byte a texel.
        la   t0, tex
        li   t1, 0
1:      srli t2, t1, 2
        xor  t2, t2, t1
        andi t2, t2, 1
        slli t3, t2, 1
        add  t2, t2, t3             # 0 or 3
        addi t2, t2, 9
        add  t3, t0, t1
        sb   t2, 0(t3)
        addi t1, t1, 1
        li   t3, 16
        bne  t1, t3, 1b
        # The sprite: 4 x 3, colour (x + y) & 7, 0 (the key) where x == y.
        la   t0, sprite
        li   t1, 0                  # y
2:      li   t2, 0                  # x
1:      add  t3, t1, t2
        andi t3, t3, 7
        bne  t1, t2, 3f
        li   t3, 0
3:      sb   t3, 0(t0)
        addi t0, t0, 1
        addi t2, t2, 1
        li   t3, 4
        bne  t2, t3, 1b
        addi t1, t1, 1
        li   t3, 3
        bne  t1, t3, 2b
        # Draw.
        la   t0, list
        sw   t0, 4(s2)              # LIST
        li   t0, 1
        sw   t0, 0(s2)              # CTRL: start
1:      lw   t0, 0(s2)
        andi t0, t0, 1
        bnez t0, 1b
        # Read back: width from SIZE, 16 rows of 32.
        li   t0, 0x20020008
        lw   s3, 0(t0)
        slli s3, s3, 16
        srli s3, s3, 14             # the width, in bytes of the pixel region
        li   s4, 0                  # row
2:      mul  s5, s4, s3
        add  s5, s5, s1
        li   s6, 32
1:      lw   a0, 0(s5)
        jal  digit
        addi s5, s5, 4
        addi s6, s6, -1
        bnez s6, 1b
        li   a0, '\n'
        jal  putc
        addi s4, s4, 1
        li   t0, 16
        bne  s4, t0, 2b
        lw   a0, 0(s2)              # CTRL: 0, idle and no error
        jal  digit
        li   a0, '\n'
        jal  putc
        li   a0, 4
        jal  putc
3:      j    3b

# digit: a0's low four bits as a hex digit.
digit:  andi a0, a0, 15
        addi a0, a0, '0'
        li   t6, '9'
        ble  a0, t6, putc
        addi a0, a0, 'a' - '9' - 1
putc:   lw   t0, 0(s0)              # TXDATA: bit 31 = busy
        bltz t0, putc
        sw   a0, 0(s0)
        ret

        .balign 4
list:
#include "list.inc"

        .section .bss
        .balign 4
tex:    .space 16
sprite: .space 12
