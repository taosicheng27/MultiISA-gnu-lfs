/* SPDX-License-Identifier: BSD-3-Clause */
/* SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors */
.text
.globl _start
_start:
C.BSTART.STD
1: addtpc %tpcrel_hi(ptr), -> t
   addi t#1, %tpcrel_lo(1b), -> t
   ldi [t#1, 0], -> a0
   addi zero, 93, ->a7
   acrc 1
   c.bstop
.data
.p2align 2
ptr: .quad 7
