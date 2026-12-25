#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 6.x: GMP for the target compiler (static, generic C).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter06-gmp.done"
[[ -f "$STAMP" ]] && { log "already done: $STAMP"; exit 0; }
require_file "$LFS_STAMPS/chapter06-binutils-pass2.done"
require_file "$LFS_STAMPS/chapter06-glibc-shared.done"

extract_tarball gmp-6.3.0.tar.xz
SRC="$LFS_SRC/gmp-6.3.0"
lfs_use_config_sub "$SRC"
BUILD="$LFS_BUILD/gmp-6.3.0"
rm -rf "$BUILD"; mkdir -p "$BUILD"; cd "$BUILD"
triplet="$TARGET_BUILD_TRIPLET"

log "configure gmp (host=$LFS_TGT)"
# GMP 6.3.0's ABI probe calls an unprototyped `void g(){}` with arguments;
# GCC 16 defaults to C23 where that is a hard error, so pin gnu17.
CC="$LFS_TGT-gcc" CXX="$LFS_TGT-g++" \
CFLAGS="-O2 -fPIE -std=gnu17" \
"$SRC/configure" \
  --prefix=/usr \
  --host="$LFS_TGT" \
  --build="$triplet" \
  --disable-shared --enable-static \
  --disable-assembly --disable-cxx

log "build gmp"
make -j"$JOBS"
log "install gmp into $LFS"
make DESTDIR="$LFS" install

require_file "$LFS/usr/lib/libgmp.a"
require_file "$LFS/usr/include/gmp.h"
touch "$STAMP"
