#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 8.x: systemd base system packages for Linx.
#
# Builds the systemd dependency chain (zlib, libcap, expat, pcre2, libxcrypt,
# util-linux, kmod, dbus, openssl, systemd) plus core system utilities
# (attr, acl, procps-ng, psmisc, vim) with the target compiler, installing into
# $LFS.  Each package is guarded by its own stamp under build/targets/<target>/lfs-stamps/
# so partial progress is resumable.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter08-system.done"
if [[ -f "$STAMP" && "${CI_FORCE_STAGE:-0}" != "1" ]]; then
  log "already done: $STAMP"
  exit 0
fi
if [[ "${CI_FORCE_STAGE:-0}" == "1" ]]; then
  log "CI_FORCE_STAGE=1: re-running chapter08-system (existing package stamps are reused)"
fi

require_file "$LFS_STAMPS/chapter07-chroot.done"
require_exec "$LFS_TOOLS/bin/$LFS_TGT-gcc"
require_file "$LFS/usr/bin/bash"

PKG_STAMPS="$LFS_STAMPS/chapter08"
mkdir -p "$PKG_STAMPS"

# Packages are built as part of the system stage; they share the target
# sysroot and pkg-config search path.
export PKG_CONFIG_LIBDIR="$LFS$TARGET_LIBDIR/pkgconfig:$LFS/usr/lib/pkgconfig:$LFS/usr/share/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$LFS"
export PATH="$TARGET_HOST_BUILD_ROOT/host-tools/bin:$PATH"
CROSS_CFLAGS="${CROSS_CFLAGS:--O2 -fPIE}"

