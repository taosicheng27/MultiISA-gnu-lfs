#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 13.1-systemd extended ecosystem packages.
#
# Adds a portable, high-value subset of the official LFS 13.1-systemd package
# list that was previously missing from the linx64 rootfs:
#   bc, bison, bzip2, e2fsprogs, flex, gdbm, iana-etc, less, libffi,
#   lz4, mpdecimal, pkgconf, readline, sqlite, tzdata, zstd
#
# Every package is guarded by its own stamp under
#   $LFS_STAMPS/chapter08/<pkg>.done
# so this script is resumable and can be called from chapter08-system.sh or
# run standalone after the base system exists.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

require_file "$LFS_STAMPS/chapter07-chroot.done"
require_exec "$LFS_TOOLS/bin/$LFS_TGT-gcc"
require_exec "$LFS_TOOLS/bin/$LFS_TGT-g++"
require_file "$LFS/usr/bin/bash"

PKG_STAMPS="$LFS_STAMPS/chapter08"
mkdir -p "$PKG_STAMPS"
export PKG_CONFIG_LIBDIR="$LFS$TARGET_LIBDIR/pkgconfig:$LFS/usr/lib/pkgconfig:$LFS/usr/share/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$LFS"
export PATH="$LFS_TOOLS/bin:$TARGET_HOST_BUILD_ROOT/host-tools/bin:$PATH"
export CC="$LFS_TGT-gcc"
export CXX="$LFS_TGT-g++"
export AR="$LFS_TGT-ar"
export RANLIB="$LFS_TGT-ranlib"
export CFLAGS="${CROSS_CFLAGS:--O2 -fPIE}"
export CXXFLAGS="$CFLAGS"
export LDFLAGS="${EXTRA_LDFLAGS:--pie}"
CONFIGURE_ENV=(ac_cv_c_stack_direction=-1 sv_cv_stack_direction=-1
  sv_cv_stack_direction_msg="grows down")

pkg_done() { [[ -f "$PKG_STAMPS/$1.done" ]]; }
pkg_mark() { touch "$PKG_STAMPS/$1.done"; }
pkg_log()  { log "[ch8-extra:$1] $*"; }

configure_autotools() {
  local src="$1"; shift
  lfs_use_config_sub "$src"
  env "${CONFIGURE_ENV[@]}" \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" \
      --build="$TARGET_BUILD_TRIPLET" "$@"
}

# --- bc -------------------------------------------------------------------
if ! pkg_done bc; then
  pkg_log bc "building"
  extract_tarball bc-7.0.3.tar.xz
  src="$LFS_SRC/bc-7.0.3"
  build="$LFS_BUILD/extra-bc"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$CC" CFLAGS="$CFLAGS -std=gnu11" \
    LDFLAGS="$LDFLAGS" HOSTCC=cc HOSTCFLAGS="-O2" \
    "$src/configure" --prefix=/usr --disable-nls --disable-man-pages
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/bc"
  pkg_mark bc
fi

# --- bison ----------------------------------------------------------------
if ! pkg_done bison; then
  pkg_log bison "building"
  extract_tarball bison-3.8.2.tar.xz
  src="$LFS_SRC/bison-3.8.2"
  build="$LFS_BUILD/extra-bison"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  configure_autotools "$src" --disable-nls
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/bison"
  pkg_mark bison
fi

# --- bzip2 ----------------------------------------------------------------
if ! pkg_done bzip2; then
  pkg_log bzip2 "building"
  extract_tarball bzip2-1.0.8.tar.gz
  src="$LFS_SRC/bzip2-1.0.8"
  build="$LFS_BUILD/extra-bzip2"; rm -rf "$build"; mkdir -p "$build"
  cp -a "$src"/. "$build"/
  (
    cd "$build"
    make -j"$JOBS" CC="$CC" AR="$AR" RANLIB="$RANLIB" \
      CFLAGS="$CFLAGS -fPIC -D_FILE_OFFSET_BITS=64" LDFLAGS="$LDFLAGS" \
      bzip2 bzip2recover libbz2.a
    make -f Makefile-libbz2_so CC="$CC" AR="$AR" RANLIB="$RANLIB" \
      CFLAGS="$CFLAGS -fPIC -D_FILE_OFFSET_BITS=64" LDFLAGS="$LDFLAGS"
    make PREFIX="$LFS/usr" install
    install -m 0755 libbz2.so.1.0.8 "$LFS/usr/lib/libbz2.so.1.0.8"
    ln -sfn libbz2.so.1.0.8 "$LFS/usr/lib/libbz2.so.1.0"
    ln -sfn libbz2.so.1.0.8 "$LFS/usr/lib/libbz2.so.1"
    ln -sfn libbz2.so.1.0.8 "$LFS/usr/lib/libbz2.so"
  )
  require_file "$LFS/usr/bin/bzip2"
  require_file "$LFS/usr/lib/libbz2.so"
  pkg_mark bzip2
