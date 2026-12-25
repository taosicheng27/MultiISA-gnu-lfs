#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# host 侧 gdb-multiarch / Linx64 GDB 离线回归：ELF 识别、寄存器描述、符号、
# DWARF 类型与反汇编。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

GDB="${GDB:-$TARGET_OUT_ROOT/gdb/bin/gdb-multiarch}"
CC1="${CC1:-$TARGET_HOST_BUILD_ROOT/gcc-linx/gcc/cc1}"
TOOLS="$TARGET_OUT_ROOT/binutils/bin"
AS="$TOOLS/linx64-unknown-linux-gnu-as"
LD="$TOOLS/linx64-unknown-linux-gnu-ld"
WORK="${WORK:-$(mktemp -d --tmpdir="$TMP_ROOT" linx-gdb-test.XXXXXX)}"
PASS=0
FAIL=0

ok() { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

if [[ ! -x "$GDB" ]]; then
  printf 'SKIP: %s not built (run: make gdb)\n' "$GDB"
  exit 0
fi
require_exec "$CC1"
require_exec "$AS"
require_exec "$LD"

echo "== build debug ELF =="
cat >"$WORK/hello.c" <<'EOF'
int add(int a, int b)
{
  return a + b;
}

int main(void)
{
  return add(40, 2);
}
EOF
"$CC1" -quiet -nostdinc -ffreestanding -O0 -g \
  "$WORK/hello.c" -o "$WORK/hello.s"
"$AS" -o "$WORK/hello.o" "$WORK/hello.s"
"$LD" -static -e main "$WORK/hello.o" -o "$WORK/hello.elf"

run_gdb() {
  "$GDB" --batch -nx -ex "file $WORK/hello.elf" "$@" 2>&1
}

echo "== version / architecture =="
if "$GDB" --version | head -1 | grep -q 'GNU gdb'; then
  ok "gdb --version"
else
  bad "gdb --version"
fi

arch_out="$(run_gdb -ex 'show architecture')"
if grep -qi 'linx' <<<"$arch_out"; then
  ok "auto-detected architecture: $(head -1 <<<"$arch_out")"
else
  bad "architecture not detected: $arch_out"
fi

echo "== registers / gdbarch =="
maint_out="$(run_gdb -ex 'maint print architecture')"
if grep -Eq 'num_regs = 25' <<<"$maint_out" &&
   grep -Eq 'sp_regnum = 1' <<<"$maint_out" &&
   grep -Eq 'pc_regnum = 24' <<<"$maint_out"; then
  ok "gdbarch register layout (25 regs, sp=1, pc=24)"
else
  bad "gdbarch register layout"
  grep -E 'num_regs|sp_regnum|pc_regnum' <<<"$maint_out" | head -10 || true
fi

regs_out="$(run_gdb -ex 'maint print registers')"
if grep -q '^zero ' <<<"$regs_out" &&
   grep -q '^sp ' <<<"$regs_out" &&
   grep -q '^ra ' <<<"$regs_out" &&
   grep -q '^pc ' <<<"$regs_out" &&
   grep -q '^a0 ' <<<"$regs_out" &&
   grep -q '^s8 ' <<<"$regs_out" &&
   grep -q '^x3 ' <<<"$regs_out"; then
  ok "register table names zero/sp/a0-a7/ra/s0-s8/x0-x3/pc"
else
  bad "register table names"
  head -10 <<<"$regs_out"
fi

echo "== symbols / DWARF =="
if run_gdb -ex 'info address add' | grep -q 'Symbol "add"'; then
  ok "symbol add"
else
  bad "symbol add"
fi
if run_gdb -ex 'ptype add' | grep -q 'int (int, int)'; then
  ok "DWARF type for add"
else
  bad "DWARF type for add"
fi

echo "== disassembler =="
dis_out="$(run_gdb -ex 'disassemble add')"
if grep -q 'Dump of assembler code for function add' <<<"$dis_out" &&
   grep -q 'End of assembler dump' <<<"$dis_out" &&
   grep -Eq '[[:space:]]+(addw?|c\.movi|c\.movr)' <<<"$dis_out"; then
  ok "disassemble add uses Linx disassembler"
else
  bad "disassemble add"
  head -20 <<<"$dis_out"
fi

echo "== breakpoints =="
if run_gdb -ex 'break add' -ex 'info breakpoints' |
   grep -q 'breakpoint.*add'; then
  ok "software breakpoint on add"
else
  bad "software breakpoint on add"
fi

echo "== multiarch selection =="
if "$GDB" --batch -nx -ex 'set architecture linx' -ex 'show architecture' 2>&1 |
   grep -qi 'linx'; then
  ok "set architecture linx"
else
  bad "set architecture linx"
fi
if "$GDB" --batch -nx -ex 'set architecture riscv:rv64' -ex 'show architecture' 2>&1 |
   grep -qi 'riscv:rv64'; then
  ok "multiarch: riscv:rv64 selectable"
else
  bad "multiarch: riscv:rv64 selectable"
fi

echo "GDB RESULT: PASS=$PASS FAIL=$FAIL"
(( FAIL == 0 ))
