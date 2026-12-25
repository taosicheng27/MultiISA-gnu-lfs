#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# GCC cc1 端到端：cc1 编译 -> gas 汇编 -> ld 链接 -> qemu 运行。
# 依赖 build/gcc-linx/gcc/cc1 与 out/binutils/bin 里的 as/ld。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

CC1="$TARGET_HOST_BUILD_ROOT/gcc-linx/gcc/cc1"
TOOLS="$TARGET_OUT_ROOT/binutils/bin"
AS="$TOOLS/linx64-unknown-linux-gnu-as"
LD="$TOOLS/linx64-unknown-linux-gnu-ld"
# Optional Linx clang (baseline LLVM build), used for the ABI interop
# cases.  Override with LINX_CLANG=... or lose those tests.
LINX_CLANG="${LINX_CLANG:-$LLVM_BIN/clang}"
[[ -x "$LINX_CLANG" ]] || LINX_CLANG=""
WORK="${WORK:-$(mktemp -d --tmpdir="$TMP_ROOT" linx-cc1-test.XXXXXX)}"
PASS=0
FAIL=0
OK=0
BAD=0

ok() { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

if [[ ! -x "$CC1" ]]; then
  printf 'SKIP: %s not built (run: make -C build/gcc-linx all-gcc)\n' "$CC1"
  exit 0
fi
require_exec "$AS"
require_exec "$LD"

# Minimal crt: call main, exit with its return value.  The fused-call return
# point is the label after the header, which is the fall-through block.
cat >"$WORK/crt0.s" <<'EOF'
	.text
	.globl _start
_start:
	C.BSTART.STD
	HL.BSTART.STD CALL, main
	BSTART DIRECT, .Ldone
.Ldone:
	C.BSTART.STD
	li a7, 93
	acrc 1
	c.bstop
EOF
"$AS" -o "$WORK/crt0.o" "$WORK/crt0.s"

# compile_run NAME OPT C-SOURCE EXPECTED-EXIT
compile_run() {
  local name="$1" opt="$2" src="$3" want="$4"

  cat >"$WORK/$name.c" <<EOF
$src
EOF
  if ! "$CC1" -quiet -nostdinc -ffreestanding "$opt" \
       "$WORK/$name.c" -o "$WORK/$name.s" 2>"$WORK/$name.err"; then
    bad "$name ($opt): cc1 failed: $(head -1 "$WORK/$name.err")"
    return
  fi
  OK=$((OK + 1))
  if ! "$AS" -o "$WORK/$name.o" "$WORK/$name.s" 2>>"$WORK/$name.err"; then
    bad "$name ($opt): gas failed: $(head -1 "$WORK/$name.err")"
    return
  fi
  if ! "$LD" -static -e _start "$WORK/crt0.o" "$WORK/$name.o" \
       -o "$WORK/$name.elf" 2>>"$WORK/$name.err"; then
    bad "$name ($opt): ld failed"
    return
  fi
  set +e
  "$QEMU_USER" "$WORK/$name.elf"
  local rc=$?
  set -e
  if [[ "$rc" == "$want" ]]; then
    ok "$name $opt -> exit $rc"
  else
    bad "$name $opt -> exit $rc (want $want)"
  fi
}

echo "== cc1: hello (constant folding) =="
compile_run hello -O1 'int add(int a, int b) { return a + b; }
int main(void) { return add(40, 2); }' 42

echo "== cc1: arithmetic =="
compile_run arith -O1 'int f(int a, int b) { return (a + b) * 3 - (a ^ b); }
int main(void) { return f(5, 3); }' 18

echo "== cc1: if / setc / COND block =="
compile_run ifelse -O1 'int maxi(int a, int b) { if (a > b) return a; return b; }
int main(void) { return maxi(42, 7); }' 42

echo "== cc1: loop (sum 1..9 = 45, -3 = 42) =="
compile_run loop -O1 'int sum(int n) { int s = 0; for (int i = 0; i < n; i++) s += i; return s; }
int main(void) { return sum(10) - 3; }' 42

echo "== cc1: big frame (saved-reg offset needs hl.lui materialisation) =="
compile_run bigframe -O1 '__attribute__((noinline)) int g(int x) { return x; }
int f(int x) { volatile char buf[4096]; buf[0] = (char)x; return buf[0] + g(41); }
int main(void) { return f(1); }' 42

echo "== cc1: unaligned member (disp must fold into the base register) =="
compile_run unaligned -O1 'struct __attribute__((packed)) P { char c; long x; };
int main(void) { struct P p; p.c = 1; p.x = 41; return (int)p.x + 1; }' 42

echo "== cc1: symbol+offset address (CONST plus symbol) =="
compile_run symaddr -O1 'static int a[4] = {1, 2, 3, 4};
int *volatile gp;
int main(void) { gp = &a[2]; return *gp + 39; }' 42

echo "== cc1: 32-bit constant materialisation (LUI + ADDI) =="
compile_run constmat -O2 'volatile int zero;
__attribute__((noinline)) long a4096(long x) { return x + 4096; }
__attribute__((noinline)) long a12345(long x) { return x + 0x12345; }
int main(void) { long x = a4096(zero); long y = a12345(zero);
  if (x != 4096) return 1; if (y != 0x12345) return 2; return 42; }' 42

echo "== cc1: -O0 three register arguments =="
compile_run args3 -O0 'int add3(int a, int b, int c) { return a + b + c; }
int main(void) { return add3(10, 20, 12); }' 42

echo "== cc1: -O0 nine arguments (one on the stack) =="
compile_run args9 -O0 'int add9(int a, int b, int c, int d, int e, int f, int g, int h, int i)
{ return a + b + c + d + e + f + g + h + i; }
int main(void) { return add9(1, 2, 3, 4, 5, 6, 7, 8, 9); }' 45

echo "== cc1: globals / .data widths (7 + 200 - 5 = 202) =="
compile_run globals -O1 'int gv = 7;
unsigned char uc = 200;
short sh = -5;
int main(void) { return gv + uc + sh; }' 202

echo "== cc1: array + rodata (1+2+3+4 = 10, +32) =="
compile_run array -O0 'int a[4] = {1, 2, 3, 4};
int main(void) { int s = 0; for (int i = 0; i < 4; i++) s += a[i]; return s + 32; }' 42

echo "== cc1: switch =="
compile_run switch -O1 'int sw(int x) { switch (x) {
  case 1: return 10; case 2: return 20; case 3: return 30; default: return 40; } }
