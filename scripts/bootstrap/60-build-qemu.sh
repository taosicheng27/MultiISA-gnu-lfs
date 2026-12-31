#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从剔除全部异构预编译二进制后的官方 QEMU 11.2.0 源码树 + patches/bootstrap/qemu-11.2.0/0001..0008
#          出发，使用 5-ISA Clang/LLD 从汇编源码 vdso.S 构建主流四架构 vdso*.so，一次性编译生成五指令集
#          全部 10 个模拟器（build/host/qemu-11.2.0/ 与 vendor/qemu/bin/）及纯源码 x86 引导 optionrom，
#          并执行用户态与系统态冒烟验证。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "usage: 60-build-qemu.sh [--force]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

FORCE_FLAG=()
(( FORCE )) && FORCE_FLAG+=(--force)
JOBS="$BOOTSTRAP_JOBS" bash "$ROOT/scripts/build-qemu-unified.sh" "${FORCE_FLAG[@]}"

HELLO_ELF="$BASELINE/hello/hello-linx64.elf"
if [[ -f "$HELLO_ELF" ]]; then
  hello_out="$(timeout --signal=TERM --kill-after=5s 30s "$BASELINE/qemu/bin/qemu-linx64" "$HELLO_ELF" 2>&1)" || {
    printf '%s\n' "$hello_out" >&2
    die "MultiISA-QEMU 11.2.0 qemu-linx64 user-mode smoke test failed"
  }
  [[ "$hello_out" == *"Hello, Linx!"* ]] || die "unexpected hello output: $hello_out"
  log "[60] smoke test PASS: qemu-linx64 (11.2.0) -> 'Hello, Linx!'"
fi

if [[ -f "$VMLINUX" && -f "$PROOF_INITRD" ]]; then
  SYS_LOG="$BOOT_LOG_DIR/60-qemu-system-smoke.log"
  if ! QEMU_BOOT_ERROR_RE='Unable to handle kernel|Oops' \
       qemu_boot_retry "$SYS_LOG" 20 "linx_pc_watch: pc=0x10002" -- \
       env \
         "LINX_DEBUG_PC_WATCH=0x10000,0x10002" \
         "LINX_DEBUG_PC_WATCH_HIT_LIMIT=1" \
         "LINX_DEBUG_PC_WATCH_PRINT=1" \
         "$BASELINE/qemu/bin/qemu-system-linx64" \
         -display none -serial stdio -monitor none -machine virt -m 512M -smp 1 \
         -kernel "$VMLINUX" \
         -initrd "$PROOF_INITRD" \
         -append 'lpj=1000000 loglevel=1 console=ttyS0 earlycon panic=-1' \
         -bios none; then
    tail -n 40 "$SYS_LOG" >&2
    die "Baseline-Kernel+MultiISA-QEMU 11.2.0 system smoke failed; see $SYS_LOG"
  fi
  grep -Fq 'linx_pc_watch: pc=0x10000' "$SYS_LOG" || { tail -n 40 "$SYS_LOG" >&2; die "system smoke missed pc=0x10000"; }
  log "[60] smoke test PASS: qemu-system-linx64 (11.2.0) booted Baseline-Kernel vmlinux to userspace pc=0x10000/0x10002"
fi

log "[60] MultiISA-QEMU 11.2.0 ready (10x MultiISA emulators, zero foreign prebuilt blobs): $BASELINE/qemu/bin & $QEMU_BIN_DIR"
