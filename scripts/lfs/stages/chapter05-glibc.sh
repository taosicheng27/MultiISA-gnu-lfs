#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 5.5: Glibc (Linx overlay on 13.1's glibc-2.44), static bring-up.
#
# The overlay comes from the reference fork (sysdeps/linx plus
# sysdeps/unix/sysv/linux/linx) with the PTO ISA note bumped to 0.58.6 and
# GCC-specific build flags.  This first closure builds a static libc
# (--disable-shared): the backend has no PIC/GOT lowering yet.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter05-glibc.done"
if [[ -f "$STAMP" ]]; then
  log "already done: $STAMP"
  exit 0
fi

extract_tarball glibc-2.44.tar.xz
SRC="$LFS_SRC/glibc-2.44"
require_dir "$SRC"

if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  overlay_patch="$TARGET_PATCH_DIR/glibc/0001-linx-overlay.patch"
  require_file "$overlay_patch"
  if [[ ! -d "$SRC/sysdeps/linx" ]]; then
    log "applying $(basename "$overlay_patch")"
    patch -p1 -d "$SRC" <"$overlay_patch"
  fi
fi

lfs_apply_patches glibc "$SRC" 0001-linx-overlay.patch

# The kernel UAPI headers were installed by chapter05-linux-headers.
require_file "$LFS/usr/include/asm/unistd.h"

BUILD="$LFS_BUILD/glibc"
rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$BUILD"

log "configure glibc (static, host $LFS_TGT)"
# The pass-1 compiler is built --disable-shared and has no static libgcc_s;
# later chapter-6 stages install libgcc_s.so into the same sysroot, which
# would otherwise make this probe succeed and break the static-only build.
glibc_extra=()
glibc_shared=()
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" != 1 ]]; then
  # Mainstream targets follow the LFS book: chapter05 builds the shared
  # libc directly (the pass-1 compiler has no PIC-less limitation).
  #  - --libdir=$TARGET_GLIBC_LIBDIR (default /usr/lib) keeps crt*.o/libc.a
  #    in the path GCC searches for startfiles: x86_64/aarch64/riscv64 glibc
  #    would otherwise rewrite libdir to /usr/lib64 (or /usr/lib64/lp64d),
  #    while GCC's startfile prefixes are /usr/lib; loongarch64 GCC's
  #    prefixes are /lib64 and /usr/lib64, so that target sets
  #    TARGET_GLIBC_LIBDIR=/usr/lib64.
  #  - A shared libc is required for the non-static link tests of
  #    libstdc++ (aarch64 libgcc's lse-init.o needs __getauxval from libc;
  #    with a static-only libc the -lgcc -lc -lgcc ordering leaves it
  #    unresolved).
  glibc_extra+=(--libdir="${TARGET_GLIBC_LIBDIR:-/usr/lib}")
  glibc_shared+=(--enable-shared)
  glibc_pie=()  # keep default PIE + static-pie support (rcrt1.o)
else
  glibc_shared+=(--disable-shared)
  glibc_pie+=(--disable-default-pie)
fi
CC="$LFS_TGT-gcc" libc_cv_have_libgcc_s=no \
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
  "${glibc_pie[@]}" \
  "${glibc_shared[@]}" \
  "${glibc_extra[@]}"

log "build glibc"
# glibc's generated headers (libc-modules.h & co.) have ordering races in
# parallel builds on new ports; the reference fork hit the same and retried
# serially.  Build glibc single-threaded.
# CXX= keeps support/Makefile on the C variant of links-dso-program: the
# pass-1 compiler is C-only, and configure would otherwise pick the host g++.
make -j1 CXX=

log "install glibc into $LFS"
make -j1 DESTDIR="$LFS" install CXX=

if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" != 1 ]]; then
  require_file "$LFS$TARGET_DYNAMIC_LOADER_PATH"
  require_file "$LFS$TARGET_LIBC_SO_PATH"
  require_file "$LFS$TARGET_LIBDIR/rcrt1.o"
  # riscv/loongarch GCC 的 STARTFILE_PREFIX_SPEC 在 guest 内（sysroot=/）解析
  # glibc startfile 时依赖 gcc_exec_prefix；在 GCC 内部库目录提供同一组 startfile。
  for gccdir in "$LFS"/usr/lib*/gcc/"$LFS_TGT"/*; do
    [[ -d "$gccdir" ]] || continue
    for startfile in crt1.o Scrt1.o rcrt1.o gcrt1.o crti.o crtn.o; do
      [[ -f "$LFS$TARGET_LIBDIR/$startfile" ]] || continue
      if [[ "$startfile" == crti.o || "$startfile" == crtn.o ]] &&
         [[ -f "$gccdir/$startfile" ]]; then
        continue
      fi
      cp -f "$LFS$TARGET_LIBDIR/$startfile" "$gccdir/$startfile"
    done
  done
fi

touch "$STAMP"
