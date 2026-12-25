#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 构建 LinxISA GNU GCC（all-gcc：cc1 等）。
# 输入：vendor/lfs13.1sd/gcc-16.2.0.tar.xz + patches/targets/linx64/gcc/*.patch（按序列叠加）
# 输出：build/targets/linx64/host/gcc-linx/gcc/cc1
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

SRC="$TARGET_SRC_ROOT/gcc-16.2.0"
BUILD="$TARGET_HOST_BUILD_ROOT/gcc-linx"
LOG="$LOGS_ROOT/gcc-linx.log"
JOBS="${JOBS:-4}"

require_file "$LFS_PACKAGES/gcc-16.2.0.tar.xz"
require_file "$TARGET_PATCH_DIR/gcc/0001-linx-skeleton.patch"
mkdir -p "$TARGET_SRC_ROOT" "$LOGS_ROOT"

if [[ ! -d "$SRC" ]]; then
  log "extracting gcc-16.2.0"
  tar -xf "$LFS_PACKAGES/gcc-16.2.0.tar.xz" -C "$TARGET_SRC_ROOT"
fi

# Apply the Linx port patch series (0001 skeleton, then incremental fixes).
# The series modifies files created by 0001, so a whole-series reverse dry-run
# is not a valid idempotence check; detect the already-applied tree by markers.
if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
  log "MANUAL_DEV=1: skip GCC patch series, build hand-maintained $SRC"
elif [[ -f "$SRC/gcc/config/linx/linx.h" && -f "$SRC/gcc/config/linx/linx-blockify.cc" ]]; then
  log "gcc Linx patch series already applied"
else
  for patch_file in "$TARGET_PATCH_DIR"/gcc/*.patch; do
    [[ -e "$patch_file" ]] || continue
    if patch -Np1 --dry-run -d "$SRC" <"$patch_file" >/dev/null 2>&1; then
      log "applying $(basename "$patch_file")"
      patch -Np1 -d "$SRC" <"$patch_file" >>"$LOG" 2>&1 \
        || die "patch failed: $patch_file; see $LOG"
    else
      die "gcc patch does not apply: $patch_file"
    fi
  done
fi

if [[ ! -f "$BUILD/Makefile" ]]; then
  log "configuring"
  mkdir -p "$BUILD"
  (
    cd "$BUILD"
    "$SRC/configure" \
      --target=linx64-unknown-linux-gnu \
      --disable-bootstrap --disable-multilib --disable-nls \
      --disable-libssp --disable-libquadmath --disable-libgomp \
      --disable-libatomic --disable-libvtv --disable-libsanitizer \
      --without-isl --with-system-zlib \
      --prefix="$TARGET_OUT_ROOT/gcc" \
      --enable-languages=c,lto \
      --program-transform-name=s'&^&linx64-unknown-linux-gnu-&' \
      --disable-year2038
  ) >>"$LOG" 2>&1 || die "configure failed; see $LOG"
fi

log "building all-gcc"
make -C "$BUILD" -j"$JOBS" all-gcc >>"$LOG" 2>&1 \
  || die "build failed; see $LOG"

log "cc1: $BUILD/gcc/cc1"
