#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# QEMU Linx gdbstub 回归：用户态 qemu-linx64 -g 与系统态 qemu-system-linx64 -S。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

GDB="${GDB:-$TARGET_OUT_ROOT/gdb/bin/gdb-multiarch}"
QEMU_GDB_USER="${QEMU_GDB_USER:-$TARGET_HOST_BUILD_ROOT/qemu-static/qemu-linx64}"
QEMU_GDB_SYSTEM="${QEMU_GDB_SYSTEM:-$TARGET_HOST_BUILD_ROOT/qemu-system-gtk/qemu-system-linx64}"
KERNEL_VMLINUX="${KERNEL_VMLINUX:-$LFS/$TARGET_KERNEL_BOOT_IMAGE}"
CC1="${CC1:-$TARGET_HOST_BUILD_ROOT/gcc-linx/gcc/cc1}"
TOOLS="$TARGET_OUT_ROOT/binutils/bin"
AS="$TOOLS/linx64-unknown-linux-gnu-as"
LD="$TOOLS/linx64-unknown-linux-gnu-ld"
WORK="${WORK:-$(mktemp -d --tmpdir="$TMP_ROOT" linx-qemu-gdbstub.XXXXXX)}"
PASS=0
FAIL=0

ok() { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

if [[ ! -x "$GDB" || ! -x "$QEMU_GDB_USER" ]]; then
  printf 'SKIP: need %s and %s (run: make gdb && make qemu-static)\n' "$GDB" "$QEMU_GDB_USER"
  exit 0
fi
require_exec "$CC1"
require_exec "$AS"
require_exec "$LD"
qemu_test_lock

cleanup() {
  [[ -n "${QPID:-}" ]] && kill "$QPID" 2>/dev/null || true
  [[ -n "${QPID_SYS:-}" ]] && kill "$QPID_SYS" 2>/dev/null || true
}
trap cleanup EXIT

echo "== build debug ELF =="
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
"$AS" -o "$WORK/crt0.o" "$WORK/crt0.s"
"$CC1" -quiet -nostdinc -ffreestanding -O0 -g \
  "$WORK/hello.c" -o "$WORK/hello.s"
"$AS" -o "$WORK/hello.o" "$WORK/hello.s"
"$LD" -static -e _start "$WORK/crt0.o" "$WORK/hello.o" -o "$WORK/hello.elf"

echo "== user-mode qemu-linx64 -g =="
PORT=24601
"$QEMU_GDB_USER" -g "$PORT" "$WORK/hello.elf" >"$WORK/qemu-user.out" 2>&1 &
QPID=$!
sleep 0.7
timeout 25 "$GDB" --batch -nx \
  -ex "file $WORK/hello.elf" \
  -ex "target remote :$PORT" \
  -ex "set backtrace past-main on" \
  -ex "break main" \
  -ex "break add" \
  -ex "continue" \
  -ex "info registers pc a0 ra sp" \
  -ex "bt" \
  -ex "continue" \
  -ex "info registers a0 a1" \
  -ex "bt" \
  -ex "stepi" \
  -ex "continue" >"$WORK/gdb-user.out" 2>&1 || true
wait "$QPID" 2>/dev/null || true
QPID=""
if grep -q 'Breakpoint 1, main' "$WORK/gdb-user.out" &&
   grep -q 'Breakpoint 2, add' "$WORK/gdb-user.out" &&
   grep -q '#0  main' "$WORK/gdb-user.out" &&
   grep -q '#0  add' "$WORK/gdb-user.out" &&
   grep -q '#1  .* in main' "$WORK/gdb-user.out" &&
   grep -q 'exited with code 052' "$WORK/gdb-user.out"; then
  ok "user gdbstub: break main/add, continue, info registers, bt, stepi"
else
  bad "user gdbstub"
  tail -40 "$WORK/gdb-user.out"
fi

echo "== system-mode qemu-system-linx64 -S =="
if [[ -x "$QEMU_GDB_SYSTEM" && -f "$KERNEL_VMLINUX" ]]; then
  if readelf -S "$KERNEL_VMLINUX" 2>/dev/null | grep -q '\.debug_info'; then
    ok "vmlinux has DWARF .debug_info"
  else
    bad "vmlinux has no .debug_info (CONFIG_DEBUG_INFO_DWARF4)"
  fi
  PORT_SYS=24602
  "$QEMU_GDB_SYSTEM" -machine virt -m 512M -smp 1 \
    -kernel "$KERNEL_VMLINUX" \
    -display none -serial null -monitor none -bios none \
    -append 'lpj=1000000 loglevel=4 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/sbin/init' \
    -S -gdb tcp::$PORT_SYS >"$WORK/qemu-system.out" 2>&1 &
  QPID_SYS=$!
  sleep 1
  timeout 90 "$GDB" --batch -nx \
    -ex "file $KERNEL_VMLINUX" \
    -ex "target remote :$PORT_SYS" \
    -ex "info registers pc sp" \
    -ex "break start_kernel" \
    -ex "continue" \
    -ex "info registers pc sp" \
    -ex "bt" \
    -ex "info line start_kernel" >"$WORK/gdb-system.out" 2>&1 || true
  kill "$QPID_SYS" 2>/dev/null || true
  wait "$QPID_SYS" 2>/dev/null || true
  QPID_SYS=""
  if grep -q 'Breakpoint 1, .*start_kernel' "$WORK/gdb-system.out" &&
     grep -q 'pc .*start_kernel' "$WORK/gdb-system.out" &&
     grep -q '#0  start_kernel' "$WORK/gdb-system.out" &&
     grep -q 'Line [0-9].*init/main.c' "$WORK/gdb-system.out"; then
    ok "system gdbstub: -S stop, break start_kernel, continue, info registers, bt, DWARF line"
  else
    bad "system gdbstub"
    tail -40 "$WORK/gdb-system.out"
  fi
else
  printf '  SKIP system gdbstub (missing %s or %s)\n' "$QEMU_GDB_SYSTEM" "$KERNEL_VMLINUX"
fi

echo "QEMU GDBSTUB RESULT: PASS=$PASS FAIL=$FAIL"
(( FAIL == 0 ))
