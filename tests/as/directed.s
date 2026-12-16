# What os/bin/as.c knows and rcc's assembly of this repository's C files
# does not show (scripts/as_test.py, make as-test): every instruction and
# directive of as.c at least once (the test checks that against as.c's
# tables), branches out of reach in both directions and at the edges of
# reach, numeric labels used several times, every register name, constants
# at the edges of their fields. Assembled by as.c and by the GNU assembler;
# the bytes must be the same. Written for as.c's grammar: a label alone on
# its line, no relocation operators. Never run: only its bytes matter.
#
# Backwards the edge of a branch's reach is tried to the instruction (4096
# bytes behind is one instruction, 4100 is two). Forwards it is not, and
# the forward branches here are clearly in reach or clearly out of it: at
# the edge the GNU assembler keeps the two-instruction form where one would
# reach (it starts from a guess and does not always come back from it; seen
# with this file's first version, 2026-12-16), and as.c takes the one. Both
# are right programs, but not the same bytes.
	.option nopic
	.text
	.globl main
	.type main, @function
main:
	add a0, a1, a2
	sub a0, a1, a2
	sll a0, a1, a2
	slt a0, a1, a2
	sltu a0, a1, a2
	xor a0, a1, a2
	srl a0, a1, a2
	sra a0, a1, a2
	or a0, a1, a2
	and a0, a1, a2
	mul a0, a1, a2
	mulh a0, a1, a2
	mulhsu a0, a1, a2
	mulhu a0, a1, a2
	div a0, a1, a2
	divu a0, a1, a2
	rem a0, a1, a2
	remu a0, a1, a2
	add x0, x1, x2
	add x3, x4, x5
	add x6, x7, x8
	add x9, x10, x11
	add x12, x13, x14
	add x15, x16, x17
	add x18, x19, x20
	add x21, x22, x23
	add x24, x25, x26
	add x27, x28, x29
	add x30, x31, fp
	sub zero, ra, sp
	sub gp, tp, t0
	sub t1, t2, s0
	sub s1, a0, a1
	sub a2, a3, a4
	sub a5, a6, a7
	sub s2, s3, s4
	sub s5, s6, s7
	sub s8, s9, s10
	sub s11, t3, t4
	sub t5, t6, zero
	addi t0, t1, -2048
	addi t0, t1, 2047
	addi t0, t1, -1
	addi t0, t1, 0
	addi t0, t1, 0x7ff
	addi t0, t1, 1
	slti t0, t1, -2048
	slti t0, t1, 2047
	slti t0, t1, -1
	slti t0, t1, 0
	slti t0, t1, 0x7ff
	slti t0, t1, 1
	sltiu t0, t1, -2048
	sltiu t0, t1, 2047
	sltiu t0, t1, -1
	sltiu t0, t1, 0
	sltiu t0, t1, 0x7ff
	sltiu t0, t1, 1
	xori t0, t1, -2048
	xori t0, t1, 2047
	xori t0, t1, -1
	xori t0, t1, 0
	xori t0, t1, 0x7ff
	xori t0, t1, 1
	ori t0, t1, -2048
	ori t0, t1, 2047
	ori t0, t1, -1
	ori t0, t1, 0
	ori t0, t1, 0x7ff
	ori t0, t1, 1
	andi t0, t1, -2048
	andi t0, t1, 2047
	andi t0, t1, -1
	andi t0, t1, 0
	andi t0, t1, 0x7ff
	andi t0, t1, 1
	slli s2, s3, 0
	slli s2, s3, 1
	slli s2, s3, 17
	slli s2, s3, 31
	srli s2, s3, 0
	srli s2, s3, 1
	srli s2, s3, 17
	srli s2, s3, 31
	srai s2, s3, 0
	srai s2, s3, 1
	srai s2, s3, 17
	srai s2, s3, 31
	lb a0, 0(sp)
	lb a1, -4(s0)
	lb ra, 2047(sp)
	lb t6, -2048(a5)
	lb t0, (a0)
	lb a3, 16(a3)
	lh a0, 0(sp)
	lh a1, -4(s0)
	lh ra, 2047(sp)
	lh t6, -2048(a5)
	lh t0, (a0)
	lh a3, 16(a3)
	lw a0, 0(sp)
	lw a1, -4(s0)
	lw ra, 2047(sp)
	lw t6, -2048(a5)
	lw t0, (a0)
	lw a3, 16(a3)
	lbu a0, 0(sp)
	lbu a1, -4(s0)
	lbu ra, 2047(sp)
	lbu t6, -2048(a5)
	lbu t0, (a0)
	lbu a3, 16(a3)
	lhu a0, 0(sp)
	lhu a1, -4(s0)
	lhu ra, 2047(sp)
	lhu t6, -2048(a5)
	lhu t0, (a0)
	lhu a3, 16(a3)
	sb a0, 0(sp)
	sb a1, -4(s0)
	sb ra, 2047(sp)
	sb t6, -2048(a5)
	sb t0, (a0)
	sb zero, 31(gp)
	sb s11, 32(tp)
	sh a0, 0(sp)
	sh a1, -4(s0)
	sh ra, 2047(sp)
	sh t6, -2048(a5)
	sh t0, (a0)
	sh zero, 31(gp)
	sh s11, 32(tp)
	sw a0, 0(sp)
	sw a1, -4(s0)
	sw ra, 2047(sp)
	sw t6, -2048(a5)
	sw t0, (a0)
	sw zero, 31(gp)
	sw s11, 32(tp)