fi
# elfutils/libelf link against the standard SONAME libbz2.so.1.0.
[[ -e "$LFS/usr/lib/libbz2.so.1.0" ]] || \
  ln -sfn libbz2.so.1.0.8 "$LFS/usr/lib/libbz2.so.1.0"

# --- e2fsprogs ------------------------------------------------------------
if ! pkg_done e2fsprogs; then
  pkg_log e2fsprogs "building"
  extract_tarball e2fsprogs-1.47.4.tar.gz
  src="$LFS_SRC/e2fsprogs-1.47.4"
  build="$LFS_BUILD/extra-e2fsprogs"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  configure_autotools "$src" --sysconfdir=/etc --enable-elf-shlibs \
    --disable-libblkid --disable-libuuid --disable-uuidd --disable-fsck
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  # Install the shared libraries and tools; avoid replacing util-linux
  # libblkid/libuuid (disabled above).
  require_file "$LFS/usr/sbin/e2fsck"
  require_file "$LFS/usr/sbin/mke2fs"
  pkg_mark e2fsprogs
fi

# --- flex -----------------------------------------------------------------
if ! pkg_done flex; then
  pkg_log flex "building"
  extract_tarball flex-2.6.4.tar.gz
  src="$LFS_SRC/flex-2.6.4"
  build="$LFS_BUILD/extra-flex"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  configure_autotools "$src" --disable-nls \
    YACC=/usr/bin/bison LEX=/usr/bin/flex \
    ac_cv_func_malloc_0_nonnull=yes ac_cv_func_realloc_0_nonnull=yes \
    gl_cv_func_malloc_0_nonnull=yes gl_cv_func_realloc_0_nonnull=yes
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/flex"
  pkg_mark flex
fi

# --- gdbm -----------------------------------------------------------------
if ! pkg_done gdbm; then
  pkg_log gdbm "building"
  extract_tarball gdbm-1.26.tar.gz
  src="$LFS_SRC/gdbm-1.26"
  build="$LFS_BUILD/extra-gdbm"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  configure_autotools "$src" --disable-static --enable-libgdbm-compat
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/gdbmtool"
  pkg_mark gdbm
fi

# --- iana-etc -------------------------------------------------------------
if ! pkg_done iana-etc; then
  pkg_log iana-etc "installing"
  extract_tarball iana-etc-20260805.tar.gz
  src="$LFS_SRC/iana-etc-20260805"
  install -d -m 0755 "$LFS/etc"
  install -m 0644 "$src/protocols" "$LFS/etc/protocols"
  install -m 0644 "$src/services" "$LFS/etc/services"
  require_file "$LFS/etc/protocols"
  require_file "$LFS/etc/services"
  pkg_mark iana-etc
fi

# --- less -----------------------------------------------------------------
if ! pkg_done less; then
  pkg_log less "building"
  extract_tarball less-704.tar.gz
  src="$LFS_SRC/less-704"
  build="$LFS_BUILD/extra-less"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  configure_autotools "$src" --sysconfdir=/etc --disable-nls
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/less"
  pkg_mark less
fi

# --- libffi ---------------------------------------------------------------
if ! pkg_done libffi; then
  pkg_log libffi "building"
  extract_tarball libffi-3.8.0.tar.gz
  src="$LFS_SRC/libffi-3.8.0"
  lfs_apply_patches libffi "$src"
  build="$LFS_BUILD/extra-libffi"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  # libffi builds shared+static libraries; the global -pie LDFLAGS conflicts
  # with the shared-library link (same as mpdecimal).  Install into /usr/lib
  # on every target (matching the rest of the rootfs) instead of libtool's
  # GCC multi-os subdir (lib64 on x86_64/aarch64/riscv64/loongarch64).
  LDFLAGS="" configure_autotools "$src" --disable-multi-os-directory
  # Out-of-tree automake depfiles need the per-target .deps directory; the
  # Linx backend adds a new src/linx target directory.
  find "$build/src" -mindepth 1 -maxdepth 1 -type d \
    -exec mkdir -p {}/.deps \; 2>/dev/null || true
  make -j"$JOBS" LDFLAGS=""
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/include/ffi.h"
  require_file "$LFS/usr/include/ffitarget.h"
  require_file "$LFS/usr/lib/libffi.so"
  require_file "$LFS/usr/lib/libffi.a"
  pkg_mark libffi
