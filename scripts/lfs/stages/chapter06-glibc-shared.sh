#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS Chapter 6: shared glibc + dynamic loader verification.
#
# Mainstream targets build the shared libc in chapter05 (verified here and
# skipped when already installed).  linx64's chapter05 is static-only, so it
# rebuilds the same 13.1 glibc-2.44 tree with --enable-shared and installs
# libc.so/ld.so and Scrt1.o into $LFS.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter06-glibc-shared.done"
if [[ -f "$STAMP" ]]; then
  log "already done: $STAMP"
  exit 0
fi

# Mainstream targets already build the shared glibc in chapter05 (LFS book
# flow); only linx64 rebuilds it here (its chapter05 is static-only).
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" != 1 ]] &&
   [[ -f "$LFS$TARGET_DYNAMIC_LOADER_PATH" && -f "$LFS$TARGET_LIBC_SO_PATH" ]]; then
  log "shared glibc already installed by chapter05 ($LFS_TARGET_NAME); skipping rebuild"
  touch "$STAMP"
  exit 0
fi

require_file "$LFS_STAMPS/chapter05-glibc.done"
require_file "$LFS_STAMPS/chapter05-gcc-pass1.done"
# Sources may have been pruned after chapter05; re-extract on demand.
extract_tarball glibc-2.44.tar.xz
SRC="$LFS_SRC/glibc-2.44"
require_dir "$SRC"
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  require_dir "$SRC/sysdeps/linx"
fi
require_file "$LFS/usr/include/asm/unistd.h"

lfs_apply_patches glibc "$SRC" 0001-linx-overlay.patch

BUILD="$LFS_BUILD/glibc-shared"
rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$BUILD"

log "configure glibc (shared, host $LFS_TGT)"
glibc_extra=()
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" != 1 ]]; then
  # Keep libc.a/crt*.o/linker scripts in /usr/lib so GCC's standard
  # startfile prefix finds them (x86_64 glibc otherwise picks /usr/lib64).
  glibc_extra+=(--libdir="${TARGET_GLIBC_LIBDIR:-/usr/lib}")
fi
CC="$LFS_TGT-gcc" \
"$SRC/configure" \
  --host="$LFS_TGT" \
  --build="$(cd "$SRC" && ./scripts/config.guess)" \
  --prefix=/usr \
  --enable-kernel="${TARGET_MIN_KERNEL:-5.4}" \
  --with-headers="$LFS/usr/include" \
  --disable-nls \
  --disable-werror \
  --disable-nscd \
  --disable-timezone-tools \
  --enable-shared \
  "${glibc_extra[@]}"

log "build shared glibc"
make -j1 CXX=

# glibc 2.44's manual/stamp-summary depends on pkgvers.texi; a fresh tree
# can reach install before the manual directory has generated it.
log "generate manual/pkgvers.texi"
make -j1 CXX= "$BUILD/manual/pkgvers.texi"

log "install shared glibc into $LFS"
make -j1 DESTDIR="$LFS" install CXX=

require_file "$LFS$TARGET_DYNAMIC_LOADER_PATH"
require_file "$LFS$TARGET_LIBDIR/Scrt1.o"
require_file "$LFS$TARGET_LIBC_SO_PATH"

touch "$STAMP"
