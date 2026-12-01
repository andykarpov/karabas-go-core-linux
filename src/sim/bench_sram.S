# Ф8 speed probe (sim payload instead of the Image, as stub.S): the clocks of 1024 CPU accesses of each kind,
# printed as "<name> <hex clocks>" (rdtime: the CLINT timer runs at the clock, 75 MHz; OpenSBI emulates it, a constant few hundred clocks) with the legacy SBI putchar; then SBI shutdown.
#   W SRAM word writes (0x50000000, sequential)   R SRAM word reads (sequential: cache line fills)
#   S SDRAM word writes (0x41000000)             P IO register writes (palette 1 of lx_video)
#   I IO register reads (YOFF)                   B SRAM byte writes (sequential)
	.section .text
	.globl _start
_start:
	li	s0, 0x50000000
	li	s1, 1024
	# W
	rdtime	s2
	mv	t0, s0
	mv	t1, s1
1:	sw	t1, 0(t0)
	addi	t0, t0, 4
	addi	t1, t1, -1
	bnez	t1, 1b
	rdtime	s3
	li	a0, 'W'
	call	report
	# R (another 4 KB: not in the cache yet)
	rdtime	s2
	li	t0, 0x50010000
	mv	t1, s1
1:	lw	t2, 0(t0)
	addi	t0, t0, 4
	addi	t1, t1, -1
	bnez	t1, 1b
	rdtime	s3
	li	a0, 'R'
	call	report
	# S
	rdtime	s2
	li	t0, 0x41000000
	mv	t1, s1
1:	sw	t1, 0(t0)
	addi	t0, t0, 4
	addi	t1, t1, -1
	bnez	t1, 1b
	rdtime	s3
	li	a0, 'S'
	call	report
	# P
	rdtime	s2
	li	t0, 0xf0006404
	li	t2, 0x0000cd00
	mv	t1, s1
1:	sw	t2, 0(t0)
	addi	t1, t1, -1
	bnez	t1, 1b
	rdtime	s3
	li	a0, 'P'
	call	report
	# I
	rdtime	s2
	li	t0, 0xf0006004
	mv	t1, s1
1:	lw	t2, 0(t0)
	addi	t1, t1, -1
	bnez	t1, 1b
	rdtime	s3
	li	a0, 'I'
	call	report
	# B
	rdtime	s2
	li	t0, 0x50020000
	mv	t1, s1
1:	sb	t1, 0(t0)
	addi	t0, t0, 1
	addi	t1, t1, -1
	bnez	t1, 1b
	rdtime	s3
	li	a0, 'B'
	call	report
	li	a7, 8
	ecall
2:	j	2b

# a0 = the name; prints "<name> <s3 - s2 in hex>\n"
report:
	mv	s5, ra
	li	a7, 1
	ecall
	li	a0, ' '
	li	a7, 1
	ecall
	sub	s4, s3, s2
	li	s6, 28
3:	srl	a0, s4, s6
	andi	a0, a0, 15
	li	t3, 10
	blt	a0, t3, 4f
	addi	a0, a0, 'a' - '0' - 10
4:	addi	a0, a0, '0'
	li	a7, 1
	ecall
	addi	s6, s6, -4
	bgez	s6, 3b
	li	a0, '\n'
	li	a7, 1
	ecall
	mv	ra, s5
	ret