fi

# --- lz4 ------------------------------------------------------------------
if ! pkg_done lz4; then
  pkg_log lz4 "building"
  extract_tarball lz4-1.10.0.tar.gz
  src="$LFS_SRC/lz4-1.10.0"
  build="$LFS_BUILD/extra-lz4"; rm -rf "$build"; mkdir -p "$build"
  cp -a "$src"/. "$build"/
  (
    cd "$build"
    make -j"$JOBS" CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS" allmost
    make DESTDIR="$LFS" PREFIX=/usr install
  )
  require_file "$LFS/usr/bin/lz4"
  require_file "$LFS/usr/lib/liblz4.so"
  pkg_mark lz4
fi

# --- mpdecimal ------------------------------------------------------------
if ! pkg_done mpdecimal; then
  pkg_log mpdecimal "building"
  extract_tarball mpdecimal-4.0.1.tar.gz
  src="$LFS_SRC/mpdecimal-4.0.1"
  build="$LFS_BUILD/extra-mpdecimal"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  # libmpdec builds a shared library; a global -pie LDFLAGS makes the link
  # look for a main symbol and fail, so build this library with empty LDFLAGS.
  LDFLAGS="" configure_autotools "$src" --disable-static
  make -j"$JOBS" LDFLAGS=""
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/lib/libmpdec.so"
  pkg_mark mpdecimal
fi

# --- pkgconf --------------------------------------------------------------
if ! pkg_done pkgconf; then
  pkg_log pkgconf "building"
  extract_tarball pkgconf-3.0.5.tar.xz
  src="$LFS_SRC/pkgconf-3.0.5"
  build="$LFS_BUILD/extra-pkgconf"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  configure_autotools "$src" --disable-static \
    --with-pkg-config-dir="$LFS/usr/lib/pkgconfig:$LFS/usr/share/pkgconfig"
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  ln -sfn pkgconf "$LFS/usr/bin/pkg-config"
  require_file "$LFS/usr/bin/pkgconf"
  [[ -L "$LFS/usr/bin/pkg-config" ]] || die "pkgconf: pkg-config symlink missing"
  pkg_mark pkgconf
fi

# --- readline -------------------------------------------------------------
if ! pkg_done readline; then
  pkg_log readline "building"
  extract_tarball readline-8.3.tar.gz
  src="$LFS_SRC/readline-8.3"
  build="$LFS_BUILD/extra-readline"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  LDFLAGS="" configure_autotools "$src" --disable-static --with-curses
  make -j"$JOBS" LDFLAGS="" SHLIB_LIBS="-lncursesw -ltinfo"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/lib/libreadline.so"
  pkg_mark readline
fi

# --- sqlite ---------------------------------------------------------------
if ! pkg_done sqlite; then
  pkg_log sqlite "building"
  extract_tarball sqlite-autoconf-3530400.tar.gz
  src="$LFS_SRC/sqlite-autoconf-3530400"
  # sqlite 3.53 uses autosetup with its own autosetup-config.sub; replace it
  # with the resolved config.sub/config.guess (supports both linx64 and
  # mainstream targets even after clean-target clears $LFS_SRC).
  cfgsub="$(lfs_resolve_config_sub)"
  cfgguess="$(lfs_resolve_config_guess)"
  cp "$cfgsub" "$src/autosetup/autosetup-config.sub"
  cp "$cfgguess" "$src/autosetup/autosetup-config.guess"
  build="$LFS_BUILD/extra-sqlite"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  LDFLAGS="" configure_autotools "$src" --disable-static --enable-fts5 --enable-rtree
  make -j"$JOBS" LDFLAGS=""
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/sqlite3"
  require_file "$LFS/usr/lib/libsqlite3.so"
  pkg_mark sqlite
fi

