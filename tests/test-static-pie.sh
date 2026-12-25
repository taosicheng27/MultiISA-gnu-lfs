#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Static-PIE startup regression: rcrt1.o + _dl_relocate_static_pie must work
# without a dynamic interpreter for both C and C++ workloads.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

GCC="$LFS/tools/bin/$LFS_TGT-gcc"
QEMU="$QEMU_USER"
if [[ ! -x "$GCC" || ! -f "$LFS/usr/lib/rcrt1.o" ]]; then
  printf 'SKIP: cross gcc 或 rcrt1.o 未安装（缺 %s 或 %s）\n' "$GCC" "$LFS/usr/lib/rcrt1.o"
  exit 0
fi
require_exec "$QEMU"

WORK="${WORK:-$(mktemp -d --tmpdir="$TMP_ROOT" linx-static-pie.XXXXXX)}"
trap 'rm -rf "$WORK"' EXIT

cat >"$WORK/hello.c" <<'CEOF'
#include <stdio.h>
int
main (void)
{
  puts ("static-pie hello linx");
  return 42;
}
CEOF

PASS=0
FAIL=0
ok() { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

elf="$WORK/hello-sp"
if "$GCC" -O2 -static-pie "$WORK/hello.c" -o "$elf" >"$WORK/compile.log" 2>&1; then
  ok "compile/link -static-pie"
else
  bad "compile/link -static-pie"
  tail -10 "$WORK/compile.log" | sed 's/^/       /'
fi

if [[ -f "$elf" ]]; then
  interp="$("$LLVM_BIN/llvm-readelf" -l "$elf" |
    awk '/Requesting program interpreter/{print $NF}' | tr -d ']')"
  etype="$("$LLVM_BIN/llvm-readelf" -h "$elf" |
    awk '/Type:/{print $2; exit}')"
  if [[ "$etype" == "DYN" && -z "$interp" ]]; then
    ok "ELF is static ET_DYN without PT_INTERP"
  else
    bad "ELF type=$etype interp=${interp:-none}"
  fi
  set +e
  out="$(timeout 20 "$QEMU" "$elf" 2>"$WORK/run.err")"
  rc=$?
  set -e
  if (( rc == 42 )) && [[ "$out" == "static-pie hello linx" ]]; then
    ok "run hello static-pie (rc=42)"
  else
    bad "run hello static-pie: exit=$rc out='$out'"
    tail -5 "$WORK/run.err" | sed 's/^/       /'
  fi
fi

# C++ static-pie: typeinfo/vtables and libstdc++.a must be PIC so no
# relocations land in read-only segments before self-relocation.
GXX="$LFS/tools/bin/$LFS_TGT-g++"
if [[ -x "$GXX" ]]; then
  cat >"$WORK/cxx.cpp" <<'CEOF'
#include <cstdio>
#include <vector>
#include <stdexcept>
int
main ()
{
  try
    {
      std::vector<int> v {1, 2, 3};
      throw std::runtime_error ("boom");
    }
  catch (const std::exception &e)
    {
      std::printf ("cxx static-pie ok: %s\n", e.what ());
    }
  return 0;
}
CEOF
  cel="$WORK/cxx-sp"
  if "$GXX" -O2 -std=c++17 -static-pie "$WORK/cxx.cpp" -o "$cel" \
       >"$WORK/cxx.compile.log" 2>&1; then
    ok "compile/link C++ -static-pie"
    set +e
    cout="$(timeout 20 "$QEMU" "$cel" 2>"$WORK/cxx.err")"
    rc=$?
    set -e
    if (( rc == 0 )) && [[ "$cout" == *"cxx static-pie ok: boom"* ]]; then
      ok "run C++ static-pie with exception (rc=0)"
    else
      bad "run C++ static-pie: exit=$rc out='$cout'"
      tail -5 "$WORK/cxx.err" | sed 's/^/       /'
    fi
  else
    bad "compile/link C++ -static-pie"
    tail -10 "$WORK/cxx.compile.log" | sed 's/^/       /'
  fi
else
  printf '  SKIP cross g++ not present\n'
fi

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
