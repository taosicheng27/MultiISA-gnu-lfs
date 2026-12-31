#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 一次编译统一生成五指令集（x86_64/aarch64/riscv64/loongarch64/linx64）的
# qemu-system-*（softmmu）与 qemu-<arch>（linux-user），100% 零预编译异构二进制：
#   - 源码基线：vendor/lfs13.1sd/qemu-11.2.0.tar.xz（剔除全部预编译 pc-bios/vdso blob）
#               + patches/bootstrap/qemu-11.2.0/0001..0008
#   - linux-user vDSO：由 5-ISA Clang/LLD 从 vdso.S 汇编纯源码构建并在编译后清理源码树临时物
#   - 输出目录：build/host/qemu-11.2.0/（QEMU_BIN_DIR）并同步至 vendor/qemu/bin/
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --force) FORCE=1; shift ;;
    -h|--help)
      echo "usage: build-qemu-unified.sh [--force]"
      exit 0
      ;;
    *) die "unknown argument: $1" ;;
  esac
done

SRC="${QEMU_WORK_SRC:-$QEMU_SRC}"
BUILD="${QEMU_UNIFIED_BUILD:-$QEMU_BIN_DIR}"
CONFIG_LOG="$LOGS_ROOT/qemu-11.2.0-unified-configure.log"
BUILD_LOG="$LOGS_ROOT/qemu-11.2.0-unified-build.log"
TARGET_LIST="x86_64-linux-user,aarch64-linux-user,riscv64-linux-user,loongarch64-linux-user,linx64-linux-user,x86_64-softmmu,aarch64-softmmu,riscv64-softmmu,loongarch64-softmmu,linx64-softmmu"
BINARIES=(
  qemu-x86_64
  qemu-aarch64
  qemu-riscv64
  qemu-loongarch64
  qemu-linx64
  qemu-system-x86_64
  qemu-system-aarch64
  qemu-system-riscv64
  qemu-system-loongarch64
  qemu-system-linx64
)

ensure_qemu_11_2_0_source "$SRC"

all_present=1
for b in "${BINARIES[@]}"; do
  if [[ ! -x "$BUILD/$b" || -L "$BUILD/$b" ]]; then
    if [[ ! -x "$BUILD/$b" ]]; then
      all_present=0
      break
    fi
  fi
  if ! "$BUILD/$b" --version 2>/dev/null | grep -q "version 11\.2\.0"; then
    all_present=0
    break
  fi
done

if (( FORCE == 0 && all_present == 1 )); then
  log "reusing existing unified QEMU 11.2.0 binaries in $BUILD (use --force to rebuild)"