int main(void) { return sw(2) + 22; }' 42

echo "== cc1: jump table (32 dense cases) =="
compile_run jumptable -O2 'volatile int jsink;
int jt(int x) {
  switch (x) {
    case 0: jsink = 1; break; case 1: jsink = 2; break;
    case 2: jsink = 3; break; case 3: jsink = 4; break;
    case 4: jsink = 5; break; case 5: jsink = 6; break;
    case 6: jsink = 7; break; case 7: jsink = 8; break;
    case 8: jsink = 9; break; case 9: jsink = 10; break;
    case 10: jsink = 11; break; case 11: jsink = 12; break;
    case 12: jsink = 13; break; case 13: jsink = 14; break;
    case 14: jsink = 15; break; case 15: jsink = 16; break;
    case 16: jsink = 17; break; case 17: jsink = 18; break;
    case 18: jsink = 19; break; case 19: jsink = 20; break;
    case 20: jsink = 21; break; case 21: jsink = 22; break;
    case 22: jsink = 23; break; case 23: jsink = 24; break;
    case 24: jsink = 25; break; case 25: jsink = 26; break;
    case 26: jsink = 27; break; case 27: jsink = 28; break;
    case 28: jsink = 29; break; case 29: jsink = 30; break;
    case 30: jsink = 31; break; case 31: jsink = 32; break;
    default: return 99;
  }
  return jsink;
}
int main(void) {
  int sum = 0;
  for (int i = 0; i < 32; i++) sum += jt(i);
  if (jt(40) != 99) return 1;
  return (sum == 528) ? 42 : 2;
}' 42
if [[ -f "$WORK/jumptable.s" ]] && grep -Eq '\.dword[[:space:]]+\.L[0-9]+-\.L[0-9]+' "$WORK/jumptable.s"; then
  ok "jumptable emits PC-relative .text entries"
