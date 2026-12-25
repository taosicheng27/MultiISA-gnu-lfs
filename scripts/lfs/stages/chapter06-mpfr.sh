#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 6.x: MPFR for the target compiler (static, uses target GMP).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter06-mpfr.done"
[[ -f "$STAMP" ]] && { log "already done: $STAMP"; exit 0; }
require_file "$LFS_STAMPS/chapter06-gmp.done"

extract_tarball mpfr-4.2.2.tar.xz
SRC="$LFS_SRC/mpfr-4.2.2"
lfs_use_config_sub "$SRC"
BUILD="$LFS_BUILD/mpfr-4.2.2"
rm -rf "$BUILD"; mkdir -p "$BUILD"; cd "$BUILD"
triplet="$TARGET_BUILD_TRIPLET"

log "configure mpfr (host=$LFS_TGT)"
CC="$LFS_TGT-gcc" CXX="$LFS_TGT-g++" \
CFLAGS="-O2 -fPIE" \
"$SRC/configure" \
  --prefix=/usr \
  --host="$LFS_TGT" \
  --build="$triplet" \
  --disable-shared --enable-static \
  --with-gmp-include="$LFS/usr/include" \
  --with-gmp-lib="$LFS/usr/lib"

log "build mpfr"
make -j"$JOBS"
log "install mpfr into $LFS"
make DESTDIR="$LFS" install

require_file "$LFS/usr/lib/libmpfr.a"
require_file "$LFS/usr/include/mpfr.h"
# DESTDIR install leaves the GMP archive dependency as /usr/lib; point
# libtool at the target sysroot copy so cross packages can link.
sed -i "s|/usr/lib/libgmp.la|$LFS/usr/lib/libgmp.la|g" \
  "$LFS/usr/lib/libmpfr.la"
touch "$STAMP"