1:
	beq a0, a1, 1b
	bne a0, a1, 1f
	nop
1:
	blt t0, t1, 1b
	bge t1, t0, 2f
	nop
	nop
2:
1:
	bltu a0, a1, 1b
	bgeu a0, a1, 2b
	bgt a0, a1, 1f
	ble a0, a1, 1f
	bgtu a2, a3, 1f
	bleu a2, a3, 2f
1:
	beqz a0, 1b
	bnez a1, 1f
	bltz a2, 2f
	bgez a3, 2f
	blez a4, 3f
	bgtz a5, 3f
1:
	nop
2:
	nop
3:
	bgt s0, s1, 1b
	ble s0, s1, 2b
	bgtu s0, s1, 3b
	bleu s0, s1, 1b
	blez t3, 2b
	bgtz t4, 3b
	bltz t5, 1b
	bgez t6, 2b
	j 1b
	jal 3b
	j 9f
	jal 9f
9:
	li a0, 0
	li t6, 0
	li a0, 1
	li t6, 1
	li a0, -1
	li t6, -1
	li a0, 2047
	li t6, 2047
	li a0, -2048
	li t6, -2048
	li a0, 2048
	li t6, 2048
	li a0, -2049
	li t6, -2049
	li a0, 4096
	li t6, 4096
	li a0, 0x1000
	li t6, 0x1000
	li a0, 0x7ff
	li t6, 0x7ff
	li a0, 0x800
	li t6, 0x800
	li a0, 0xfff
	li t6, 0xfff
	li a0, 0x7ffff800
	li t6, 0x7ffff800
	li a0, 0x7fffffff
	li t6, 0x7fffffff
	li a0, 0x80000000
	li t6, 0x80000000
	li a0, 0xfffff000
	li t6, 0xfffff000
	li a0, 0xfffff7ff
	li t6, 0xfffff7ff
	li a0, 0x12345678
	li t6, 0x12345678
	li a0, 0xdeadbeef
	li t6, 0xdeadbeef
	li a0, -2147483648
	li t6, -2147483648
	li a0, 65536
	li t6, 65536
	li a0, +5
	li t6, +5
	li a0, 0XABCDEF
	li t6, 0XABCDEF
	la a0, main
	la t0, words
	la t1, words+4
	la t2, table-4
	la s0, counter
	la s1, zeroed+40
	la a1, far_back
	call main
	call helper
	call nowhere
	jalr a5
	jalr t0
	jr ra
	jr t1
	ret
	nop
	mv a0, a1
	mv sp, s0
	not a0, a1
	neg a2, a3
	seqz a4, a5
	snez a6, a7
	sltz s2, s3
	sgtz s4, s5
	.balign 8
	nop
	.balign 16
	nop
	.balign 4
far_back:
	nop
	.zero 4088
	beq a0, a1, far_back
	bne a0, a1, far_back
	blt a0, a1, far_back
	bgez a0, far_back
	bgtu a0, a1, far_back
	j far_back
	jal far_back
	bge a0, a1, far_fwd
	bltu a0, a1, far_fwd
	bgeu a0, a1, far_fwd
	.zero 200
	blez a0, far_fwd
	ble a0, a1, far_fwd
	beqz a0, far_fwd
	.zero 3900
far_fwd:
	nop
	bnez a0, 1f
	.zero 4000
1:
	bnez a0, 1f
	.zero 4200
1:
	bnez a0, 1b
	beq a0, a1, main
	bne a0, a1, very_far
	bgtz a0, main
	.zero 8192
very_far:
	call main
	la a0, far_back
	j main
	ret
	.size main, .-main
helper:
	ret
	.section .rodata
	.balign 4
words:
	.word 0, 1, -1, 0x7fffffff, 0x80000000, 4294967295
	.word main, main+8, helper-4, words, table+12, counter, nowhere
	.byte 1, 2, -1, 0x7f, 255, 0
	.byte 7
	.balign 1
	.byte 9
	.balign 8
table:
	.word far_back, far_fwd, very_far
	.zero 3
	.byte 1
	.balign 16
	.byte 2
	.section .data
	.balign 4
counter:
	.word 42
	.byte 1
	.balign 2
	.byte 3
	.balign 16
	.word counter+4, zeroed, zeroed+96
	.zero 5
	.byte 0x55
	.bss
	.balign 8
zeroed:
	.zero 100
	.balign 32
	.zero 1
	.section .text
	nop
	.section .bss
	.zero 3
	.text
	ret
# The GNU assembler fills a section to its alignment at its end; as.c does not.
	.balign 16
