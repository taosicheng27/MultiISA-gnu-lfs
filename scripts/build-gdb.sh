#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 构建 host 侧 gdb-multiarch / Linx64 交叉 GDB。
# 输入：vendor/lfs13.1sd/gdb-18.1.tar.xz + patches/targets/linx64/gdb/0001..0005
# 输出：out/targets/linx64/gdb/bin/{linx64-unknown-linux-gnu-gdb,gdb,gdb-multiarch}
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

TARBALL="$LFS_PACKAGES/gdb-18.1.tar.xz"
SRC="$TARGET_SRC_ROOT/gdb-18.1"
BUILD="$TARGET_HOST_BUILD_ROOT/gdb-linx"
OUT="$TARGET_OUT_ROOT/gdb"
LOG="$LOGS_ROOT/gdb-linx.log"
JOBS="${JOBS:-4}"

require_file "$TARBALL"
require_file "$TARGET_PATCH_DIR/gdb/0001-linx-bfd-opcodes.patch"
require_file "$TARGET_PATCH_DIR/gdb/0002-linx-gdb-target.patch"
require_file "$TARGET_PATCH_DIR/gdb/0003-linx-gdbserver.patch"
require_file "$TARGET_PATCH_DIR/gdb/0004-linx-linux-native.patch"
require_file "$TARGET_PATCH_DIR/gdb/0005-linx-software-single-step.patch"
mkdir -p "$TARGET_SRC_ROOT" "$LOGS_ROOT"

if [[ ! -d "$SRC" ]]; then
  log "extracting gdb-18.1"
  tar -xf "$TARBALL" -C "$TARGET_SRC_ROOT"
fi

if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
  log "MANUAL_DEV=1: skip GDB patch series, build hand-maintained $SRC"
fi
if [[ "${MANUAL_DEV:-0}" != "1" ]] && ! grep -q 'linx64\*)' "$SRC/bfd/config.bfd"; then
  log "applying 0001-linx-bfd-opcodes.patch"
  patch -p1 -d "$SRC" <"$TARGET_PATCH_DIR/gdb/0001-linx-bfd-opcodes.patch" \
    >>"$LOG" 2>&1 || die "patch 0001 failed; see $LOG"
fi
if [[ "${MANUAL_DEV:-0}" != "1" ]] && [[ ! -f "$SRC/gdb/linx-tdep.c" ]]; then
  log "applying 0002-linx-gdb-target.patch"
  patch -p1 -d "$SRC" <"$TARGET_PATCH_DIR/gdb/0002-linx-gdb-target.patch" \
    >>"$LOG" 2>&1 || die "patch 0002 failed; see $LOG"
fi
if [[ "${MANUAL_DEV:-0}" != "1" ]] && ! grep -qF 'linx*-*-linux*)' "$SRC/gdb/configure.host"; then
  log "applying 0003-linx-gdbserver.patch"
  patch -p1 -d "$SRC" <"$TARGET_PATCH_DIR/gdb/0003-linx-gdbserver.patch" \
    >>"$LOG" 2>&1 || die "patch 0003 failed; see $LOG"
fi
if [[ "${MANUAL_DEV:-0}" != "1" ]] && [[ ! -f "$SRC/gdb/linx-linux-nat.c" ]]; then
  log "applying 0004-linx-linux-native.patch"
  patch -p1 -d "$SRC" <"$TARGET_PATCH_DIR/gdb/0004-linx-linux-native.patch" \
    >>"$LOG" 2>&1 || die "patch 0004 failed; see $LOG"
fi
if [[ "${MANUAL_DEV:-0}" != "1" ]] && ! grep -q 'linx_software_single_step' "$SRC/gdb/linx-tdep.c"; then
  log "applying 0005-linx-software-single-step.patch"
  patch -p1 -d "$SRC" <"$TARGET_PATCH_DIR/gdb/0005-linx-software-single-step.patch" \
    >>"$LOG" 2>&1 || die "patch 0005 failed; see $LOG"
fi

if [[ ! -f "$BUILD/Makefile" ]]; then
  log "configuring host gdb-multiarch for linx64"
  mkdir -p "$BUILD"
  (
    cd "$BUILD"
    "$SRC/configure" \
      --target=linx64-unknown-linux-gnu \
      --enable-targets=all \
      --prefix="$OUT" \
      --disable-nls --disable-werror --disable-sim --disable-gdbserver \
      --disable-binutils --disable-gas --disable-ld --disable-gprof \
      --disable-gprofng --disable-gold --with-python=no
  ) >>"$LOG" 2>&1 || die "configure failed; see $LOG"
fi

log "building host gdb"
make -C "$BUILD" -j"$JOBS" all-gdb >>"$LOG" 2>&1 || die "build failed; see $LOG"

log "installing into $OUT"
rm -rf "$OUT"
mkdir -p "$OUT"
make -C "$BUILD" install-gdb >>"$LOG" 2>&1 || die "install failed; see $LOG"

GDB="$OUT/bin/linx64-unknown-linux-gnu-gdb"
require_exec "$GDB"
ln -sfn linx64-unknown-linux-gnu-gdb "$OUT/bin/gdb"
ln -sfn linx64-unknown-linux-gnu-gdb "$OUT/bin/gdb-multiarch"

"$OUT/bin/gdb-multiarch" --version | head -1
log "installed host gdb-multiarch into $OUT/bin"
