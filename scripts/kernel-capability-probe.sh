#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# linx64 kernel/runtime capability probe: SMP/IPI, KGDB, EFI stub / real UEFI.
# Writes a reproducible report to logs/targets/linx64/lfs/kernel-capability-probe.txt
# and prints it.  Informational (exit 0) unless the target is unsupported.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

[[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]] ||
  { echo "SKIP: linx64-specific capability probe (target=$TARGET_NAME)"; exit 0; }

KERNEL="${KERNEL:-$LFS/$TARGET_KERNEL_BOOT_IMAGE}"
QEMU_BIN="${QEMU_SYSTEM_BIN:-$TARGET_HOST_BUILD_ROOT/qemu-system-gtk/qemu-system-linx64}"
[[ -x "$QEMU_BIN" ]] || QEMU_BIN="$QEMU_SYSTEM"
CFG="$LFS/boot/config-$TARGET_KERNEL_VERSION"
[[ -f "$CFG" ]] || CFG="$TARGET_KERNEL_ROOT/arch/linx/configs/$TARGET_KERNEL_CONFIG"
OUT="${KERNEL_CAPABILITY_REPORT:-$LFS_LOGS_DIR/kernel-capability-probe.txt}"
mkdir -p "$(dirname "$OUT")" "$TMP_ROOT"
require_file "$KERNEL"
require_file "$CFG"

cfg_state() {
  local opt="$1"
  if grep -q "^CONFIG_${opt}=y$" "$CFG"; then
    echo "y"
  elif grep -q "^CONFIG_${opt}=m$" "$CFG"; then
    echo "m"
  elif grep -q "^# CONFIG_${opt} is not set$" "$CFG"; then
    echo "n"
  else
    echo "unset"
  fi
}

src_file_state() {
  local rel="$1"
  if [[ -f "$TARGET_KERNEL_ROOT/$rel" ]]; then echo "present"; else echo "missing"; fi
}

qemu_test_lock
WORK="$(mktemp -d --tmpdir="$TMP_ROOT" kernel-capability.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

smp2_log="$WORK/smp2.log"
set +e
timeout 8 "$QEMU_BIN" -machine virt -m 512M -smp 2 \
  -kernel "$KERNEL" -display none -serial none -monitor none \
  -append 'console=ttyS0' -bios none >"$smp2_log" 2>&1
smp2_rc=$?
set -e
smp2_note="$(grep -aE 'supports either 1 PE or Core4|requires one thread per PE' "$smp2_log" | head -1 || true)"
[[ -n "$smp2_note" ]] || smp2_note="$(head -n 1 "$smp2_log" 2>/dev/null || true)"

fw_log="$WORK/fw.log"
set +e
timeout 5 "$QEMU_BIN" -machine virt -bios default \
  -display none -monitor none -serial stdio </dev/null >"$fw_log" 2>&1
fw_rc=$?
set -e
fw_note="$(grep -aE 'missing -kernel|no boot disk|UEFI|BIOS' "$fw_log" | head -2 | tr '\n' ';' || true)"

grub_linx="absent (GRUB 2.14 has no linx64 platform; mainstream targets build standalone EFI from vendor/lfs13.1sd/grub-2.14.tar.xz)"

{
  printf 'target: %s\n' "$TARGET_NAME"
  printf 'kernel: %s\n' "$KERNEL"
  printf 'kernel_sha256: %s\n' "$(sha256sum "$KERNEL" | awk '{print $1}')"
  printf 'kernel_config: %s\n' "$CFG"
  printf 'qemu: %s\n' "$QEMU_BIN"
  printf 'date: %s\n' "$(date -u '+%F %T UTC')"
  printf '\n[config]\n'
  for opt in SMP NR_CPUS HOTPLUG_CPU LINX_INTC LINX_INTC_DRIVER EFI EFI_STUB \
             KGDB KGDB_SERIAL_CONSOLE KGDB_KDB DEBUG_INFO_DWARF4 BLK_DEV_INITRD \
             VIRTIO_BLK MQ_IOSCHED_DEADLINE MQ_IOSCHED_KYBER; do
    printf 'CONFIG_%s=%s\n' "$opt" "$(cfg_state "$opt")"
  done
  printf '\n[source]\n'
  for f in arch/linx/kernel/smp.c arch/linx/kernel/smpboot.c arch/linx/kernel/cpu_ops.c \
           arch/linx/kernel/cpu_ops_lisc.c arch/linx/kernel/cpu_ops_spinwait.c \
           arch/linx/include/asm/smp.h drivers/irqchip/irq-linx-intc.c \
           arch/linx/include/asm/kgdb.h arch/linx/kernel/kgdb.c \
           arch/linx/include/asm/efi.h arch/linx/kernel/efi.c arch/linx/kernel/efi-header.S; do
    printf '%s: %s\n' "$f" "$(src_file_state "$f")"
  done
  printf '\n[qemu]\n'
  printf 'smp2_probe_rc=%s note=%s\n' "$smp2_rc" "${smp2_note:-none}"
  printf 'firmware_probe_rc=%s note=%s\n' "$fw_rc" "${fw_note:-none}"
  printf 'grub_linx_support: %s\n' "$grub_linx"
  printf '\n[assessment]\n'
  printf 'SMP/IPI: kernel CONFIG_SMP=%s; QEMU linx virt only models 1 PE or bounded Core4 (-smp 4), rejects -smp 2; FDT emits only /cpus/cpu@0; arch/linx SMP scaffolding is RISC-V-derived and incomplete (lisc_cpu_stop recursion; riscv_* names); lxic_ipi_ops registration is gated by CONFIG_LINX_INTC which is disabled.\n' "$(cfg_state SMP)"
  printf 'KGDB: CONFIG_KGDB=%s; arch/linx/kernel/kgdb.c is missing; asm/kgdb.h is RISC-V-derived (ebreak/sstatus) and not Linx-adapted. Working debug path remains QEMU gdbstub + target gdbserver.\n' "$(cfg_state KGDB)"
  printf 'EFI stub/real UEFI: CONFIG_EFI=%s CONFIG_EFI_STUB=%s; arch/linx/kernel/efi.c is missing; QEMU linx virt has no UEFI/BIOS firmware; GRUB linx support: %s. L4 uses the virt built-in MBR disk boot ROM instead of UEFI+GRUB.\n' "$(cfg_state EFI)" "$(cfg_state EFI_STUB)" "$grub_linx"
} >"$OUT"

cat "$OUT"
