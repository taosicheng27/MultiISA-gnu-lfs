/* SPDX-License-Identifier: BSD-3-Clause */
/* SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors */
	.text
	.globl scalar_ext
scalar_ext:
	FENTRY [ra ~ ra], sp!, 8
	# Wide-integer ALU
	addiw	a0, 5, ->a1
	addw	a0, a1, ->a2
	subw	a0, a1, ->a2
	subiw	a0, 5, ->a1
	andiw	a0, -3, ->a1
	oriw	a0, -3, ->a1
	xoriw	a0, -3, ->a1
	sllw	a0, a1, ->a2
	slliw	a0, 5, ->a1
	srlw	a0, a1, ->a2
	srliw	a0, 5, ->a1
	sraw	a0, a1, ->a2
	sraiw	a0, 5, ->a1
	mulw	a0, a1, ->a2
	divw	a0, a1, ->a2
	divuw	a0, a1, ->a2
	remw	a0, a1, ->a2
	remuw	a0, a1, ->a2
	madd	a0, a1, a2, ->a3
	maddw	a0, a1, a2, ->a3
	max	a0, a1, ->a2
	maxu	a0, a1, ->a2
	min	a0, a1, ->a2
	minu	a0, a1, ->a2
	ori	a0, -5, ->a1
	xori	a0, -5, ->a1
	clz	a0, 3, ->a1
	ctz	a0, 3, ->a1
	rev	a0, 3, 5, ->a1
	# Immediate loads scale by the access width
	lbi	[a0, 3], ->a1
	lhi	[a0, 6], ->a1
	lwi	[a0, 12], ->a1
	ldi	[a0, 16], ->a1
	sbi	a1, [a0, 3]
	shi	a1, [a0, 6]
	swi	a1, [a0, 12]
	sdi	a1, [a0, 16]
	# Register-index loads/stores
	lb	[a0, a1], ->a2
	lbu	[a0, a1], ->a2
	lh	[a0, a1<<1], ->a2
	lhu	[a0, a1<<1], ->a2
	lw	[a0, a1<<2], ->a2
	lwu	[a0, a1<<2], ->a2
	ld	[a0, a1<<3], ->a2
	sb	a2, [a0, a1]
	sh	a2, [a0, a1<<1]
	sw	a2, [a0, a1<<2]
	sd	a2, [a0, a1<<3]
	# Source-register modifiers and element shifts
	add	a0.sw, a1, ->a2
	add	a0.uw, a1<<3, ->a2
	and	a0.not, a1, ->a2
	sub	a0.neg, a1, ->a2
	cmp.lt	a0.sw, a1, ->a2
	cmp.and	a0.uw, a1, ->a2
	cmp.or	a0, a1, ->a2
	setc.eq	a0.uw, a1
	setc.and	a0, a1
	setc.or	a0, a1
	sll	a0, a1<<3, ->a2
	# Atomics, with and without ordering qualifiers
	lr.w	[a0], ->a1
	lr.w.aq	[a0], ->a1
	lr.w.rl	[a0], ->a1
	lr.w.aqrl	[a0], ->a1
	lr.d	[a0], ->a1
	lr.h	[a0], ->a1
	lr.b	[a0], ->a1
	sc.w	a1, [a0], ->a2
	sc.w.aqrl	a1, [a0], ->a2
	sc.d	a1, [a0], ->a2
	swaph	[a0], a1, ->a2
	swapw	[a0], a1, ->a2
	swapw.rl	[a0], a1, ->a2
	swapd	[a0], a1, ->a2
	casb	[a0], a1, a2, ->a3
	cash	[a0], a1, a2, ->a3
	casw	[a0], a1, a2, ->a3
	casw.aqrl	[a0], a1, a2, ->a3
	casd	[a0], a1, a2, ->a3
	# Jumps (explicit byte deltas keep both assemblers comparable)
	j	4
	jr	a0, -4
	FRET.STK [ra ~ ra], sp!, 8
	.size scalar_ext, .-scalar_ext
