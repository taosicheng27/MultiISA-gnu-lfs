#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 6.2: binutils pass 2 (target binaries, built with the pass1 cross
# toolchain).  Installs into $LFS/usr and is the assembler/linker used by
# the native gcc-pass2 and the chapter 6 userland.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter06-binutils-pass2.done"
if [[ -f "$STAMP" ]]; then
  log "already done: $STAMP"
  exit 0
fi

require_file "$LFS_STAMPS/chapter05-binutils-pass1.done"
require_file "$LFS_STAMPS/chapter05-gcc-pass1.done"
require_file "$LFS_STAMPS/chapter05-glibc.done"

extract_tarball binutils-2.47.tar.xz
SRC="$LFS_SRC/binutils-2.47"
require_dir "$SRC"

lfs_apply_patches binutils "$SRC"

BUILD="$LFS_BUILD/binutils-pass2"
rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$BUILD"

build_triplet="$(cd "$SRC" && ./config.guess)"
log "configure binutils pass2 (build=$build_triplet host=$LFS_TGT)"
CC="$LFS_TGT-gcc" \
CXX="$LFS_TGT-g++" \
AR="$LFS_TGT-ar" \
RANLIB="$LFS_TGT-ranlib" \
CFLAGS="-O2 -fPIE" \
LDFLAGS="-pie" \
"$SRC/configure" \
  --prefix=/usr \
  --build="$build_triplet" \
  --host="$LFS_TGT" \
  --target="$LFS_TGT" \
  --disable-nls \
  --disable-werror \
  --disable-gold \
  --disable-shared \
  --enable-gprofng=no \
  --enable-new-dtags \
  --enable-default-hash-style=gnu

log "build binutils pass2"
make -j"$JOBS"

log "install binutils pass2 into $LFS"
make DESTDIR="$LFS" install

require_file "$LFS/usr/bin/as"
require_file "$LFS/usr/bin/ld"
touch "$STAMP"
