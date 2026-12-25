/* SPDX-License-Identifier: BSD-3-Clause */
/* SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors */
extern long g(long);
long f(long a, long b){ long s=0; for(long i=0;i<b;i++) s+=g(a+i); return s; }
int main(void){ return (int)f(1,3); }
