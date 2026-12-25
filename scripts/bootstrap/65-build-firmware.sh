#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从锁定官方上游源码构建主流四架构虚拟固件（100% 零预编译二进制）：
#   - SeaBIOS SeaBIOS (rel-1.16.3) : bios-256k.bin, bios.bin, vgabios-stdvga.bin (x86_64)
#   - OpenSBI OpenSBI (v1.6)       : opensbi-riscv64-generic-fw_dynamic.bin (riscv64, LLVM=1)
#   - EDK2 EDK2 (202408.01)     : BaseTools + x86_64 OVMF（及任何当前具备交叉 GCC 的架构）
#   （注：aarch64 / riscv64 / loongarch64 的 EDK2 固件若引导时尚未具备宿主交叉 GCC，
#    由 scripts/build-edk2-firmware.sh 在各目标第 5 章纯源码 GCC 就绪后自动构建并缓存至 vendor/firmware/。）
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "usage: 65-build-firmware.sh [--force]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

mkdir -p "$FIRMWARE_DIR" "$BASELINE/qemu/share/qemu"

# 1. SeaBIOS: SeaBIOS (bios-256k.bin, bios.bin, vgabios-stdvga.bin)
SEABIOS_SRC="${FIRMWARE_SRC_ROOT}/seabios"
QEMU_ROMS="${GNU_LFS}/src/targets/linx64/qemu-linx/roms"
SEABIOS_LOG="$BOOT_LOG_DIR/65-seabios.log"

if (( FORCE == 0 )) && [[ -f "$FIRMWARE_DIR/bios-256k.bin" && -f "$FIRMWARE_DIR/vgabios-stdvga.bin" ]]; then
  log "[65] reusing existing pure-source SeaBIOS in $FIRMWARE_DIR"
else
  require_dir "$SEABIOS_SRC"
  require_dir "$QEMU_ROMS"
  SB_WORK="$BOOT_WORK/build/seabios"
  rm -rf "$SB_WORK"
  mkdir -p "$SB_WORK"
  tar -C "$SEABIOS_SRC" -cf - . | tar -C "$SB_WORK" -xf -

  log "[65] building SeaBIOS SeaBIOS from source (bios-256k.bin, bios.bin, vgabios-stdvga.bin)"
  : >"$SEABIOS_LOG"
  for variant in "seabios-256k:bios-256k.bin:bios.bin" "seabios-128k:bios.bin:bios.bin" "vga-stdvga:vgabios-stdvga.bin:vgabios.bin"; do
    IFS=: read -r cfg out_name built_name <<<"$variant"
    bdir="$SB_WORK/builds/$cfg"
    mkdir -p "$bdir"
    cp -f "$QEMU_ROMS/config.$cfg" "$bdir/.config"
    make -C "$SB_WORK" EXTRAVERSION="-multiisa" KCONFIG_CONFIG="$bdir/.config" OUT="$bdir/" oldnoconfig >>"$SEABIOS_LOG" 2>&1
    make -C "$SB_WORK" -j"$BOOTSTRAP_JOBS" EXTRAVERSION="-multiisa" KCONFIG_CONFIG="$bdir/.config" OUT="$bdir/" all >>"$SEABIOS_LOG" 2>&1 \
      || { tail -n 50 "$SEABIOS_LOG" >&2; die "SeaBIOS ($cfg) build failed; see $SEABIOS_LOG"; }
    require_file "$bdir/$built_name"
    cp -f "$bdir/$built_name" "$FIRMWARE_DIR/$out_name"
    cp -f "$bdir/$built_name" "$BASELINE/qemu/share/qemu/$out_name"
  done
  ln -sfn vgabios-stdvga.bin "$BASELINE/qemu/share/qemu/vgabios.bin"
  log "[65] SeaBIOS SeaBIOS ready"
fi

# 2. OpenSBI: OpenSBI v1.6 (opensbi-riscv64-generic-fw_dynamic.bin via LLVM-Toolchain Clang/LLD)
OPENSBI_SRC="${FIRMWARE_SRC_ROOT}/opensbi"
OPENSBI_LOG="$BOOT_LOG_DIR/65-opensbi.log"
OPENSBI_OUT="opensbi-riscv64-generic-fw_dynamic.bin"

if (( FORCE == 0 )) && [[ -f "$FIRMWARE_DIR/$OPENSBI_OUT" ]]; then
  log "[65] reusing existing pure-source OpenSBI in $FIRMWARE_DIR/$OPENSBI_OUT"
else
  require_dir "$OPENSBI_SRC"
  require_exec "$LLVM_BIN/clang"
  OSBI_BUILD="$BOOT_WORK/build/opensbi-rv64"
  rm -rf "$OSBI_BUILD"
  mkdir -p "$OSBI_BUILD"

  log "[65] building OpenSBI OpenSBI v1.6 from source (PLATFORM=generic, LLVM=1)"
  env "PATH=$LLVM_BIN:$PATH" \
    make -C "$OPENSBI_SRC" O="$OSBI_BUILD" PLATFORM=generic LLVM=1 FW_PIC=y \
      -j"$BOOTSTRAP_JOBS" >"$OPENSBI_LOG" 2>&1 \
    || { tail -n 60 "$OPENSBI_LOG" >&2; die "OpenSBI build failed; see $OPENSBI_LOG"; }

  FW_BIN="$OSBI_BUILD/platform/generic/firmware/fw_dynamic.bin"
  require_file "$FW_BIN"
  cp -f "$FW_BIN" "$FIRMWARE_DIR/$OPENSBI_OUT"
  cp -f "$FW_BIN" "$BASELINE/qemu/share/qemu/$OPENSBI_OUT"
  log "[65] OpenSBI ready: $FIRMWARE_DIR/$OPENSBI_OUT"
fi

# 3. EDK2: EDK2 x86_64 OVMF (and any architecture with cross-GCC already present)
FORCE_FLAG=()
(( FORCE )) && FORCE_FLAG+=(--force)
bash "$ROOT/scripts/build-edk2-firmware.sh" --target x86_64 "${FORCE_FLAG[@]}"
for opt_arch in aarch64 riscv64 loongarch64; do
  if bash "$ROOT/scripts/build-edk2-firmware.sh" --probe-toolchain --target "$opt_arch" >/dev/null 2>&1; then
    bash "$ROOT/scripts/build-edk2-firmware.sh" --target "$opt_arch" "${FORCE_FLAG[@]}"
  else
    log "[65] deferring pure-source EDK2 ($opt_arch) until chapter05 cross-GCC ($opt_arch) is built"
  fi
done

log "[65] pure-source bootstrap firmware stage complete: $FIRMWARE_DIR"
