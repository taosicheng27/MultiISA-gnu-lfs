/* SPDX-License-Identifier: BSD-3-Clause */
/* SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors */
long g(long);
long sum(long *p, int n) { long s = 0; for (int i = 0; i < n; i++) s += p[i]; return s; }
long call(long a) { return g(a) + 1; }
int cond(int a, int b) { return a < b ? a + 1 : b - 1; }
