#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# C++ 异常回归：landing pad sp/CFA、本地变量、嵌套 handler、析构清理、
# 跨帧 throw 与 rethrow。依赖 LFS pass1 g++ 与静态 libstdc++/libgcc。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

GXX="$LFS/tools/bin/$LFS_TGT-g++"
QEMU="$QEMU_USER"
if [[ ! -x "$GXX" ]]; then
  printf 'SKIP: %s 未安装（先完成 chapter05 gcc-pass1/glibc/libstdcxx）\n' "$GXX"
  exit 0
fi
require_exec "$QEMU"

WORK="${WORK:-$(mktemp -d --tmpdir="$TMP_ROOT" linx-cxx-eh.XXXXXX)}"
trap 'rm -rf "$WORK"' EXIT

cat >"$WORK/eh-suite.cpp" <<'EOF'
#include <cstdio>
#include <unistd.h>

static int failures;

static void
check (bool ok, const char *what)
{
  if (!ok)
    {
      dprintf (2, "FAIL: %s\n", what);
      failures++;
    }
}

struct Guard
{
  int *p;
  explicit Guard (int *q) : p (q) {}
  ~Guard () { *p += 1; }
};

static int
cross_frame (int x)
{
  throw x + 1;
}

static void
nested (int mode)
{
  int cleaned = 0;
  try
    {
      Guard g (&cleaned);
      if (mode == 1)
	throw 10;
      if (mode == 2)
	cross_frame (20);
      if (mode == 3)
	throw 3.5;
    }
  catch (double d)
    {
      check (mode == 3 && d == 3.5 && cleaned == 1, "double catch");
      return;
    }
  catch (int v)
    {
      if (mode == 1)
	check (v == 10 && cleaned == 1, "nested int catch");
      else if (mode == 2)
	check (v == 21 && cleaned == 1, "cross-frame catch");
      else
	check (false, "unexpected nested int");
      return;
    }
  check (false, "nested no handler");
}

static void
rethrow ()
{
  try
    {
      try
	{
	  throw 5;
	}
      catch (int)
	{
	  throw;
	}
    }
  catch (int v)
    {
      check (v == 5, "rethrow");
    }
}

int
main ()
{
  volatile int local = 7;
  unsigned long sp0, sp1, sp2;

  asm volatile ("mv %0, sp" : "=r" (sp0));
  try
    {
      throw 42;
    }
  catch (int v)
    {
      asm volatile ("mv %0, sp" : "=r" (sp1));
      check (v == 42, "simple value");
      check (sp1 == sp0, "landing pad sp");
      check (local == 7, "landing pad local");
    }

  nested (1);
  nested (2);
  nested (3);
  rethrow ();

  try
    {
      cross_frame (100);
    }
  catch (int v)
    {
      asm volatile ("mv %0, sp" : "=r" (sp2));
      check (v == 101, "cross-frame value");
      check (sp2 == sp0, "cross-frame sp");
      check (local == 7, "cross-frame local");
    }

  if (failures == 0)
    dprintf (2, "EH suite: PASS\n");
  else
    dprintf (2, "EH suite: %d failure(s)\n", failures);
  return failures ? 1 : 0;
}
EOF

PASS=0
FAIL=0
ok() { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

for opt in O0 O2 Os; do
  name="eh-$opt"
  if ! "$GXX" -static -"$opt" -g "$WORK/eh-suite.cpp" -o "$WORK/$name" \
       >"$WORK/$name.compile.log" 2>&1; then
    bad "$name: compile"
    tail -5 "$WORK/$name.compile.log" | sed 's/^/       /'
    continue
  fi
  set +e
  timeout 30 "$QEMU" "$WORK/$name" >"$WORK/$name.out" 2>"$WORK/$name.err"
  rc=$?
  set -e
  if (( rc != 0 )); then
    bad "$name: qemu exit $rc"
    tail -5 "$WORK/$name.err" | sed 's/^/       /'
  elif grep -q 'EH suite: PASS' "$WORK/$name.err"; then
    ok "$name"
  else
    bad "$name: unexpected output"
    sed 's/^/       /' "$WORK/$name.err"
  fi
done

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
