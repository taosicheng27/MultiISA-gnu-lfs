#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 6.x: MPC for the target compiler (static, uses target GMP/MPFR).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter06-mpc.done"
[[ -f "$STAMP" ]] && { log "already done: $STAMP"; exit 0; }
require_file "$LFS_STAMPS/chapter06-mpfr.done"

extract_tarball mpc-1.4.1.tar.xz
SRC="$LFS_SRC/mpc-1.4.1"
lfs_use_config_sub "$SRC"
BUILD="$LFS_BUILD/mpc-1.4.1"
rm -rf "$BUILD"; mkdir -p "$BUILD"; cd "$BUILD"
triplet="$TARGET_BUILD_TRIPLET"

log "configure mpc (host=$LFS_TGT)"
CC="$LFS_TGT-gcc" CXX="$LFS_TGT-g++" \
CFLAGS="-O2 -fPIE" \
"$SRC/configure" \
  --prefix=/usr \
  --host="$LFS_TGT" \
  --build="$triplet" \
  --disable-shared --enable-static \
  --with-gmp-include="$LFS/usr/include" \
  --with-gmp-lib="$LFS/usr/lib" \
  --with-mpfr-include="$LFS/usr/include" \
  --with-mpfr-lib="$LFS/usr/lib"

log "build mpc"
make -j"$JOBS"
log "install mpc into $LFS"
make DESTDIR="$LFS" install

require_file "$LFS/usr/lib/libmpc.a"
require_file "$LFS/usr/include/mpc.h"
touch "$STAMP"
