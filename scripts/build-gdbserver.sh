#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 构建目标端 gdbserver（交叉编译为目标 ELF，运行在目标 guest 内）。
# linx64: gdb-18.1 + patches/targets/linx64/gdb/0001..0003
# 主流架构: gdb-18.1 原生支持（无 Linx 补丁）
# 输出：out/targets/<t>/gdbserver/bin/gdbserver（strip-debug）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

TARBALL="$LFS_PACKAGES/gdb-18.1.tar.xz"
SRC="$TARGET_SRC_ROOT/gdb-18.1"
BUILD="$TARGET_HOST_BUILD_ROOT/gdbserver-$TARGET_NAME"
OUT="$TARGET_OUT_ROOT/gdbserver"
LOG="$LFS_LOGS_DIR/gdbserver-build.log"
JOBS="${JOBS:-$MAX_JOBS}"
CC="$LFS/tools/bin/$LFS_TGT-gcc"
CXX="$LFS/tools/bin/$LFS_TGT-g++"
AR="$LFS/tools/bin/$LFS_TGT-ar"
RANLIB="$LFS/tools/bin/$LFS_TGT-ranlib"
STRIP="$LFS/tools/bin/$LFS_TGT-strip"

require_file "$TARBALL"
require_exec "$CC"
require_exec "$CXX"
mkdir -p "$TARGET_SRC_ROOT" "$LFS_LOGS_DIR"

if [[ ! -d "$SRC" ]]; then
  log "extracting $(basename "$TARBALL") -> $TARGET_SRC_ROOT"
  tar -xf "$TARBALL" -C "$TARGET_SRC_ROOT"
fi

if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  require_file "$TARGET_PATCH_DIR/gdb/0001-linx-bfd-opcodes.patch"
  require_file "$TARGET_PATCH_DIR/gdb/0002-linx-gdb-target.patch"
  require_file "$TARGET_PATCH_DIR/gdb/0003-linx-gdbserver.patch"
  if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
    log "MANUAL_DEV=1: skip gdbserver patch series, build hand-maintained $SRC"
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
  if [[ "${MANUAL_DEV:-0}" != "1" ]] && [[ ! -f "$SRC/gdbserver/linux-linx-low.cc" ]]; then
    log "applying 0003-linx-gdbserver.patch"
    patch -p1 -d "$SRC" <"$TARGET_PATCH_DIR/gdb/0003-linx-gdbserver.patch" \
      >>"$LOG" 2>&1 || die "patch 0003 failed; see $LOG"
  fi
else
  log "mainstream target $TARGET_NAME: no target GDB patches"
fi

GDBSERVER_LDFLAGS=""
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  GDBSERVER_LDFLAGS="-pie"
fi

if [[ ! -f "$BUILD/Makefile" ]]; then
  log "configuring target gdbserver for $LFS_TGT"
  rm -rf "$BUILD"
  mkdir -p "$BUILD"
  (
    cd "$BUILD"
    PATH="$LFS/tools/bin:$PATH" \
    "$SRC/configure" \
      --build="$TARGET_BUILD_TRIPLET" \
      --host="$LFS_TGT" --target="$LFS_TGT" \
      --prefix="$OUT" \
      --disable-nls --disable-werror --disable-gdb \
      --disable-binutils --disable-gas --disable-ld --disable-gprof \
      --disable-gprofng --disable-gold --disable-sim --with-python=no \
      CC="$CC" CXX="$CXX" AR="$AR" RANLIB="$RANLIB" STRIP="$STRIP" \
      CFLAGS="-O2 -fPIC" CXXFLAGS="-O2 -fPIC" LDFLAGS="$GDBSERVER_LDFLAGS"
  ) >>"$LOG" 2>&1 || die "configure failed; see $LOG"
fi

log "building target gdbserver (jobs=$JOBS)"
PATH="$LFS/tools/bin:$PATH" make -C "$BUILD" -j"$JOBS" all-gdbserver \
  >>"$LOG" 2>&1 || die "build failed; see $LOG"

require_exec "$BUILD/gdbserver/gdbserver"
mkdir -p "$OUT/bin"
"$STRIP" --strip-debug "$BUILD/gdbserver/gdbserver" -o "$OUT/bin/gdbserver"
require_exec "$OUT/bin/gdbserver"

# Smoke: --version under qemu-user (or target loader for native x86_64).
smoke_out=""
if [[ "$TARGET_ARCH_LABEL" == "$(uname -m)" ]]; then
  smoke_out="$("$LFS$TARGET_DYNAMIC_LOADER_PATH" \
    --library-path "$LFS$TARGET_LIBDIR:$LFS$TARGET_SLIBDIR:$LFS/usr/lib:$LFS/lib64" \
    "$OUT/bin/gdbserver" --version 2>&1 | head -1 || true)"
elif [[ -x "$QEMU_USER" ]]; then
  smoke_out="$("$QEMU_USER" -L "$LFS" "$OUT/bin/gdbserver" --version 2>&1 | head -1 || true)"
fi
[[ -n "$smoke_out" ]] && printf '%s\n' "$smoke_out" >>"$LOG"

log "installed target gdbserver: $OUT/bin/gdbserver ($(stat -c '%s' "$OUT/bin/gdbserver") bytes)"
