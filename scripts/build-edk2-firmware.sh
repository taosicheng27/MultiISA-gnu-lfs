#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 从锁定官方 TianoCore EDK2 源码树（src/firmware/edk2，edk2-stable202408.01）纯源码构建
# 四大主流架构的 UEFI 虚拟固件（OVMF / ArmVirtQemu / RiscVVirtQemu / LoongArchVirtQemu），
# 输出至 vendor/firmware/（及 vendor/qemu/share/qemu/），100% 消除预编译固件二进制。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

ARCH_TARGET="x86_64"
FORCE=0
PROBE_ONLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --target) ARCH_TARGET="$2"; shift 2 ;;
    --force) FORCE=1; shift ;;
    --probe-toolchain) PROBE_ONLY=1; shift ;;
    -h|--help)
      echo "usage: build-edk2-firmware.sh --target <x86_64|aarch64|riscv64|loongarch64> [--force] [--probe-toolchain]"
      exit 0
      ;;
    *) die "unknown argument: $1" ;;
  esac
done

find_cross_prefix() {
  local t="$1"
  local lfs_bin="$GNU_LFS_ROOT/build/targets/$t/lfs/tools/bin"
  case "$t" in
    x86_64)
      if [[ "$(uname -m)" == "x86_64" ]] && command -v gcc >/dev/null 2>&1; then
        printf '%s\n' ""
        return 0
      elif [[ -x "$lfs_bin/x86_64-lfs-linux-gnu-gcc" ]]; then
        printf '%s\n' "$lfs_bin/x86_64-lfs-linux-gnu-"
        return 0
      fi
      ;;
    aarch64)
      if [[ -x "$lfs_bin/aarch64-unknown-linux-gnu-gcc" ]]; then
        printf '%s\n' "$lfs_bin/aarch64-unknown-linux-gnu-"
        return 0
      elif command -v aarch64-linux-gnu-gcc >/dev/null 2>&1; then
        printf '%s\n' "aarch64-linux-gnu-"
        return 0
      fi
      ;;
    riscv64)
      if [[ -x "$lfs_bin/riscv64-unknown-linux-gnu-gcc" ]]; then
        printf '%s\n' "$lfs_bin/riscv64-unknown-linux-gnu-"
        return 0
      elif command -v riscv64-linux-gnu-gcc >/dev/null 2>&1; then
        printf '%s\n' "riscv64-linux-gnu-"
        return 0
      fi
      ;;
    loongarch64)
      if [[ -x "$lfs_bin/loongarch64-unknown-linux-gnu-gcc" ]]; then
        printf '%s\n' "$lfs_bin/loongarch64-unknown-linux-gnu-"
        return 0
      elif command -v loongarch64-linux-gnu-gcc >/dev/null 2>&1; then
        printf '%s\n' "loongarch64-linux-gnu-"
        return 0
      fi
      ;;
    *)
      return 1
      ;;
  esac
  return 1
}

if (( PROBE_ONLY )); then
  find_cross_prefix "$ARCH_TARGET" >/dev/null
  exit $?
fi

case "$ARCH_TARGET" in
  x86_64)
    CODE_OUT="edk2-x86_64-code.fd"
    VARS_OUT="edk2-i386-vars.fd"
    ;;
  aarch64)
    CODE_OUT="edk2-aarch64-code.fd"
    VARS_OUT="edk2-arm-vars.fd"
    ;;
  riscv64)
    CODE_OUT="edk2-riscv-code.fd"
    VARS_OUT="edk2-riscv-vars.fd"
    ;;
  loongarch64)
    CODE_OUT="edk2-loongarch64-code.fd"
    VARS_OUT="edk2-loongarch64-vars.fd"
    ;;
  *)
    die "unsupported EDK2 target: $ARCH_TARGET"
    ;;
esac

if (( FORCE == 0 )) && [[ -f "$FIRMWARE_DIR/$CODE_OUT" && -f "$FIRMWARE_DIR/$VARS_OUT" ]]; then
  log "reusing existing pure-source EDK2 firmware for $ARCH_TARGET: $FIRMWARE_DIR/$CODE_OUT"
  exit 0
fi

EDK2_SRC="$FIRMWARE_SRC_ROOT/edk2"
require_dir "$EDK2_SRC"
for cmd in gcc g++ make python3 nasm iasl truncate; do
  command -v "$cmd" >/dev/null 2>&1 || die "missing host tool for EDK2 source build: $cmd"
done

CROSS_PFX="$(find_cross_prefix "$ARCH_TARGET")" || \
  die "missing GCC cross-compiler for EDK2 ($ARCH_TARGET); build chapter05-gcc-pass1 for $ARCH_TARGET first"

WORK_DIR="$TMP_ROOT/edk2-build-$ARCH_TARGET"
LOG="$LOGS_ROOT/edk2-$ARCH_TARGET.log"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR/edk2" "$FIRMWARE_DIR" "$BASELINE/qemu/share/qemu" "$LOGS_ROOT"
tar -C "$EDK2_SRC" -cf - . | tar -C "$WORK_DIR/edk2" -xf -

