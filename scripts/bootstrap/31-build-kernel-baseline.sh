#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从锁定 LinxISA/linux (6.18.8) + patches/targets/linx64/kernel/0000-linx-pto-isa-0.58.6.patch
#          与 config/kernel/config-linx-fixed（CONFIG_LINX_INTC=y）编译生成 Baseline-Kernel（vendor/kernel/vmlinux）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "usage: 31-build-kernel-baseline.sh [--force]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

if (( FORCE == 0 )) && [[ -f "$VMLINUX" ]]; then
  log "[31] reusing existing Baseline-Kernel baseline vmlinux: $VMLINUX (use --force to rebuild)"
  exit 0
fi

LINUX_BASE="$BOOT_REPO/kernel/linux"
WORK_SRC="$BOOT_WORK/src/linux-baseline"
BUILD="$BOOT_WORK/build/kernel-baseline"
PTO_PATCH="$ROOT/patches/targets/linx64/kernel/0000-linx-pto-isa-0.58.6.patch"
LOG="$BOOT_LOG_DIR/31-kernel-baseline.log"

require_file "$LINUX_BASE/Makefile"
require_file "$PTO_PATCH"
require_file "$BASE_KERNEL_CONFIG"
require_exec "$LLVM_BIN/clang"
require_exec "$LLVM_BIN/ld.lld"

rm -rf "$WORK_SRC" "$BUILD"
mkdir -p "$WORK_SRC" "$BUILD" "$(dirname "$VMLINUX")"
tar -C "$LINUX_BASE" --exclude='.git' -cf - . | tar -C "$WORK_SRC" -xf -
patch -d "$WORK_SRC" -p1 --forward --batch --silent <"$PTO_PATCH"

cp -f "$BASE_KERNEL_CONFIG" "$BUILD/.config"
grep -q '^CONFIG_LINX_INTC=y$' "$BUILD/.config" || die "expected CONFIG_LINX_INTC=y in $BASE_KERNEL_CONFIG"

MAKE_K=(
  env "PATH=$LLVM_BIN:$PATH"
  KBUILD_BUILD_USER=build
  KBUILD_BUILD_HOST=linxisa
  KBUILD_BUILD_VERSION=1
  KBUILD_BUILD_TIMESTAMP="Thu Jan  1 00:00:00 UTC 2026"
  make -C "$WORK_SRC" O="$BUILD" ARCH=linx
  "LLVM=$LLVM_BIN/"
  "CC=$LLVM_BIN/clang --target=linx64-unknown-linux-gnu -fintegrated-as"
  "HOSTCC=cc" "HOSTCXX=c++"
  "KALLSYMS_EXTRA_PASS=128"
)

log "[31] building Baseline-Kernel baseline vmlinux (CONFIG_LINX_INTC=y, -j$BOOTSTRAP_JOBS)"
"${MAKE_K[@]}" olddefconfig >"$LOG" 2>&1 || { tail -n 50 "$LOG" >&2; die "olddefconfig failed; see $LOG"; }
"${MAKE_K[@]}" -j"$BOOTSTRAP_JOBS" vmlinux >>"$LOG" 2>&1 || { tail -n 80 "$LOG" >&2; die "Baseline-Kernel vmlinux build failed; see $LOG"; }

require_file "$BUILD/vmlinux"
cp -f "$BUILD/vmlinux" "$VMLINUX"
cp -f "$BASE_KERNEL_CONFIG" "$BASELINE/kernel/config-linx-fixed"
cp -f "$LINUX_BASE/COPYING" "$BASELINE/kernel/COPYING"
log "[31] Baseline-Kernel ready: $VMLINUX"