else
  bad "jumptable did not emit PC-relative .text entries"
fi

echo "== cc1: struct locals =="
compile_run struct -O0 'struct P { int x; int y; };
int main(void) { struct P p; p.x = 30; p.y = 12; return p.x + p.y; }' 42

echo "== cc1: indirect call =="
compile_run funcptr -O0 'int f(void) { return 42; }
int (*fp)(void);
int main(void) { fp = f; return fp(); }' 42

echo "== cc1: recursion at -O0 =="
compile_run fib0 -O0 'int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
int main(void) { return fib(10); }' 55

echo "== cc1: recursion at -O1 =="
compile_run fib1 -O1 'int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
int main(void) { return fib(10); }' 55

echo "== cc1: -O2 =="
compile_run opt2 -O2 'int f(int a, int b) { return (a + b) * 3 - (a ^ b); }
int main(void) { return f(5, 3); }' 18

echo "== cc1: bubble sort (nested loops + array + signed compare) =="
compile_run sort -O2 'void bubble(int *a, int n) {
  for (int i = 0; i < n; i++)
    for (int j = 0; j < n - 1 - i; j++)
      if (a[j] > a[j + 1]) { int t = a[j]; a[j] = a[j + 1]; a[j + 1] = t; }
}
int main(void) {
  int a[6] = {5, 2, 4, 1, 3, 6};
  bubble(a, 6);
  int r = 0;
  for (int i = 0; i < 6; i++) r = r * 10 + a[i];
  return r % 256;
}' 64

echo "== cc1: struct by value + sret return (clang ABI) =="
compile_run abi_struct -O1 'struct S { int a; long b; };
long take(struct S s) { return s.a + s.b; }
struct S give(int x) { struct S r; r.a = x; r.b = x + 1; return r; }
int main(void) { struct S s = give(5); return (int)take(s) + 31; }' 42

echo "== cc1: 1-byte struct still goes through sret =="
compile_run abi_small -O0 'struct P { char c; };
struct P mk(int x) { struct P p; p.c = (char)x; return p; }
int main(void) { return mk(42).c; }' 42

echo "== cc1: struct argument among scalar arguments =="
compile_run abi_mixed -O0 'struct S { int a; long b; };
long mix(int x, struct S s, int y) { return x + s.a + s.b + y; }
int main(void) { struct S s; s.a = 10; s.b = 20; return (int)mix(5, s, 7); }' 42

echo "== cc1: varargs with 4/4 stack slots =="
compile_run varargs -O1 'typedef __builtin_va_list va_list;
int sum(int n, ...) {
  va_list ap; __builtin_va_start(ap, n);
  int s = 0;
  for (int i = 0; i < n; i++) s += __builtin_va_arg(ap, int);
  __builtin_va_end(ap);
  return s;
}
int main(void) { return sum(3, 10, 20, 12); }' 42

echo "== cc1: varargs mixed int/long slots =="
compile_run varargs_mix -O1 'typedef __builtin_va_list va_list;
long vmix(int a, long b, ...) {
  va_list ap; __builtin_va_start(ap, b);
  long x = __builtin_va_arg(ap, int);
  long y = __builtin_va_arg(ap, long);
  long z = __builtin_va_arg(ap, int);
  __builtin_va_end(ap);
  return a + b + x + y + z;
}
int main(void) { return (int)vmix(1, 2, 10, 8L, 21); }' 42