# The installed target gcc was built before the LIB_SPEC fix that adds -lc to
# -shared links; install the matching specs override for the current toolchain
# so shared libraries get DT_NEEDED on libc.so.6 (patches/targets/linx64/gcc/0002 keeps this
# in sync for future rebuilds).
#
# Reading a specs file also bypasses gcc's built-in shared-libgcc rewrite
# (init_spec() returns early once specs are loaded), so *libgcc must be spelled
# out explicitly or -static links silently lose -lgcc_eh (undefined
# _Unwind_Resume / __gcc_personality_v0 when linking libc.a).
#
# The native compiler was configured --with-sysroot=$LFS; that build path does
# not exist inside the target root, so default the sysroot to / unless the user
# passes --sysroot= explicitly (chroot/host validation can still override it).
#
# *link repeats the built-in LINK_SPEC (LINK_EH_SPEC is only prepended in
# init_spec(), which is skipped when a specs file is loaded).  Without the
# --eh-frame-hdr term, dynamic binaries lack PT_GNU_EH_FRAME and libgcc's
# _Unwind_Find_FDE falls back to the slow dl_iterate_phdr path, which aborts
# on Linx; dynamic C++ exceptions then die with SIGABRT.
# static-pie requires rcrt1.o + crtbeginS.o/crtendS.o instead of crt1.o +
# crtbegin.o/crtend.o; override *startfile/*endfile for both toolchain copies
# (so existing gcc binaries pick up the fix without a full GCC rebuild).
STARTFILE_SPEC_TEXT='%{!shared: %{pg|p|profile:%{static-pie:grcrt1.o%s;:gcrt1.o%s}; static-pie:rcrt1.o%s; pie:Scrt1.o%s; :crt1.o%s}} crti.o%s %{static:crtbeginT.o%s;shared|static-pie|pie:crtbeginS.o%s;:crtbegin.o%s}'
ENDFILE_SPEC_TEXT='%{static:crtend.o%s;shared|static-pie|pie:crtendS.o%s;:crtend.o%s} crtn.o%s'
for gccdir in "$LFS_TOOLS/lib/gcc/$LFS_TGT"/* "$LFS_TOOLS/lib64/gcc/$LFS_TGT"/*; do
  [[ -d "$gccdir" ]] || continue
  cat > "$gccdir/specs" <<SPECS
*lib:
%{pthread:-lpthread} %{shared:-lc} %{!shared:%{profile:-lc_p}%{!profile:-lc}}

*link:
%{!static|static-pie:--eh-frame-hdr} %{shared} %{!shared: %{!static: %{!static-pie: %{rdynamic:-export-dynamic} -dynamic-linker $TARGET_DYNAMIC_LOADER_PATH}}} %{static:-static} %{static-pie:-static -pie --no-dynamic-linker}

*startfile:
${STARTFILE_SPEC_TEXT}

*endfile:
${ENDFILE_SPEC_TEXT}
SPECS
done
for gccdir in "$LFS/usr/lib/gcc/$LFS_TGT"/* "$LFS/usr/lib64/gcc/$LFS_TGT"/*; do
  [[ -d "$gccdir" ]] || continue
  cat > "$gccdir/specs" <<SPECS
*lib:
%{pthread:-lpthread} %{shared:-lc} %{!shared:%{profile:-lc_p}%{!profile:-lc}}

*libgcc:
%{static|static-libgcc|static-pie:-lgcc -lgcc_eh}%{!static:%{!static-libgcc:%{!static-pie:%{!shared-libgcc:-lgcc -lgcc_s_asneeded}%{shared-libgcc:-lgcc_s%{!shared: -lgcc}}}}}

*link:
%{!static|static-pie:--eh-frame-hdr} %{shared} %{!shared: %{!static: %{!static-pie: %{rdynamic:-export-dynamic} -dynamic-linker $TARGET_DYNAMIC_LOADER_PATH}}} %{static:-static} %{static-pie:-static -pie --no-dynamic-linker}

*startfile:
${STARTFILE_SPEC_TEXT}

*endfile:
${ENDFILE_SPEC_TEXT}

*self_spec:
%{!-sysroot=*:--sysroot=/ -B$TARGET_LIBDIR/ -B$TARGET_SLIBDIR/} %{static-pie:%{!-fPIC:%{!-fpic:%{!-fPIE:%{!-fpie:%{!-fno-pie:-fPIE}}}}}}
SPECS
done
CONFIGURE_ENV=(ac_cv_c_stack_direction=-1 sv_cv_stack_direction=-1
  sv_cv_stack_direction_msg="grows down")

pkg_done() { [[ -f "$PKG_STAMPS/$1.done" ]]; }
pkg_mark() { touch "$PKG_STAMPS/$1.done"; }
pkg_log()  { log "[ch8:$1] $*"; }

# --- zlib -----------------------------------------------------------------
if ! pkg_done zlib; then
  pkg_log zlib "building"
  extract_tarball zlib-1.3.2.tar.gz
  src="$LFS_SRC/zlib-1.3.2"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/zlib"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  CHOST="$LFS_TGT" CC="$LFS_TGT-gcc" AR="$LFS_TGT-ar" \
    RANLIB="$LFS_TGT-ranlib" CFLAGS="$CROSS_CFLAGS" \
    "$src/configure" --prefix=/usr
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/lib/libz.so"
  pkg_mark zlib
fi

# --- libcap ---------------------------------------------------------------
if ! pkg_done libcap; then
  pkg_log libcap "building"
  extract_tarball libcap-2.78.tar.xz
  src="$LFS_SRC/libcap-2.78"
  for patch_file in "$TARGET_PATCH_DIR"/libcap/*.patch; do
    [[ -e "$patch_file" ]] || continue
    if patch -Np1 --dry-run -d "$src" <"$patch_file" >/dev/null 2>&1; then
      patch -Np1 -d "$src" <"$patch_file"
    elif ! patch -R -Np1 --dry-run -d "$src" <"$patch_file" >/dev/null 2>&1; then
      die "libcap patch does not apply: $patch_file"
    fi
  done
  make -C "$src" -j"$JOBS" \
    BUILD_CC=/usr/bin/gcc \
    CC="$LFS_TGT-gcc" AR="$LFS_TGT-ar" RANLIB="$LFS_TGT-ranlib" \
    OBJCOPY="$LFS_TGT-objcopy" CFLAGS="-O2 -fPIC" \
    BUILD_LD="/usr/bin/gcc -Wl,-x -shared" \
    USE_GPERF=no PAM_CAP=no GOLANG=no SHARED=yes
  make -C "$src" \
    BUILD_CC=/usr/bin/gcc \
    CC="$LFS_TGT-gcc" AR="$LFS_TGT-ar" RANLIB="$LFS_TGT-ranlib" \
    OBJCOPY="$LFS_TGT-objcopy" CFLAGS="-O2 -fPIC" \
    BUILD_LD="/usr/bin/gcc -Wl,-x -shared" \
    USE_GPERF=no PAM_CAP=no GOLANG=no SHARED=yes \
    DESTDIR="$LFS" prefix=/usr lib=lib install
  require_file "$LFS/usr/lib/libcap.so"
  pkg_mark libcap
fi

# --- expat ----------------------------------------------------------------
if ! pkg_done expat; then
  pkg_log expat "building"
  extract_tarball expat-2.8.3.tar.xz
  src="$LFS_SRC/expat-2.8.3"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/expat"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" \
      --build=x86_64-pc-linux-gnu --disable-static
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/lib/libexpat.so"
  pkg_mark expat
fi

# --- pcre2 ----------------------------------------------------------------
if ! pkg_done pcre2; then
  pkg_log pcre2 "building"
  extract_tarball pcre2-10.47.tar.bz2
  src="$LFS_SRC/pcre2-10.39"
  [[ -d "$src" ]] || src="$LFS_SRC/pcre2-10.47"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/pcre2"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" \
      --build=x86_64-pc-linux-gnu --disable-static --enable-shared
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/lib/libpcre2-8.so"
  pkg_mark pcre2
fi

# --- libxcrypt ------------------------------------------------------------
if ! pkg_done libxcrypt; then
  pkg_log libxcrypt "building"
  extract_tarball libxcrypt-4.5.2.tar.xz
  src="$LFS_SRC/libxcrypt-4.5.2"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/libxcrypt"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" \
      --build=x86_64-pc-linux-gnu --enable-hashes=strong,glibc \
      --enable-obsolete-api=no --disable-static --disable-failure-tokens
  make -j"$JOBS" CFLAGS="$CROSS_CFLAGS -Wno-error=discarded-qualifiers"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/lib/libcrypt.so"
  pkg_mark libxcrypt
fi

# --- util-linux -----------------------------------------------------------
if ! pkg_done util-linux; then
  pkg_log util-linux "building"
  extract_tarball util-linux-2.42.2.tar.xz
  src="$LFS_SRC/util-linux-2.42.2"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/util-linux"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" \
      --build=x86_64-pc-linux-gnu --disable-static --disable-nls \
      --without-python --disable-chfn-chsh --disable-login --disable-su \
      --disable-runuser --disable-mountpoint --disable-liblastlog2 \
      --disable-asciidoc --disable-man-pages --disable-bash-completion \
      --disable-nologin --disable-sulogin --disable-kill \
      --without-systemd --disable-libmount-udev --disable-use-tty-group --disable-makeinstall-chown
  # ncurses in this sysroot has only the wide/tinfo variants; provide the
  # classic names expected by util-linux's configure probes.
  [[ -e "$LFS/usr/lib/libtinfo.so" ]] ||
    ln -sfn libtinfow.so "$LFS/usr/lib/libtinfo.so"
  [[ -e "$LFS/usr/lib/libncurses.so" ]] ||
    ln -sfn libncursesw.so "$LFS/usr/lib/libncurses.so"
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/lib/libmount.so"
  require_file "$LFS/usr/lib/pkgconfig/mount.pc"
  pkg_mark util-linux
fi

# --- kmod -----------------------------------------------------------------
if ! pkg_done kmod; then
  pkg_log kmod "building"
  extract_tarball kmod-34.2.tar.xz
  src="$LFS_SRC/kmod-34.2"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/kmod"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" \
      --build=x86_64-pc-linux-gnu --disable-static --disable-manpages \
      --disable-gtk-doc --without-zstd --without-xz --without-openssl \
      --without-zlib
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/lib/pkgconfig/libkmod.pc"
  pkg_mark kmod
fi

# --- openssl --------------------------------------------------------------
# systemd-resolved dlopen()s libcrypto.so.4/libssl.so.4 at runtime (DNS-over-TLS
# support is compiled in, and DLOPEN_LIBCRYPTO requires a shared library; static
# libcrypto.a alone makes manager_new fail with -EOPNOTSUPP).  Build both shared
# and static libraries, with -fPIC for the shared objects.
if ! pkg_done openssl; then
  pkg_log openssl "building"
  extract_tarball openssl-4.0.1.tar.gz
  src="$LFS_SRC/openssl-4.0.1"
  build="$LFS_BUILD/openssl"
  rm -rf "$build"; mkdir -p "$build"
  (
    cd "$src"
    if [[ -f Makefile ]]; then
      make clean >/dev/null 2>&1 || true
    fi
    ./Configure linux-generic64 no-asm no-tests shared \
      --prefix=/usr --libdir=lib \
      CC="$LFS_TGT-gcc" AR="$LFS_TGT-ar" RANLIB="$LFS_TGT-ranlib" \
      CFLAGS="-O2 -fPIC"
    make -j"$JOBS"
    make install_sw DESTDIR="$LFS"
  )
  require_file "$LFS/usr/lib/libcrypto.a"
  require_file "$LFS/usr/lib/libssl.a"
  require_file "$LFS/usr/lib/libcrypto.so"
  require_file "$LFS/usr/lib/libssl.so"
  require_file "$LFS/usr/bin/openssl"
  pkg_mark openssl
fi

# --- systemd --------------------------------------------------------------
if ! pkg_done systemd; then
  pkg_log systemd "building"
  extract_tarball systemd-261.2.tar.gz
  src="$LFS_SRC/systemd-261.2"
  lfs_apply_patches systemd "$src"
  # host gperf (build-time only)
  if [[ ! -x "$TARGET_HOST_BUILD_ROOT/host-tools/bin/gperf" ]]; then
    extract_tarball gperf-3.3.tar.gz
    gbuild="$TMP_ROOT/ch8-gperf-host"
    rm -rf "$gbuild"; mkdir -p "$gbuild"
    (cd "$gbuild" &&
      CC=/usr/bin/gcc CXX=/usr/bin/g++ \
        "$LFS_SRC/gperf-3.3/configure" --prefix="$TARGET_HOST_BUILD_ROOT/host-tools" &&
      make -j"$JOBS" && make install)
  fi
  build="$LFS_BUILD/systemd"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  cat > cross.cross <<CROSS
[binaries]
c = '$LFS_TGT-gcc'
cpp = '$LFS_TGT-gcc -E'
ar = '$LFS_TGT-ar'
strip = '$LFS_TGT-strip'
pkg-config = 'pkg-config'

[built-in options]
c_args = ['-O2', '-fPIE']
c_link_args = ['-pie']

[host_machine]
system = 'linux'
cpu_family = '$TARGET_MESON_CPU_FAMILY'
cpu = '$TARGET_MESON_CPU_FAMILY'
endian = 'little'
CROSS
  meson setup . "$src" --cross-file cross.cross \
    -Dlibdir=lib -Dmode=release -Dfirstboot=false -Dinstall-tests=false \
    -Dldconfig=false -Dsysusers=false -Drpmmacrosdir=no -Dhomed=disabled \
    -Dman=disabled -Dpamconfdir=no -Ddev-kvm-mode=0660 \
    -Dnobody-group=nogroup -Dsysupdate=disabled -Dukify=disabled \
    -Dtests=false -Dfuzz-tests=false -Dseccomp=disabled -Dselinux=disabled \
    -Dapparmor=disabled -Daudit=disabled -Dkmod=enabled \
    -Dlibmount=enabled -Dblkid=enabled -Dfdisk=enabled \
    -Dopenssl=enabled -Dlibcrypt=enabled -Dpcre2=enabled -Dzlib=enabled \
    -Dxz=enabled -Dzstd=disabled -Dlz4=disabled -Dbzip2=disabled \
    -Ddbus=disabled -Dacl=disabled -Dgcrypt=disabled -Dgnutls=disabled \
    -Dlibcurl=disabled -Dlibidn2=disabled -Dqrencode=disabled \
    -Dmicrohttpd=disabled -Dlibcryptsetup=disabled \
    -Dlibcryptsetup-plugins=disabled -Dpam=disabled -Dpwquality=disabled \
    -Dpasswdqc=disabled -Dpolkit=disabled -Delfutils=disabled \
    -Dlibarchive=disabled -Dxkbcommon=disabled -Dlibfido2=disabled \
    -Dtpm2=disabled -Dbootloader=disabled -Drepart=disabled \
    -Dremote=disabled -Dimportd=disabled -Dvmspawn=disabled \
    -Dnspawn=enabled -Dnss-myhostname=true -Dnss-mymachines=disabled \
    -Dnss-resolve=disabled -Dnss-systemd=true -Dtranslations=false \
    -Dhtml=disabled -Dbpf-framework=disabled > cfg.log 2>&1 ||
    { tail -n 30 cfg.log >&2; die "systemd configure failed"; }
  ninja -j"$JOBS"
  DESTDIR="$LFS" ninja install
  require_file "$LFS/usr/lib/systemd/systemd"
  require_file "$LFS/usr/bin/systemctl"
  pkg_mark systemd
fi

# --- dbus -----------------------------------------------------------------
if ! pkg_done dbus; then
  pkg_log dbus "building"
  extract_tarball dbus-1.16.2.tar.xz
  src="$LFS_SRC/dbus-1.16.2"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/dbus"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  cat > cross.cross <<CROSS
[binaries]
c = '$LFS_TGT-gcc'
ar = '$LFS_TGT-ar'
strip = '$LFS_TGT-strip'
pkg-config = 'pkg-config'

[built-in options]
c_args = ['-O2', '-fPIE']
c_link_args = []

[host_machine]
system = 'linux'
cpu_family = '$TARGET_MESON_CPU_FAMILY'
cpu = '$TARGET_MESON_CPU_FAMILY'
endian = 'little'
CROSS
  meson setup . "$src" --cross-file cross.cross \
    -Dlibdir=lib -Ddefault_library=shared -Dintrusive_tests=false \
    -Dmodular_tests=disabled -Dselinux=disabled -Dapparmor=disabled \
    -Dsystemd=enabled -Dsystemd_system_unitdir=/usr/lib/systemd/system \
    -Dsystemd_user_unitdir=/usr/lib/systemd/user \
    -Dlibaudit=disabled -Dxml_docs=disabled \
    -Ddoxygen_docs=disabled -Dducktype_docs=disabled \
    -Dx11_autolaunch=disabled -Dkqueue=disabled -Dlaunchd=disabled \
    > cfg.log 2>&1 || { tail -n 30 cfg.log >&2; die "dbus configure failed"; }
  meson configure . -Dprefix=/usr >/dev/null
  ninja -j"$JOBS"
  DESTDIR="$LFS" ninja install
  require_file "$LFS/usr/lib/libdbus-1.so"
  require_file "$LFS/usr/lib/pkgconfig/dbus-1.pc"
  pkg_mark dbus
fi

# --- attr / acl -----------------------------------------------------------
if ! pkg_done attr; then
  pkg_log attr "building"
  extract_tarball attr-2.6.0.tar.gz
  src="$LFS_SRC/attr-2.6.0"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/attr"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" \
      --build=x86_64-pc-linux-gnu --disable-static --disable-nls
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/include/attr/error_context.h"
  pkg_mark attr
fi

if ! pkg_done acl; then
  pkg_log acl "building"
  extract_tarball acl-2.4.0.tar.xz
  src="$LFS_SRC/acl-2.4.0"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/acl"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" \
      --build=x86_64-pc-linux-gnu --disable-static --disable-nls
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/lib/libacl.so"
  pkg_mark acl
fi

# --- procps-ng / psmisc ---------------------------------------------------
if ! pkg_done procps-ng; then
  pkg_log procps-ng "building"
  extract_tarball procps-ng-4.0.7.tar.xz
  src="$LFS_SRC/procps-ng-4.0.7"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/procps-ng"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" \
      --build=x86_64-pc-linux-gnu --disable-nls --disable-kill \
      --without-systemd --without-elogind --disable-pidwait
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/ps"
  pkg_mark procps-ng
fi

if ! pkg_done psmisc; then
  pkg_log psmisc "building"
  extract_tarball psmisc-23.7.tar.xz
  src="$LFS_SRC/psmisc-23.7"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/psmisc"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" \
      --build=x86_64-pc-linux-gnu
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/killall"
  require_file "$LFS/usr/bin/fuser"
  require_file "$LFS/usr/bin/pstree"
  [[ -L "$LFS/usr/bin/pstree.x11" ]] || die "psmisc: pstree.x11 symlink missing"
  pkg_mark psmisc
fi

# --- vim (vi/vim editor) ---------------------------------------------------
# Built in-tree: vim's top-level configure wrapper changes directory to src.
# Use libtinfo explicitly (ncurses 6.6 splits tgetent out of libncursesw).
if ! pkg_done vim; then
  pkg_log vim "building"
  extract_tarball vim-9.2.1025.tar.gz
  src="$LFS_SRC/vim-9.2.1025"
  lfs_use_linx_config_sub "$src"
  (
    cd "$src"
    rm -f src/auto/config.cache
    env "${CONFIGURE_ENV[@]}" \
      CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" LDFLAGS="-pie" \
      PKG_CONFIG_LIBDIR="$PKG_CONFIG_LIBDIR" \
      PKG_CONFIG_SYSROOT_DIR="$PKG_CONFIG_SYSROOT_DIR" \
      vim_cv_toupper_broken=no vim_cv_terminfo=yes vim_cv_tgetent=zero \
      vim_cv_getcwd_broken=no vim_cv_timer_create_works=yes \
      vim_cv_stat_ignores_slash=yes vim_cv_memmove_handles_overlap=yes \
      vim_cv_uname_output=Linux vim_cv_uname_r_output="$TARGET_KERNEL_VERSION" \
      vim_cv_uname_m_output="$TARGET_ARCH_LABEL" \
      ./configure --prefix=/usr --host="$LFS_TGT" \
        --build=x86_64-pc-linux-gnu \
        --with-features=huge --enable-multibyte --enable-gui=no --without-x \
        --disable-nls --disable-selinux --disable-gpm \
        --disable-gtk2-check --disable-gtk3-check --disable-fontset \
        --with-tlib=tinfo
    make -j"$JOBS"
    make DESTDIR="$LFS" STRIP="$LFS_TOOLS/bin/$LFS_TGT-strip" install
  )
  ln -sfn vim "$LFS/usr/bin/vi"
  require_file "$LFS/usr/bin/vim"
  require_file "$LFS/usr/bin/xxd"
  [[ -L "$LFS/usr/bin/vi" ]] || die "vim: /usr/bin/vi symlink missing"
  require_file "$LFS/usr/share/vim/vim92/doc/tags"
  pkg_mark vim
fi

# --- shadow (login/passwd/useradd) ---------------------------------------
# Required for real console login (agetty -> /bin/login) and account tools.
# Built without PAM (no libpam in sysroot): login uses shadow's own password
# checking against /etc/shadow (sha512-crypt via libxcrypt).
if ! pkg_done shadow; then
  pkg_log shadow "building"
  extract_tarball shadow-4.20.2.tar.xz
  src="$LFS_SRC/shadow-4.20.2"
  lfs_use_linx_config_sub "$src"
  build="$LFS_BUILD/shadow"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" LDFLAGS="-pie" \
    "$src/configure" --prefix=/usr --sysconfdir=/etc --host="$LFS_TGT" \
      --build=x86_64-pc-linux-gnu --disable-static --disable-nls \
      --without-libpam --disable-selinux --disable-audit --without-nscd \
      --disable-logind --without-su --without-bcrypt --without-yescrypt \
      --without-libbsd --disable-sssd --disable-utmpx --disable-bsubid \
      --with-group-name-max-length=32
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  require_file "$LFS/usr/bin/login"
  require_file "$LFS/usr/bin/passwd"
  require_file "$LFS/etc/login.defs"
  pkg_mark shadow
fi

# --- iproute2 (ip/ss/tc/bridge) -------------------------------------------
# Network configuration and diagnostics. SELinux/ELF/libcap/bpf disabled
# (not present in the target sysroot); the top-level Makefile supplies the
# -I../include flags, so only EXTRA_CFLAGS is overridden (not CFLAGS).
if ! pkg_done iproute2; then
  pkg_log iproute2 "building"
  extract_tarball iproute2-7.1.0.tar.xz
  src="$LFS_SRC/iproute2-7.1.0"
  build="$LFS_BUILD/iproute2"
  rm -rf "$build"; mkdir -p "$build"
  (cd "$build" &&
    CC="$LFS_TGT-gcc" HOSTCC=/usr/bin/gcc AR="$LFS_TGT-ar" \
      "$src/configure" --prefix=/usr --include_dir="$LFS/usr/include" \
        --libdir="$LFS/usr/lib" --libbpf_force off) >"$build/configure.log" 2>&1
  cp "$build/config.mk" "$src/config.mk"
  sed -i '/HAVE_SELINUX/d; /-lselinux/d; s/^HAVE_CAP:=y/HAVE_CAP:=n/; /^CFLAGS += -DHAVE_LIBCAP/d; s/^LDLIBS += *-L\/usr\/lib64 -lcap//; /^LDLIBS += .*-lcap/d; /HAVE_ELF/d; /-lelf/d' "$src/config.mk"
  make -C "$src" -j"$JOBS" EXTRA_CFLAGS="-I$LFS/usr/include"
  make -C "$src" install DESTDIR="$LFS" SBINDIR=/usr/sbin CONF_USR_DIR=/usr/share/iproute2
  require_file "$LFS/usr/sbin/ip"
  pkg_mark iproute2
fi

# --- inetutils (ping/ping6/ifconfig/telnet/traceroute/whois/logger) -------
# ping/ping6/traceroute are setuid root so non-root users can open raw
# sockets. The configure probe for PATH_PROCNET_DEV is cached explicitly
# (cross-compiling cannot probe /proc/net/dev on the target).
if ! pkg_done inetutils; then
  pkg_log inetutils "building"
  extract_tarball inetutils-2.8.tar.gz
  src="$LFS_SRC/inetutils-2.8"
  lfs_use_linx_config_sub "$src"
  [[ -f "$src/build-aux/config.sub" ]] && cp "$src/config.sub" "$src/build-aux/config.sub"
  build="$LFS_BUILD/inetutils"
  rm -rf "$build"; mkdir -p "$build"; cd "$build"
  env "${CONFIGURE_ENV[@]}" CC="$LFS_TGT-gcc" CFLAGS="$CROSS_CFLAGS" LDFLAGS="-pie" \
    inetutils_cv_path_procnet_dev=/proc/net/dev \
    "$src/configure" --prefix=/usr --host="$LFS_TGT" --build=x86_64-pc-linux-gnu \
      --disable-nls --disable-servers --disable-inetd --disable-ftpd \
      --disable-rshd --disable-rlogind --disable-syslogd --disable-talkd \
      --disable-telnetd --disable-tftpd --disable-uucpd --disable-rexecd \
      --without-wrap
  make -j"$JOBS"
  make DESTDIR="$LFS" install
  chmod 4755 "$LFS/usr/bin/ping" "$LFS/usr/bin/ping6" "$LFS/usr/bin/traceroute"
  require_file "$LFS/usr/bin/ping"
  require_file "$LFS/usr/bin/ifconfig"
  pkg_mark inetutils
fi

run_target_bin() {
  local bin="$1"; shift
  if [[ "$TARGET_ARCH_LABEL" == "$(uname -m)" ]]; then
    "$LFS$TARGET_DYNAMIC_LOADER_PATH" \
      --library-path "$LFS$TARGET_LIBDIR:$LFS$TARGET_SLIBDIR:$LFS/usr/lib:$LFS/lib64:$LFS/usr/lib/systemd:$LFS/usr/lib64/systemd" \
      "$bin" "$@"
  else
    "$QEMU_USER" -L "$LFS" "$bin" "$@"
  fi
}
# Extended LFS completeness: additional official LFS 13.1-systemd ecosystem
# packages (bc/bison/bzip2/e2fsprogs/flex/gdbm/iana-etc/less/lz4/mpdecimal/
# pkgconf/readline/sqlite/tzdata/zstd); per-package stamps allow resuming.
bash "$ROOT/scripts/lfs/chapter08-extra-packages.sh"

log "chapter08 system packages installed; smoke-checking systemd"
systemd_out="$(run_target_bin "$LFS/usr/lib/systemd/systemd" --version 2>&1)" ||
  die "systemd --version failed: $systemd_out"
printf '%s\n' "$systemd_out" | head -n 1
systemctl_out="$(run_target_bin "$LFS/usr/bin/systemctl" --version 2>&1)" ||
  die "systemctl --version failed: $systemctl_out"
printf '%s\n' "$systemctl_out" | head -n 1

touch "$STAMP"
log "chapter08-system ok"
