#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 从官方 GNU GRUB 2.14 源码包（vendor/lfs13.1sd/grub-2.14.tar.xz）纯源码构建
# 主流四架构（x86_64 / aarch64 / riscv64 / loongarch64）的 UEFI standalone 工具与模块，
# 彻底替代 Debian grub-efi-*.deb 预编译二进制包。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

ARCH_TARGET="${LFS_TARGET_NAME:-x86_64}"
FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --target) ARCH_TARGET="$2"; shift 2 ;;
    --force) FORCE=1; shift ;;
    -h|--help)
      echo "usage: build-grub-efi.sh --target <x86_64|aarch64|riscv64|loongarch64> [--force]"
      exit 0
      ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

export LFS_TARGET_NAME="$ARCH_TARGET"
# shellcheck source=./lfs/00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

case "$TARGET_NAME" in
  x86_64)      GRUB_CPU="x86_64";      GRUB_FORMAT="x86_64-efi" ;;
  aarch64)     GRUB_CPU="aarch64";     GRUB_FORMAT="arm64-efi" ;;
  riscv64)     GRUB_CPU="riscv64";     GRUB_FORMAT="riscv64-efi" ;;
  loongarch64) GRUB_CPU="loongarch64"; GRUB_FORMAT="loongarch64-efi" ;;
  *) die "build-grub-efi.sh supports mainstream UEFI targets only (got $TARGET_NAME)" ;;
esac

PREFIX="$TARGET_HOST_BUILD_ROOT/grub-efi"
if (( FORCE == 0 )) && [[ -x "$PREFIX/bin/grub-mkstandalone" && -f "$PREFIX/lib/grub/$GRUB_FORMAT/modinfo.sh" ]]; then
  log "reusing existing pure-source GRUB $GRUB_VERSION ($GRUB_FORMAT) in $PREFIX"
  exit 0
fi

GRUB_TARBALL="$LFS_PACKAGES/grub-${GRUB_VERSION}.tar.xz"
require_file "$GRUB_TARBALL"
require_exec "$LFS_TOOLS/bin/$LFS_TGT-gcc"
require_exec "$LFS_TOOLS/bin/$LFS_TGT-objcopy"
require_exec "$LFS_TOOLS/bin/$LFS_TGT-strip"
require_exec "$LFS_TOOLS/bin/$LFS_TGT-nm"
require_exec "$LFS_TOOLS/bin/$LFS_TGT-ranlib"

WORK_DIR="$LFS_BUILD/grub-${GRUB_VERSION}-efi"
SRC_DIR="$WORK_DIR/src"
BLD_DIR="$WORK_DIR/build"
LOG="$LFS_LOGS_DIR/grub-efi-build.log"
rm -rf "$WORK_DIR" "$PREFIX"
mkdir -p "$SRC_DIR" "$BLD_DIR" "$PREFIX" "$LFS_LOGS_DIR"

tar -xf "$GRUB_TARBALL" --strip-components=1 -C "$SRC_DIR"
# Ensure extra_deps.lst exists in both source and out-of-tree build grub-core/
# (GRUB 2.12+/2.14 Makefile uses bare `cat kernel_syms.lst extra_deps.lst`).
if [[ ! -f "$SRC_DIR/grub-core/extra_deps.lst" ]]; then
  printf 'depends bli part_gpt\n' >"$SRC_DIR/grub-core/extra_deps.lst"
fi
mkdir -p "$BLD_DIR/grub-core"
cp -f "$SRC_DIR/grub-core/extra_deps.lst" "$BLD_DIR/grub-core/extra_deps.lst"

log "configuring pure-source GNU GRUB $GRUB_VERSION ($GRUB_FORMAT, target=$LFS_TGT)"
(
  cd "$BLD_DIR"
  env \
    CC="cc" \
    HOST_CC="cc" \
    BUILD_CC="cc" \
    TARGET_CC="$LFS_TOOLS/bin/$LFS_TGT-gcc" \
    TARGET_OBJCOPY="$LFS_TOOLS/bin/$LFS_TGT-objcopy" \
    TARGET_STRIP="$LFS_TOOLS/bin/$LFS_TGT-strip" \
    TARGET_NM="$LFS_TOOLS/bin/$LFS_TGT-nm" \
    TARGET_RANLIB="$LFS_TOOLS/bin/$LFS_TGT-ranlib" \
    CFLAGS="-O2" \
    TARGET_CFLAGS="-Os -fno-stack-protector" \
    "$SRC_DIR/configure" \
      --prefix="$PREFIX" \
      --build="$TARGET_BUILD_TRIPLET" \
      --target="$GRUB_CPU" \
      --with-platform=efi \
      --disable-efiemu \
      --disable-werror \
      --disable-nls \
      --disable-grub-mkfont \
      --disable-grub-mount \
      --disable-device-mapper \
      --disable-libzfs
  make -j"$JOBS"
  make -j1 install
) >"$LOG" 2>&1 || { tail -n 80 "$LOG" >&2; die "pure-source GRUB $GRUB_VERSION ($GRUB_FORMAT) build failed; see $LOG"; }

require_exec "$PREFIX/bin/grub-mkstandalone"
require_dir "$PREFIX/lib/grub/$GRUB_FORMAT"
rm -rf "$WORK_DIR"
log "pure-source GRUB $GRUB_VERSION ($GRUB_FORMAT) ready: $PREFIX/bin/grub-mkstandalone"
