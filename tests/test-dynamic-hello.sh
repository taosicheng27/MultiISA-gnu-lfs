#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# E2.3: dynamic/PIE hello against shared glibc, run under qemu-user -L $LFS.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

GCC="$LFS/tools/bin/$LFS_TGT-gcc"
QEMU="$QEMU_USER"
LD="$LFS/lib/ld-linux-linx64.so.1"
if [[ ! -x "$GCC" || ! -f "$LD" ]]; then
  printf 'SKIP: shared glibc 或交叉 gcc 未安装（缺 %s 或 %s）\n' "$GCC" "$LD"
  exit 0
fi
require_exec "$QEMU"

WORK="${WORK:-$(mktemp -d --tmpdir="$TMP_ROOT" linx-dynamic.XXXXXX)}"
trap 'rm -rf "$WORK"' EXIT

cat >"$WORK/hello.c" <<'EOF'
#include <stdio.h>
int
main (void)
{
  puts ("dynamic hello linx");
  return 42;
}
EOF

PASS=0
FAIL=0
ok() { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

# GCC's default link (PIE or non-PIE depending on configure) plus explicit
# -pie/-no-pie must all produce a dynamic executable with PT_INTERP.
for mode in default pie nopie; do
  case "$mode" in
    default) flags=() ;;
    pie)     flags=(-pie) ;;
    nopie)   flags=(-no-pie) ;;
  esac
  elf="$WORK/hello-$mode"
  if ! "$GCC" "${flags[@]}" "$WORK/hello.c" -o "$elf" \
       >"$WORK/$mode.compile.log" 2>&1; then
    bad "$mode: compile/link"
    tail -5 "$WORK/$mode.compile.log" | sed 's/^/       /'
    continue
  fi
  interp="$("$LLVM_BIN/llvm-readelf" -l "$elf" |
    awk '/Requesting program interpreter/{print $NF}' | tr -d ']')"
  set +e
  out="$(timeout 20 "$QEMU" -L "$LFS" "$elf" 2>"$WORK/$mode.err")"
  rc=$?
  set -e
  if (( rc == 42 )) && [[ "$out" == "dynamic hello linx" && -n "$interp" ]]; then
    ok "$mode ($interp)"
  else
    bad "$mode: exit=$rc interp=${interp:-none} out='$out'"
    tail -5 "$WORK/$mode.err" | sed 's/^/       /'
  fi
done

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