# --- tzdata ---------------------------------------------------------------
if ! pkg_done tzdata; then
  pkg_log tzdata "installing"
  # tzdata2026c.tar.gz is the data-only IANA tarball (no zic/zdump sources);
  # compile the zone files with the host zic (a build-time tool only).
  build="$LFS_BUILD/extra-tzdata"; rm -rf "$build"; mkdir -p "$build"
  tar -xf "$LFS_SOURCES/tzdata2026c.tar.gz" -C "$build"
  src="$build"
  ZONEINFO="$LFS/usr/share/zoneinfo"
  command -v zic >/dev/null || die "host zic is required to install tzdata"
  mkdir -p "$ZONEINFO" "$LFS/etc"
  zic -d "$ZONEINFO" -L "$src/leapseconds" \
    "$src/africa" "$src/antarctica" "$src/asia" "$src/australasia" \
    "$src/europe" "$src/northamerica" "$src/southamerica" \
    "$src/etcetera" "$src/factory" "$src/backward"
  install -m 0644 "$src/iso3166.tab" "$src/zone.tab" "$src/zone1970.tab" \
    "$src/leap-seconds.list" "$ZONEINFO/"
  ln -sfn /usr/share/zoneinfo/UTC "$LFS/etc/localtime"
  printf 'UTC\n' >"$LFS/etc/timezone"
  require_file "$ZONEINFO/UTC"
  pkg_mark tzdata
fi

# --- zstd -----------------------------------------------------------------
if ! pkg_done zstd; then
  pkg_log zstd "building"
  extract_tarball zstd-1.5.7.tar.gz
  src="$LFS_SRC/zstd-1.5.7"
  build="$LFS_BUILD/extra-zstd"; rm -rf "$build"; mkdir -p "$build"
  cp -a "$src"/. "$build"/
  (
    cd "$build"
    make -j"$JOBS" CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS" zstd-release
    make DESTDIR="$LFS" PREFIX=/usr install
  )
  require_file "$LFS/usr/bin/zstd"
  require_file "$LFS/usr/lib/libzstd.so"
  pkg_mark zstd
fi

# --- elfutils -------------------------------------------------------------
if ! pkg_done elfutils; then
  pkg_log elfutils "building"
  extract_tarball elfutils-0.195.tar.bz2
  src="$LFS_SRC/elfutils-0.195"
  build="$LFS_BUILD/extra-elfutils"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  configure_autotools "$src" --disable-debuginfod --disable-libdebuginfod \
    --disable-nls --disable-werror
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/eu-readelf"
  require_file "$LFS/usr/lib/libelf.so"
  require_file "$LFS/usr/lib/libdw.so"
  pkg_mark elfutils
fi

# --- gettext --------------------------------------------------------------
if ! pkg_done gettext; then
  pkg_log gettext "building"
  extract_tarball gettext-1.0.tar.xz
  src="$LFS_SRC/gettext-1.0"
  build="$LFS_BUILD/extra-gettext"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  configure_autotools "$src" --disable-shared --disable-nls --disable-cache \
    --disable-acl --disable-openmp
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/gettext"
  require_file "$LFS/usr/bin/msgfmt"
  pkg_mark gettext
fi

# --- libpipeline ----------------------------------------------------------
if ! pkg_done libpipeline; then
  pkg_log libpipeline "building"
  extract_tarball libpipeline-1.5.8.tar.gz
  src="$LFS_SRC/libpipeline-1.5.8"
  build="$LFS_BUILD/extra-libpipeline"; rm -rf "$build"; mkdir -p "$build"; cd "$build"
  configure_autotools "$src" --disable-static
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/lib/libpipeline.so"
  pkg_mark libpipeline
fi

# --- ninja ----------------------------------------------------------------
if ! pkg_done ninja; then
  pkg_log ninja "building"
  extract_tarball ninja-1.13.2.tar.gz
  src="$LFS_SRC/ninja-1.13.2"
  build="$LFS_BUILD/extra-ninja"; rm -rf "$build"; mkdir -p "$build"
  cp -a "$src"/. "$build"/
  (
    cd "$build"
    # Do not use configure.py --bootstrap: it tries to execute the freshly
    # cross-built ./ninja on the build host (Exec format error).  Generate
    # build.ninja with the cross toolchain and let the host ninja link it.
    host_ninja="${NINJA_HOST:-$(command -v ninja || true)}"
    [[ -n "$host_ninja" ]] || { echo "ERROR: host ninja not found" >&2; exit 1; }
    CXX="$CXX" AR="$AR" CXXFLAGS="$CXXFLAGS" LDFLAGS="$LDFLAGS" \
      python3 configure.py
    CXX="$CXX" AR="$AR" CXXFLAGS="$CXXFLAGS" LDFLAGS="$LDFLAGS" \
      "$host_ninja" -j "$JOBS" ninja
    install -Dm755 ninja "$LFS/usr/bin/ninja"
  )
  require_file "$LFS/usr/bin/ninja"
  pkg_mark ninja
fi

# --- Cross Perl/Python toolchain + packaging stack ------------------------
bash "$ROOT/scripts/lfs/chapter08-perl-python.sh"

log "chapter08 extra ecosystem packages installed"