else
  BUILD_TMP="$TMP_ROOT/qemu-11.2.0-unified-build"
  rm -rf "$BUILD_TMP" "$BUILD"
  mkdir -p "$BUILD_TMP" "$BUILD" "$BASELINE/qemu/bin" "$BASELINE/qemu/share/qemu" "$LOGS_ROOT"

  trap 'clean_qemu_temp_vdsos "$SRC"' EXIT
  log "compiling 4-ISA linux-user vdso*.so purely from vdso.S assembly via LLVM Clang/LLD"
  : >"$CONFIG_LOG"
  compile_pure_source_qemu_vdsos "$SRC" "$CONFIG_LOG"

  QEMU_GTK_FLAGS=(--disable-gtk)
  if pkg-config --exists gtk+-3.0 2>/dev/null; then
    QEMU_GTK_FLAGS=(--enable-gtk)
  fi

  QEMU_CFG_ENV=()
  if [[ -d "$BASELINE/qemu/model/linx" ]]; then
    QEMU_CFG_ENV+=("LINX_MODEL_INCLUDE=$BASELINE/qemu/model")
  fi

  log "configuring unified QEMU 11.2.0 (5 softmmu + 5 linux-user) in $BUILD_TMP (JOBS=$JOBS)"
  (
    cd "$BUILD_TMP"
    env "${QEMU_CFG_ENV[@]}" \
      "$SRC/configure" \
        --prefix=/usr/local \
        --target-list="$TARGET_LIST" \
        --extra-cflags="-ffile-prefix-map=$WORKSPACE=. -ffile-prefix-map=$BUILD_TMP=." \
        --extra-cxxflags="-ffile-prefix-map=$WORKSPACE=. -ffile-prefix-map=$BUILD_TMP=." \
        --enable-plugins \
        --disable-download \
        --disable-install-blobs \
        --disable-docs \
        --disable-werror \
        --disable-sdl \
        --disable-vnc \
        --disable-spice \
        --disable-opengl \
        --disable-curses \
        --disable-brlapi \
        --disable-libudev \
        --disable-libusb \
        --disable-vde \
        --disable-blkio \
        --disable-capstone \
        --disable-seccomp \
        --disable-debug-info \
        "${QEMU_GTK_FLAGS[@]}"
  ) >>"$CONFIG_LOG" 2>&1 || {
    tail -n 50 "$CONFIG_LOG" >&2
    die "unified QEMU 11.2.0 configure failed; see $CONFIG_LOG"
  }

  if grep -q '^werror = true$' "$BUILD_TMP/config-meson.cross" 2>/dev/null; then
    sed -i 's/^werror = true$/werror = false/' "$BUILD_TMP/config-meson.cross"
    (cd "$BUILD_TMP" && pyvenv/bin/meson --internal regenerate "$SRC" .) \
      >>"$CONFIG_LOG" 2>&1 || die "meson regenerate failed; see $CONFIG_LOG"
  fi

  log "building 10 unified QEMU 11.2.0 binaries with -j$JOBS (log=$BUILD_LOG)"
  : >"$BUILD_LOG"
  if ! ninja -C "$BUILD_TMP" -j "$JOBS" "${BINARIES[@]}" >>"$BUILD_LOG" 2>&1; then
    tail -n 80 "$BUILD_LOG" >&2
    die "unified QEMU 11.2.0 ninja failed; see $BUILD_LOG"
  fi

  if [[ -f "$BUILD_TMP/pc-bios/optionrom/Makefile" ]]; then
    make -C "$BUILD_TMP/pc-bios/optionrom" -j "$JOBS" >>"$BUILD_LOG" 2>&1 \
      || { tail -n 60 "$BUILD_LOG" >&2; die "QEMU x86 optionrom build failed; see $BUILD_LOG"; }
    for rom in "$BUILD_TMP"/pc-bios/optionrom/*.bin; do
      [[ -f "$rom" ]] && cp -f "$rom" "$BASELINE/qemu/share/qemu/$(basename "$rom")"
    done
  fi
  if [[ -d "$SRC/pc-bios/keymaps" ]]; then
    rm -rf "$BASELINE/qemu/share/qemu/keymaps"
    cp -a "$SRC/pc-bios/keymaps" "$BASELINE/qemu/share/qemu/keymaps"
  fi
  [[ -f "$SRC/COPYING" ]] && cp -f "$SRC/COPYING" "$BASELINE/qemu/COPYING"

  clean_qemu_temp_vdsos "$SRC"
  trap - EXIT

  for b in "${BINARIES[@]}"; do
    require_exec "$BUILD_TMP/$b"
    cp -f "$BUILD_TMP/$b" "$BASELINE/qemu/bin/$b"
    strip --strip-debug "$BASELINE/qemu/bin/$b" 2>/dev/null || true
    cp -f "$BASELINE/qemu/bin/$b" "$BUILD/$b"
  done
  rm -rf "$BUILD_TMP"
fi

# 统一构建默认 prefix 为 /usr/local；将 qemu-bundle 链接到工作区纯源码生成的固件目录
# （vendor/qemu/share/qemu，内含纯源码 SeaBIOS、OpenSBI 1.8.1 与 optionrom，零预编译异构 blob）。
mkdir -p "$BUILD/qemu-bundle/usr/local/share" "$BASELINE/qemu/share/qemu"
for fw_file in bios-256k.bin bios.bin vgabios-stdvga.bin opensbi-riscv64-generic-fw_dynamic.bin; do
  if [[ -f "$FIRMWARE_DIR/$fw_file" && ! -f "$BASELINE/qemu/share/qemu/$fw_file" ]]; then
    cp -f "$FIRMWARE_DIR/$fw_file" "$BASELINE/qemu/share/qemu/$fw_file"
  fi
done
if [[ -f "$BASELINE/qemu/share/qemu/vgabios-stdvga.bin" ]]; then
  ln -sfn vgabios-stdvga.bin "$BASELINE/qemu/share/qemu/vgabios.bin"
fi
rel_share="$(realpath --relative-to="$BUILD/qemu-bundle/usr/local/share" "$BASELINE/qemu/share/qemu")"
ln -sfn "$rel_share" "$BUILD/qemu-bundle/usr/local/share/qemu"
ln -sfn "$rel_share" "$BUILD/qemu-bundle/usr/local/share/qemu-firmware"
log "QEMU pure-source firmware bundle linked: $BUILD/qemu-bundle/usr/local/share/qemu -> $BASELINE/qemu/share/qemu"

for b in "${BINARIES[@]}"; do
  require_exec "$BUILD/$b"
  "$BUILD/$b" --version >/dev/null 2>&1 || die "QEMU binary check failed: $BUILD/$b"
done

log "unified QEMU 11.2.0 OK (5 softmmu + 5 linux-user, zero foreign blobs): $BUILD"
for b in "${BINARIES[@]}"; do
  printf '  %s\n' "$BUILD/$b"
done
