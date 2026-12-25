/* SPDX-License-Identifier: BSD-3-Clause */
/* SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors */
	.text
	.globl test_kernel_asm
test_kernel_asm:
	BSTART.SYS FALL
	ssrget 0x0, -> t
	hl.ssrset zero, 0x0
	ssrswap x1, 0x0, -> x1
	addtpc 8, -> a0
	mset [a0, a1, a2]
	L.BSTART.STD FALL, .L1
.L1:
	BSTART.STD RET
