#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 构建目标端原生 GDB（在目标 guest 内直接运行）。
# linx64: gdb-18.1 + patches/targets/linx64/gdb/0001,0002,0004,0005
# 主流架构: gdb-18.1 原生支持（无 Linx 补丁）
# 输出：out/targets/<t>/gdb-target/bin/{gdb,<triplet>-gdb}（strip-debug，PIE）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

TARBALL="$LFS_PACKAGES/gdb-18.1.tar.xz"
SRC="$TARGET_SRC_ROOT/gdb-18.1"
BUILD="$TARGET_HOST_BUILD_ROOT/gdb-target-$TARGET_NAME"
OUT="$TARGET_OUT_ROOT/gdb-target"
LOG="$LFS_LOGS_DIR/gdb-target.log"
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
  require_file "$TARGET_PATCH_DIR/gdb/0004-linx-linux-native.patch"
  require_file "$TARGET_PATCH_DIR/gdb/0005-linx-software-single-step.patch"
  if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
    log "MANUAL_DEV=1: skip target GDB patch series, build hand-maintained $SRC"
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
    log "applying 0003-linx-gdbserver.patch (gdb/configure.host native mapping)"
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
else
  log "mainstream target $TARGET_NAME: no target GDB patches"
fi

if [[ ! -f "$BUILD/Makefile" ]]; then
  log "configuring target-native GDB for $LFS_TGT"
  mkdir -p "$BUILD"
  (
    cd "$BUILD"
    PATH="$LFS/tools/bin:$PATH" \
    "$SRC/configure" \
      --build="$TARGET_BUILD_TRIPLET" \
      --host="$LFS_TGT" --target="$LFS_TGT" \
      --prefix="$OUT" \
      --disable-nls --disable-werror --disable-sim --disable-gdbserver \
      --disable-binutils --disable-gas --disable-ld --disable-gprof \
      --disable-gprofng --disable-gold --with-python=no \
      CC="$CC" CXX="$CXX" AR="$AR" RANLIB="$RANLIB" STRIP="$STRIP" \
      CFLAGS="-O2 -fPIC" CXXFLAGS="-O2 -fPIC" \
      LDFLAGS="-Wl,-rpath,$TARGET_LIBDIR -pie"
  ) >>"$LOG" 2>&1 || die "configure failed; see $LOG"
fi

log "building target-native gdb (jobs=$JOBS)"
PATH="$LFS/tools/bin:$PATH" make -C "$BUILD" -j"$JOBS" all-gdb \
  >>"$LOG" 2>&1 || die "build failed; see $LOG"

log "installing target-native gdb into $OUT"
rm -rf "$OUT"
mkdir -p "$OUT"
make -C "$BUILD" install-gdb >>"$LOG" 2>&1 || die "install failed; see $LOG"

GDB="$OUT/bin/gdb"
if [[ ! -x "$GDB" ]]; then
  GDB="$OUT/bin/${LFS_TGT}-gdb"
fi
require_exec "$GDB"
"$STRIP" --strip-debug "$GDB"
# libtool may embed the workspace sysroot in DT_RUNPATH; trim it to the
# target libdir so the target binary contains no host-specific path.
python3 - "$GDB" "$TARGET_LIBDIR" <<'PY'
import sys
from pathlib import Path
path = Path(sys.argv[1])
libdir = sys.argv[2]
data = bytearray(path.read_bytes())
needle = (libdir + ":/").encode()
prefix = libdir.encode()
idx = data.find(needle)
if idx >= 0:
    end = data.find(b"\0", idx)
    if end > idx:
        for i in range(idx + len(prefix), end):
            data[i] = 0
        path.write_bytes(data)
PY
if [[ "$(basename "$GDB")" == "gdb" ]]; then
  ln -sfn gdb "$OUT/bin/${LFS_TGT}-gdb"
else
  ln -sfn "$(basename "$GDB")" "$OUT/bin/gdb"
fi

smoke_out=""
if [[ "$TARGET_ARCH_LABEL" == "$(uname -m)" ]]; then
  smoke_out="$("$LFS$TARGET_DYNAMIC_LOADER_PATH" \
    --library-path "$LFS$TARGET_LIBDIR:$LFS$TARGET_SLIBDIR:$LFS/usr/lib:$LFS/lib64:$LFS/usr/share/gdb" \
    "$OUT/bin/gdb" --version 2>&1 | head -1 || true)"
elif [[ -x "$QEMU_USER" ]]; then
  smoke_out="$("$QEMU_USER" -L "$LFS" "$OUT/bin/gdb" --version 2>&1 | head -1 || true)"
fi
[[ -n "$smoke_out" ]] && printf '%s\n' "$smoke_out" >>"$LOG"

log "installed target-native gdb: $GDB ($(stat -c '%s' "$GDB") bytes)"
