#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 5.4: Linux API headers (five-ISA unified Linux 7.1.8 baseline)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter05-linux-headers.done"
if [[ -f "$STAMP" ]]; then
  log "already done: $STAMP"
  exit 0
fi

KERNEL_ROOT="${KERNEL_ROOT:-$TARGET_KERNEL_ROOT}"
lfs_ensure_kernel_source "$KERNEL_ROOT"
require_dir "$KERNEL_ROOT"

BUILD="$LFS_BUILD/linux-headers"
rm -rf "$BUILD"
mkdir -p "$BUILD"

log "make headers: $KERNEL_ROOT (ARCH=$TARGET_KERNEL_ARCH)"
make -C "$KERNEL_ROOT" O="$BUILD" ARCH="$TARGET_KERNEL_ARCH" \
  HOSTCC=cc HOSTCXX=c++ -j"$JOBS" headers

find "$BUILD/usr/include" -type f ! -name '*.h' -delete
mkdir -p "$LFS/usr/include"
cp -a "$BUILD/usr/include/." "$LFS/usr/include/"

count=$(find "$LFS/usr/include" -type f -name '*.h' | wc -l)
log "installed $count headers into $LFS/usr/include"
touch "$STAMP"