log "building EDK2 ($ARCH_TARGET) purely from source (log=$LOG)"
(
  cd "$WORK_DIR/edk2"
  unset MAKEFLAGS MFLAGS
  export WORKSPACE="$WORK_DIR/edk2"
  export PACKAGES_PATH="$WORK_DIR/edk2"
  export EDK_TOOLS_PATH="$WORK_DIR/edk2/BaseTools"
  export CONF_PATH="$WORK_DIR/edk2/Conf"
  export PYTHON_COMMAND="python3"
  export PYTHONHASHSEED=1
  mkdir -p "$CONF_PATH"

  make -C BaseTools -j"$BOOTSTRAP_JOBS"
  # shellcheck disable=SC1091
  set +u
  source ./edksetup.sh BaseTools
  set -u

  # Strip PE/COFF CodeView NB10 host build paths (--zero) and remap C __FILE__
  # prefixes so all generated .fd firmware images pass strict path-neutral audits.
  python3 - "$CONF_PATH/tools_def.txt" "$WORK_DIR/edk2" "$GNU_LFS_ROOT" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
edk2_ws, repo_ws = sys.argv[2].encode(), sys.argv[3].encode()
raw = p.read_bytes()
raw = re.sub(
    rb"(?m)^(\*_\*_\*_GENFW_FLAGS[ \t]*=)[ \t]*(\r?)$",
    rb"\1 --zero\2",
    raw,
)
raw = re.sub(
    rb"(?m)^(DEFINE GCC_ALL_CC_FLAGS[ \t]*=[^\r\n]*)(\r?)$",
    rb"\1 -g0 -ffile-prefix-map=" + edk2_ws + rb"=. -ffile-prefix-map=" + repo_ws + rb"=.\2",
    raw,
)
p.write_bytes(raw)
PY

  COMMON_OPTS=(
    -D NETWORK_IP6_ENABLE=TRUE
    -D NETWORK_HTTP_BOOT_ENABLE=TRUE
    -D TPM2_ENABLE=TRUE
  )

  case "$ARCH_TARGET" in
    x86_64)
      if [[ -n "$CROSS_PFX" ]]; then
        export GCC5_X64_PREFIX="$CROSS_PFX"
      fi
      build -t GCC5 -a X64 -b RELEASE -n "$BOOTSTRAP_JOBS" \
        -p OvmfPkg/OvmfPkgX64.dsc "${COMMON_OPTS[@]}"
      cp -f Build/OvmfX64/RELEASE_GCC5/FV/OVMF_CODE.fd "$FIRMWARE_DIR/$CODE_OUT"
      cp -f Build/OvmfX64/RELEASE_GCC5/FV/OVMF_VARS.fd "$FIRMWARE_DIR/$VARS_OUT"
      ;;
    aarch64)
      export GCC5_AARCH64_PREFIX="$CROSS_PFX"
      build -t GCC5 -a AARCH64 -b RELEASE -n "$BOOTSTRAP_JOBS" \
        -p ArmVirtPkg/ArmVirtQemu.dsc "${COMMON_OPTS[@]}" \
        -D DEBUG_PRINT_ERROR_LEVEL=0x80000000 \
        --pcd PcdDxeNxMemoryProtectionPolicy=0xC000000000007FD1 \
        --pcd PcdUninstallMemAttrProtocol=TRUE
      cp -f Build/ArmVirtQemu-AARCH64/RELEASE_GCC5/FV/QEMU_EFI.fd "$FIRMWARE_DIR/$CODE_OUT"
      cp -f Build/ArmVirtQemu-AARCH64/RELEASE_GCC5/FV/QEMU_VARS.fd "$FIRMWARE_DIR/$VARS_OUT"
      truncate --size 64m "$FIRMWARE_DIR/$CODE_OUT"
      truncate --size 64m "$FIRMWARE_DIR/$VARS_OUT"
      ;;
    riscv64)
      export GCC5_RISCV64_PREFIX="$CROSS_PFX"
      build -t GCC5 -a RISCV64 -b RELEASE -n "$BOOTSTRAP_JOBS" \
        -p OvmfPkg/RiscVVirt/RiscVVirtQemu.dsc
      cp -f Build/RiscVVirtQemu/RELEASE_GCC5/FV/RISCV_VIRT_CODE.fd "$FIRMWARE_DIR/$CODE_OUT"
      cp -f Build/RiscVVirtQemu/RELEASE_GCC5/FV/RISCV_VIRT_VARS.fd "$FIRMWARE_DIR/$VARS_OUT"
      truncate --size 32m "$FIRMWARE_DIR/$CODE_OUT"
      truncate --size 32m "$FIRMWARE_DIR/$VARS_OUT"
      ;;
    loongarch64)
      export GCC5_LOONGARCH64_PREFIX="$CROSS_PFX"
      build -t GCC5 -a LOONGARCH64 -b RELEASE -n "$BOOTSTRAP_JOBS" \
        -p OvmfPkg/LoongArchVirt/LoongArchVirtQemu.dsc
      cp -f Build/LoongArchVirtQemu/RELEASE_GCC5/FV/QEMU_EFI.fd "$FIRMWARE_DIR/$CODE_OUT"
      cp -f Build/LoongArchVirtQemu/RELEASE_GCC5/FV/QEMU_VARS.fd "$FIRMWARE_DIR/$VARS_OUT"
      truncate --size 16m "$FIRMWARE_DIR/$CODE_OUT"
      truncate --size 16m "$FIRMWARE_DIR/$VARS_OUT"
      ;;
  esac
) >"$LOG" 2>&1 || { tail -n 80 "$LOG" >&2; die "EDK2 ($ARCH_TARGET) build failed; see $LOG"; }

require_file "$FIRMWARE_DIR/$CODE_OUT"
require_file "$FIRMWARE_DIR/$VARS_OUT"
cp -f "$FIRMWARE_DIR/$CODE_OUT" "$BASELINE/qemu/share/qemu/$CODE_OUT"
cp -f "$FIRMWARE_DIR/$VARS_OUT" "$BASELINE/qemu/share/qemu/$VARS_OUT"
rm -rf "$WORK_DIR"
log "pure-source EDK2 ($ARCH_TARGET) ready: $FIRMWARE_DIR/$CODE_OUT & $VARS_OUT"
