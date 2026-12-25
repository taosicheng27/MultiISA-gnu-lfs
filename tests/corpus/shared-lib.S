/* SPDX-License-Identifier: BSD-3-Clause */
/* SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors */
.text
.globl libfn
.type libfn,@function
libfn:
FENTRY [ra ~ ra], sp!, 8
addi zero, 7, ->a0
FRET.STK [ra ~ ra], sp!, 8
