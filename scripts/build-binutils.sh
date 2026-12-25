#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 构建 LinxISA GNU binutils（as/ld/binutils/opcodes/bfd）。
# 输入：vendor/lfs13.1sd/binutils-2.47.tar.xz + patches/targets/linx64/binutils/0001-linx-port.patch
# 输出：out/targets/linx64/binutils/bin/{linx64-unknown-linux-gnu-as,ld,readelf,objdump,nm,ar,strip,...}
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

SRC="$TARGET_SRC_ROOT/binutils-2.47"
BUILD="$TARGET_HOST_BUILD_ROOT/binutils-linx"
OUT="$TARGET_OUT_ROOT/binutils"
LOG="$LOGS_ROOT/binutils-linx.log"
PATCH="$TARGET_PATCH_DIR/binutils/0001-linx-port.patch"
JOBS="${JOBS:-4}"

require_file "$LFS_PACKAGES/binutils-2.47.tar.xz"
require_file "$PATCH"
mkdir -p "$TARGET_SRC_ROOT" "$LOGS_ROOT"

if [[ ! -d "$SRC" ]]; then
  log "extracting binutils-2.47"
  tar -xf "$LFS_PACKAGES/binutils-2.47.tar.xz" -C "$TARGET_SRC_ROOT"
fi

# Apply the Linx port patch once.
if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
  log "MANUAL_DEV=1: skip binutils patch/generator, build hand-maintained $SRC"
else
  if ! grep -q 'linx64\*)' "$SRC/bfd/config.bfd"; then
    log "applying 0001-linx-port.patch"
    patch -p1 -d "$SRC" <"$PATCH" >>"$LOG" 2>&1 || die "patch failed; see $LOG"
  fi

  # Regenerate the opcode/asm tables from the ISA catalog.
  log "regenerating opcode tables"
  python3 "$GNU_LFS/tools/gen_linx_binutils.py" --binutils "$SRC" >>"$LOG" 2>&1
fi

if [[ ! -f "$BUILD/Makefile" ]]; then
  log "configuring"
  mkdir -p "$BUILD"
  (
    cd "$BUILD"
    "$SRC/configure" \
      --target=linx64-unknown-linux-gnu \
      --disable-nls --disable-werror --disable-gprofng \
      --disable-gold --disable-gdb --disable-sim \
      --disable-gdbserver --disable-gprof
  ) >>"$LOG" 2>&1 || die "configure failed; see $LOG"
fi

log "building"
make -C "$BUILD" -j"$JOBS" all-gas all-ld all-binutils all-opcodes all-bfd \
  >>"$LOG" 2>&1 || die "build failed; see $LOG"

mkdir -p "$OUT/bin"
for tool in gas/as-new ld/ld-new binutils/readelf binutils/objdump \
  binutils/nm-new binutils/ar binutils/strip-new binutils/objcopy \
  binutils/ranlib binutils/size binutils/strings; do
  [[ -x "$BUILD/$tool" ]] || { warn "missing $tool"; continue; }
  name="$(basename "$tool")"
  name="${name%-new}"
  cp "$BUILD/$tool" "$OUT/bin/linx64-unknown-linux-gnu-$name"
done

log "installed into $OUT/bin:"
ls -1 "$OUT/bin"
