#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 6.x: coreutils (target).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter06-coreutils.done"
[[ -f "$STAMP" ]] && { log "already done: $STAMP"; exit 0; }
require_file "$LFS_STAMPS/chapter06-glibc-shared.done"

extract_tarball coreutils-9.11.tar.xz
SRC="$LFS_SRC/coreutils-9.11"
lfs_use_config_sub "$SRC"
BUILD="$LFS_BUILD/coreutils"
rm -rf "$BUILD"; mkdir -p "$BUILD"; cd "$BUILD"

log "configure coreutils (host=$LFS_TGT)"
# -fPIC (not just -fPIE): coreutils also builds the shared src/libstdbuf.so.
CC="$LFS_TGT-gcc" CXX="$LFS_TGT-g++" \
CFLAGS="-O2 -fPIC" LDFLAGS="" \
ac_cv_c_stack_direction=-1 \
sv_cv_stack_direction=-1 \
sv_cv_stack_direction_msg="grows down" \
"$SRC/configure" \
  --prefix=/usr \
  --host="$LFS_TGT" \
  --build="$TARGET_BUILD_TRIPLET" \
  --enable-install-program=hostname \
  --enable-no-install-program=kill,uptime \
  --disable-nls

log "build coreutils"
make -j"$JOBS"
log "install coreutils into $LFS"
make DESTDIR="$LFS" install

require_file "$LFS/usr/bin/ls"
touch "$STAMP"
