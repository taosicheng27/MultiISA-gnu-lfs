#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从锁定 LinxISA musl + patches/bootstrap/musl/0001-linx-musl-pto-0.58.6.patch
#          编译生成 musl-Sysroot（vendor/musl/：libc.a、CRT 对象、内置运行时库与头文件）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "usage: 40-build-musl.sh [--force]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

if (( FORCE == 0 )) && [[ -f "$MUSL_SYSROOT/lib/libc.a" && -f "$MUSL_SYSROOT/lib/rcrt1.o" ]]; then
  log "[40] reusing existing musl-Sysroot musl sysroot: $MUSL_SYSROOT (use --force to rebuild)"
  exit 0
fi

MUSL_SRC="$BOOT_REPO/lib/musl"
MUSL_PATCH="$ROOT/patches/bootstrap/musl/0001-linx-musl-pto-0.58.6.patch"
MUSL_OUT="$BOOT_WORK/build/musl-out"
PHASE_B="$MUSL_OUT/install/phase-b"
LOG="$BOOT_LOG_DIR/40-musl.log"

require_file "$MUSL_SRC/tools/linx/build_linx64_musl.sh"
require_file "$MUSL_PATCH"
require_exec "$LLVM_BIN/clang"

apply_patch_series "linx-musl" "$MUSL_SRC" "$MUSL_PATCH"

rm -rf "$MUSL_OUT"
mkdir -p "$MUSL_OUT"

log "[40] building musl-Sysroot LinxISA musl (MODE=phase-b, jobs=$BOOTSTRAP_JOBS)"
env MODE=phase-b \
  LINX_ISA_ROOT="$BOOT_REPO" \
  LLVM_BIN="$LLVM_BIN" \
  OUT_ROOT="$MUSL_OUT" \
  JOBS="$BOOTSTRAP_JOBS" \
  MAKE="$(command -v make)" \
  bash "$MUSL_SRC/tools/linx/build_linx64_musl.sh" \
  >"$LOG" 2>&1 || { tail -n 80 "$LOG" >&2; die "musl build failed; see $LOG"; }

SUMMARY="$MUSL_OUT/logs/phase-b-summary.txt"
require_file "$SUMMARY"
grep -Fxq 'm1=pass' "$SUMMARY" || die "musl configure did not pass: $SUMMARY"
grep -Fxq 'm2=pass' "$SUMMARY" || die "musl static libc.a did not pass: $SUMMARY"

for art in usr/include/stdio.h lib/libc.a lib/rcrt1.o lib/crti.o lib/crtn.o lib/liblinx_builtin_rt.a; do
  require_file "$PHASE_B/$art"
done

rm -rf "$MUSL_SYSROOT"
mkdir -p "$MUSL_SYSROOT"
cp -a "$PHASE_B/lib" "$MUSL_SYSROOT/lib"
cp -a "$PHASE_B/usr" "$MUSL_SYSROOT/usr"
cp -f "$MUSL_SRC/COPYRIGHT" "$MUSL_SYSROOT/COPYRIGHT"

log "[40] musl-Sysroot ready: $MUSL_SYSROOT/lib/libc.a"