echo "== cc1: varargs struct passed byval =="
compile_run varargs_struct -O1 'typedef __builtin_va_list va_list;
struct S { int a; long b; };
long f(int n, ...) {
  va_list ap; __builtin_va_start(ap, n);
  struct S s = __builtin_va_arg(ap, struct S);
  __builtin_va_end(ap);
  return s.a + s.b;
}
int main(void) { struct S s; s.a = 40; s.b = 2; return (int)f(1, s); }' 42

echo "== cc1: computed goto (IND block) =="
compile_run gotoind -O1 'int f(int x) {
  static void *tab[2] = {&&one, &&two};
  goto *tab[x & 1];
one: return 41;
two: return 42;
}
int main(void) { return f(1); }' 42

echo "== cc1: label address (ADDTPC pair on a label_ref) =="
compile_run labelref -O2 'void *volatile vp;
int f(int x) { vp = &&two; goto *vp;
one: return x + 41;
two: return 42;
}
int main(void) { return f(1); }' 42

# Mixed GCC/clang objects: the ABI (sret/byval/varargs) must match on the
# wire in both directions.
if [[ -n "$LINX_CLANG" && -x "$LINX_CLANG" ]]; then
  echo "== interop: GCC callee / clang caller and vice versa =="
  cat >"$WORK/iop_callee.c" <<'EOF'
typedef __builtin_va_list va_list;
struct S { int a; long b; };
long take(struct S s) { return s.a + s.b; }
struct S give(int x) { struct S r; r.a = x; r.b = x + 1; return r; }
int sum(int n, ...) {
  va_list ap; __builtin_va_start(ap, n);
  int s = 0;
  for (int i = 0; i < n; i++) s += __builtin_va_arg(ap, int);
  __builtin_va_end(ap);
  return s;
}
EOF
  cat >"$WORK/iop_caller.c" <<'EOF'
struct S { int a; long b; };
long take(struct S);
struct S give(int);
int sum(int, ...);
int main(void) {
  struct S s = give(5);
  return (int)(take(s) + sum(2, 40, 2) - 11);
}
EOF

  gcc_obj() { # base
    "$CC1" -quiet -nostdinc -ffreestanding -O1 "$WORK/$1.c" -o "$WORK/$1.s" \
      2>"$WORK/$1.err" && "$AS" -o "$WORK/$1.o" "$WORK/$1.s" \
      2>>"$WORK/$1.err"
  }
  clang_obj() {
    "$LINX_CLANG" --target=linx64-unknown-linux-gnu -O1 -c \
      "$WORK/$1.c" -o "$WORK/$1.o" 2>"$WORK/$1.err"
  }
  interop_run() { # tag callee-compiler caller-compiler
    local callee="iop_callee_$2" caller="iop_caller_$3"
    cp "$WORK/iop_callee.c" "$WORK/$callee.c"
    cp "$WORK/iop_caller.c" "$WORK/$caller.c"
    if "$2_obj" "$callee" && "$3_obj" "$caller" &&
       "$LD" -static -e _start "$WORK/crt0.o" "$WORK/$callee.o" \
	   "$WORK/$caller.o" -o "$WORK/$1.elf" 2>"$WORK/$1.err"; then
      set +e
      "$QEMU_USER" "$WORK/$1.elf"
      local rc=$?
      set -e
      if [[ "$rc" == 42 ]]; then
	ok "interop $1 -> exit $rc"
      else
	bad "interop $1 -> exit $rc (want 42)"
      fi
    else
      bad "interop $1: build failed: $(head -1 "$WORK/$1.err" 2>/dev/null)"
    fi
  }
  interop_run gcc-callee gcc clang
  interop_run clang-callee clang gcc
else
  echo "SKIP: interop tests (set LINX_CLANG=/path/to/linx-clang)"
fi

echo
printf 'RESULT: %d passed, %d failed (cc1 succeeded on %d/%d compiles)\n' \
  "$PASS" "$FAIL" "$OK" "$((OK + FAIL))"
[[ -z "${KEEP_WORK:-}" ]] && rm -rf "$WORK"
((FAIL == 0))
