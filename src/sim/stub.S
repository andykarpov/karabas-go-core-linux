# Ф1 sim payload at 0x40000000 instead of the Image: entered by OpenSBI fw_jump in S-mode (a0 hart, a1 dtb).
# Prints "STUB a1=<dtb address>" with the legacy SBI putchar (a7 = 1), then ecall SBI shutdown (a7 = 8).
	.section .text
	.globl _start
_start:
	mv	s1, a1
	la	s0, msg
1:	lbu	a0, 0(s0)
	beqz	a0, 2f
	li	a7, 1
	ecall
	addi	s0, s0, 1
	j	1b
2:	li	s2, 28
3:	srl	a0, s1, s2
	andi	a0, a0, 15
	li	t0, 10
	blt	a0, t0, 4f
	addi	a0, a0, 'a' - '0' - 10
4:	addi	a0, a0, '0'
	li	a7, 1
	ecall
	addi	s2, s2, -4
	bgez	s2, 3b
	li	a0, '\n'
	li	a7, 1
	ecall
	li	a7, 8
	ecall
5:	j	5b
	.section .rodata
msg:	.asciz	"STUB a1="
