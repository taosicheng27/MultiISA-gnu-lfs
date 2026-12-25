#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# TLS 回归：校验本地/初始执行模型下的线程局部存储启动、初始值与 pthread
# 隔离，覆盖 static / dynamic / PIE / static-PIE。使用 host cc1 编译目标
# 对象（验证后端代码生成），由 LFS 交叉 gcc 驱动链接目标 glibc 后运行。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

CC1="$TARGET_HOST_BUILD_ROOT/gcc-linx/gcc/cc1"
AS="$LFS/tools/bin/$LFS_TGT-as"
GCC="$LFS/tools/bin/$LFS_TGT-gcc"
QEMU="$QEMU_USER"
if [[ ! -x "$CC1" || ! -x "$AS" || ! -x "$GCC" || ! -f "$LFS/lib/libc.so.6" ]]; then
  printf 'SKIP: host cc1/LFS toolchain 未就绪\n'
  exit 0
fi
require_exec "$QEMU"

WORK="${WORK:-$(mktemp -d --tmpdir="$TMP_ROOT" linx-tls.XXXXXX)}"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
ok() { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

compile_obj() { # name opt src
  local name="$1" opt="$2" src="$3"
  if ! "$CC1" -quiet -nostdinc -ffreestanding $opt "$src" \
       -o "$WORK/$name.s" >"$WORK/$name.log" 2>&1; then
    bad "$name: cc1 failed"
    tail -5 "$WORK/$name.log" | sed 's/^/       /'
    return 1
  fi
  if ! "$AS" -o "$WORK/$name.o" "$WORK/$name.s" >>"$WORK/$name.log" 2>&1; then
    bad "$name: gas failed"
    tail -5 "$WORK/$name.log" | sed 's/^/       /'
    return 1
  fi
  return 0
}

link_run() { # tag mode obj...
  local tag="$1" mode="$2"; shift 2
  local flags=()
  case "$mode" in
    static) flags=(-static) ;;
    dynamic) flags=() ;;
    pie) flags=(-pie) ;;
    static-pie) flags=(-static-pie) ;;
    *) die "unknown link mode: $mode" ;;
  esac
  local elf="$WORK/$tag-$mode"
  if ! "$GCC" "${flags[@]}" "$@" -o "$elf" >"$WORK/$tag-$mode.log" 2>&1; then
    bad "$tag/$mode: link failed"
    tail -5 "$WORK/$tag-$mode.log" | sed 's/^/       /'
    return
  fi
  set +e
  timeout 30 "$QEMU" -L "$LFS" "$elf" >"$WORK/$tag-$mode.out" 2>"$WORK/$tag-$mode.err"
  local rc=$?
  set -e
  if (( rc == 0 )); then
    ok "$tag/$mode"
  else
    bad "$tag/$mode: rc=$rc"
    tail -5 "$WORK/$tag-$mode.err" | sed 's/^/       /'
  fi
}

cat >"$WORK/single.c" <<'EOF'
__thread int tv = 7;
__thread int tz;
__thread long tv_bss;
int main(void)
{
  if (tv != 7)
    return 1;
  if (tz != 0 || tv_bss != 0)
    return 2;
  tv = 42;
  tz = 9;
  tv_bss = 1234567L;
  if (tv != 42 || tz != 9 || tv_bss != 1234567L)
    return 3;
  return 0;
}
EOF

cat >"$WORK/def.c" <<'EOF'
__thread int shared_tls = 11;
__thread long shared_bss;
int
bump_shared (int v)
{
  shared_tls += v;
  shared_bss += v;
  return shared_tls;
}
EOF

cat >"$WORK/use.c" <<'EOF'
extern __thread int shared_tls;
extern __thread long shared_bss;
extern int bump_shared (int);
int
main (void)
{
  if (shared_tls != 11)
    return 1;
  if (shared_bss != 0)
    return 2;
  if (bump_shared (4) != 15)
    return 3;
  if (shared_tls != 15)
    return 4;
  if (shared_bss != 4)
    return 5;
  return 0;
}
EOF

cat >"$WORK/thread.c" <<'EOF'
typedef unsigned long pthread_t;
extern int pthread_create (pthread_t *, const void *,
                           void *(*)(void *), void *);
extern int pthread_join (pthread_t, void **);
__thread int tv = 7;
__thread int tz;
volatile int results[4];
void *
worker (void *arg)
{
  int id = (int) (long) arg;
  int good = (tv == 7 && tz == 0);
  tv = 100 + id;
  tz = 200 + id;
  for (volatile int i = 0; i < 100000; i++)
    { }
  if (tv != 100 + id || tz != 200 + id)
    good = 0;
  results[id] = good;
  return 0;
}
int
main (void)
{
  pthread_t t0, t1;
  tv = 55;
  tz = 66;
  if (pthread_create (&t0, 0, worker, (void *) 0) != 0)
    return 1;
  if (pthread_create (&t1, 0, worker, (void *) 1) != 0)
    return 2;
  if (pthread_join (t0, 0) != 0)
    return 3;
  if (pthread_join (t1, 0) != 0)
    return 4;
  if (tv != 55 || tz != 66)
    return 5;
  if (results[0] != 1 || results[1] != 1)
    return 6;
  return 0;
}
EOF

# Single-TU TLS: initial values, .tdata/.tbss writes, all link modes.
if compile_obj single-plain "-O2" "$WORK/single.c"; then
  for mode in static dynamic; do
    link_run single "$mode" "$WORK/single-plain.o"
  done
fi
if compile_obj single-pie "-O2 -fPIE" "$WORK/single.c"; then
  for mode in pie static-pie; do
    link_run single "$mode" "$WORK/single-pie.o"
  done
  if "$LLVM_BIN/llvm-readelf" -l "$WORK/single-static-pie" 2>/dev/null |
       grep -q 'TLS '; then
    ok "single/static-pie has PT_TLS"
  else
    bad "single/static-pie missing PT_TLS"
  fi
fi

# Cross-TU reference (initial-exec reference model in the using TU).
if compile_obj def "-O2" "$WORK/def.c" &&
   compile_obj use "-O2" "$WORK/use.c" &&
   compile_obj def-pie "-O2 -fPIE" "$WORK/def.c" &&
   compile_obj use-pie "-O2 -fPIE" "$WORK/use.c"; then
  link_run multi static "$WORK/def.o" "$WORK/use.o"
  link_run multi pie "$WORK/def-pie.o" "$WORK/use-pie.o"
fi

# Per-thread isolation: glibc sets TP per thread and copies the TLS image.
if compile_obj thread-plain "-O2" "$WORK/thread.c"; then
  for mode in dynamic static; do
    link_run thread "$mode" "$WORK/thread-plain.o"
  done
fi
if compile_obj thread-pie "-O2 -fPIE" "$WORK/thread.c"; then
  for mode in pie static-pie; do
    link_run thread "$mode" "$WORK/thread-pie.o"
  done
fi

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
