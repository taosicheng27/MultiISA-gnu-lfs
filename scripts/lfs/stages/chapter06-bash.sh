#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 6.x: bash (target).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter06-bash.done"
[[ -f "$STAMP" ]] && { log "already done: $STAMP"; exit 0; }
require_file "$LFS_STAMPS/chapter06-glibc-shared.done"
require_file "$LFS_STAMPS/chapter06-ncurses.done"

extract_tarball bash-5.3.tar.gz
SRC="$LFS_SRC/bash-5.3"
lfs_use_config_sub "$SRC"
BUILD="$LFS_BUILD/bash"
rm -rf "$BUILD"; mkdir -p "$BUILD"; cd "$BUILD"

log "configure bash (host=$LFS_TGT)"
CC="$LFS_TGT-gcc" CXX="$LFS_TGT-g++" \
CFLAGS="-O2 -fPIE" LDFLAGS="-pie" \
ac_cv_c_stack_direction=-1 \
sv_cv_stack_direction=-1 \
sv_cv_stack_direction_msg="grows down" \
bash_cv_job_control_missing=present \
"$SRC/configure" \
  --prefix=/usr \
  --host="$LFS_TGT" \
  --build="$TARGET_BUILD_TRIPLET" \
  --without-bash-malloc \
  --disable-nls

log "build bash"
make -j"$JOBS"
log "install bash into $LFS"
make DESTDIR="$LFS" install
ln -sf bash "$LFS/usr/bin/sh"

require_file "$LFS/usr/bin/bash"
touch "$STAMP"
