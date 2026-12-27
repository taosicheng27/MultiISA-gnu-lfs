#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 实验：关闭 CONFIG_LINX_INTC，走 do_basic_setup() 正常路径，构建并启动。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

FRESH=0
BOOT_TIMEOUT="${BOOT_TIMEOUT:-300}"
EARLYCON_ARG="${EARLYCON_ARG:-earlycon}"
KERNEL_APPEND_EXTRA="${KERNEL_APPEND_EXTRA:-}"
for arg in "$@"; do
  case "$arg" in
    --fresh) FRESH=1 ;;
    -h|--help) echo "usage: kernel-intc-off.sh [--fresh]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

KERNEL_ROOT="${KERNEL_ROOT:-$TARGET_KERNEL_ROOT}"
# 五架构统一基于官方 linux-7.1.8.tar.xz，linx64 可写内核工作树位于 src/targets/linx64/linux-7.1.8-linx。
# 约定：基线只读，必须先解包可写副本到 src/targets/<target>/ 再打补丁。
if [[ ! -d "$KERNEL_ROOT" ]]; then
  die "kernel source not found: $KERNEL_ROOT（内核工作树应位于 src/targets/linx64/linux-7.1.8-linx）"
fi
case "$KERNEL_ROOT" in
  "$LINX_ISA"/*|"$BASELINE"/*)
    die "refusing to patch read-only vendor kernel: $KERNEL_ROOT" ;;
esac
BASE_CONFIG="$KERNEL_BASELINE/config-linx-fixed"
OUT="$LFS_BUILD/kernel-intc-off"
LOG="$LOGS_ROOT/kernel-intc-off-build.log"
BOOT_LOG="$LOGS_ROOT/kernel-intc-off-boot.log"

require_file "$BASE_CONFIG"
require_file "$KERNEL_ROOT/include/linux/linx_vuart.h"
mkdir -p "$OUT" "$LOGS_ROOT"
: >"$LOG"
log "kernel root: $KERNEL_ROOT"

if [[ ! -f "$KERNEL_ROOT/.linx-kernel-patchset-${TARGET_KERNEL_VERSION}.applied" ]]; then
  for kernel_patch in "${TARGET_KERNEL_PATCH_DIR:-$TARGET_PATCH_DIR/kernel-7.1.8}"/*.patch; do
    [[ -e "$kernel_patch" ]] || continue
    if patch -Np1 --dry-run -d "$KERNEL_ROOT" <"$kernel_patch" >/dev/null 2>&1; then
      log "applying $(basename "$kernel_patch")"
      patch -Np1 -d "$KERNEL_ROOT" <"$kernel_patch" >>"$LOG" 2>&1 ||
        die "failed to apply $kernel_patch"
    elif patch -R -Np1 --dry-run -d "$KERNEL_ROOT" <"$kernel_patch" >/dev/null 2>&1; then
      log "already applied: $(basename "$kernel_patch")"
    else
      die "kernel patch does not apply: $kernel_patch"
    fi
  done
fi
if ((FRESH)); then
  log "removing $OUT"
  rm -rf "$OUT"
  mkdir -p "$OUT"
fi

if [[ ! -f "$OUT/.config" ]]; then
  cp "$BASE_CONFIG" "$OUT/.config"
fi
sed -i 's/^CONFIG_LINX_INTC=y/# CONFIG_LINX_INTC is not set/' "$OUT/.config"
if grep -q '^CONFIG_LINX_INTC=y' "$OUT/.config"; then
  die "failed to disable CONFIG_LINX_INTC in $OUT/.config"
fi
if ! grep -q '^CONFIG_SERIAL_EARLYCON=y' "$OUT/.config"; then
  printf '\nCONFIG_SERIAL_EARLYCON=y\n' >>"$OUT/.config"
fi
if ! grep -q '^CONFIG_LINX_INTC_DRIVER=y' "$OUT/.config"; then
  printf '\nCONFIG_LINX_INTC_DRIVER=y\n' >>"$OUT/.config"
fi
log "CONFIG_LINX_INTC disabled; SERIAL_EARLYCON/LINX_INTC_DRIVER enabled in $OUT/.config"

log "building vmlinux (INTC off; manual make, no provenance helper)"
if ! make -C "$KERNEL_ROOT" O="$OUT" ARCH=linx \
  "LLVM=$LLVM_BIN/" \
  "CC=$LLVM_BIN/clang --target=linx64-unknown-linux-gnu -fintegrated-as" \
  "HOSTCC=cc" "HOSTCXX=c++" "KALLSYMS_EXTRA_PASS=128" \
  -j"$JOBS" vmlinux >>"$LOG" 2>&1; then
  tail -n 80 "$LOG" >&2
  die "kernel build failed; see $LOG"
fi
require_file "$OUT/vmlinux"
if grep -q '^#define CONFIG_LINX_INTC 1' "$OUT/include/generated/autoconf.h" 2>/dev/null; then
  die "CONFIG_LINX_INTC is still enabled in the built kernel"
fi
log "vmlinux: $OUT/vmlinux (CONFIG_LINX_INTC off)"

log "boot test (INTC off, earlycon: $EARLYCON_ARG, timeout: ${BOOT_TIMEOUT}s)"
qemu_test_lock
: >"$BOOT_LOG"
set +e
env \
  "LINX_DEBUG_PC_WATCH=0x10000,0x10002" \
  "LINX_DEBUG_PC_WATCH_HIT_LIMIT=1" \
  "LINX_DEBUG_PC_WATCH_PRINT=1" \
  timeout --signal=TERM --kill-after=5s "${BOOT_TIMEOUT}s" \
  "$QEMU_SYSTEM" \
    -nographic -monitor none -machine virt -m 512M -smp 1 \
    -kernel "$OUT/vmlinux" \
    -initrd "$PROOF_INITRD" \
    -append "lpj=1000000 loglevel=7 console=ttyS0 $EARLYCON_ARG panic=-1 $KERNEL_APPEND_EXTRA" \
    -bios none \
    >"$BOOT_LOG" 2>&1
boot_rc=$?
set -e
log "qemu exit=$boot_rc (124 = timeout is expected if guest stays alive)"

if grep -Fq 'linx_pc_watch: pc=0x10000' "$BOOT_LOG" &&
   grep -Fq 'linx_pc_watch: pc=0x10002' "$BOOT_LOG"; then
  log "PASS: kernel reached userspace with CONFIG_LINX_INTC=n"
  exit 0
fi

log "FAIL: kernel did not reach userspace with CONFIG_LINX_INTC=n"
tail -n 80 "$BOOT_LOG" >&2
exit 1
