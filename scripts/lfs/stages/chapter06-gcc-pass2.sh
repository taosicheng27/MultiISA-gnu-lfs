#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 6.3: gcc pass 2 (native linx compiler, built with the pass1 cross
# compiler).  This is the first compiler that runs on linx itself; the
# build is a Canadian cross, so CC_FOR_BUILD stays the host compiler.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter06-gcc-pass2.done"
if [[ -f "$STAMP" ]]; then
  log "already done: $STAMP"
  exit 0
fi

for s in chapter05-gcc-pass1 chapter05-glibc chapter05-libstdcxx \
	 chapter06-binutils-pass2 chapter06-glibc-shared \
	 chapter06-gmp chapter06-mpfr chapter06-mpc; do
  require_file "$LFS_STAMPS/$s.done"
done

extract_tarball gcc-16.2.0.tar.xz
SRC="$LFS_SRC/gcc-16.2.0"
require_dir "$SRC"
require_dir "$LFS/usr/include"
require_file "$LFS/usr/bin/as"
require_file "$LFS/usr/bin/ld"

# gcc-pass2 shares the patched source tree with gcc-pass1.  Patch 0001 and
# 0002 overlap in gcc/config/linx/linx.h, so individual reverse checks are
# ambiguous; the series marker written by gcc-pass1 records that the whole
# series is already in place.
PATCH_MARKER="$SRC/$TARGET_GCC_PATCH_MARKER"
lfs_apply_patches_marked gcc "$SRC" "$PATCH_MARKER"

BUILD="$LFS_BUILD/gcc-pass2"
rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$BUILD"

build_triplet="$(cd "$SRC" && ./config.guess)"
log "configure gcc pass2 (build=$build_triplet host=$LFS_TGT)"
CC_FOR_BUILD=/usr/bin/gcc \
CXX_FOR_BUILD=/usr/bin/g++ \
CC="$LFS_TGT-gcc" \
CXX="$LFS_TGT-g++" \
AR="$LFS_TGT-ar" \
AR_FOR_TARGET="$LFS_TGT-ar" \
RANLIB="$LFS_TGT-ranlib" \
RANLIB_FOR_TARGET="$LFS_TGT-ranlib" \
CFLAGS="${GCC_PASS2_CFLAGS:--O2 -fPIE}" \
CXXFLAGS="${GCC_PASS2_CXXFLAGS:--O2 -fPIE}" \
LDFLAGS="-pie" \
"$SRC/configure" \
  --prefix=/usr \
  --build="$build_triplet" \
  --host="$LFS_TGT" \
  --target="$LFS_TGT" \
  --with-glibc-version=2.44 \
  --with-sysroot=/ \
  --with-build-sysroot="$LFS" \
  --with-native-system-header-dir=/usr/include \
  --with-gmp="$LFS/usr" \
  --with-mpfr="$LFS/usr" \
  --with-mpc="$LFS/usr" \
  --enable-languages=c,c++ \
  --enable-shared \
  --enable-host-pie \
  --enable-threads=posix \
  --disable-multilib \
  --disable-bootstrap \
  --disable-nls \
  --disable-werror \
  --disable-fixincludes \
  --disable-libatomic \
  --disable-libgomp \
  --disable-libquadmath \
  --disable-libsanitizer \
  --disable-libssp \
  --disable-libvtv \
  --disable-libstdcxx-pch

log "build gcc pass2"
make -j"$JOBS"

log "install gcc pass2 into $LFS"
make DESTDIR="$LFS" install

require_file "$LFS/usr/bin/gcc"
require_file "$LFS/usr/bin/g++"
# riscv/loongarch GCC 的 STARTFILE_PREFIX_SPEC 在 guest 内（sysroot=/）解析
# glibc startfile 时依赖 gcc_exec_prefix；gcc-pass2 install 会覆盖 GCC 内部
# 库目录，因此在安装后重新提供同一组 startfile（与 chapter05-glibc 一致）。
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" != 1 ]]; then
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
