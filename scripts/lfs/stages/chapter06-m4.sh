#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 6.6: m4 (target).  First chapter 6 package; exercises the pass2-ready
# sysroot with the pass1 cross compiler.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter06-m4.done"
if [[ -f "$STAMP" ]]; then
  log "already done: $STAMP"
  exit 0
fi

require_file "$LFS_STAMPS/chapter05-gcc-pass1.done"
require_file "$LFS_STAMPS/chapter05-glibc.done"
require_file "$LFS_STAMPS/chapter06-glibc-shared.done"

extract_tarball m4-1.4.21.tar.xz
SRC="$LFS_SRC/m4-1.4.21"
lfs_use_config_sub "$SRC"
require_dir "$SRC"

BUILD="$LFS_BUILD/m4-1.4.21"
rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$BUILD"

triplet="$TARGET_BUILD_TRIPLET"
log "configure m4 (host=$LFS_TGT)"
CC="$LFS_TGT-gcc" CXX="$LFS_TGT-g++" \
CFLAGS="-O2 -fPIE" LDFLAGS="-pie" \
ac_cv_c_stack_direction=-1 \
sv_cv_stack_direction=-1 \
sv_cv_stack_direction_msg="grows down" \
"$SRC/configure" \
  --prefix=/usr \
  --host="$LFS_TGT" \
  --build="$triplet" \
  --disable-nls

log "build m4"
make -j"$JOBS"

log "install m4 into $LFS"
make DESTDIR="$LFS" install

require_file "$LFS/usr/bin/m4"
touch "$STAMP"
