#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Cross-built Perl 5.44 / Python 3.14 + autotools + Python packaging stack.
#
# Builds shared host x86_64 Perl 5.44 / Python 3.14 tools under
#   build/host/cross-interpreters/
# then cross-builds target Perl/Python into $LFS, installs autoconf/automake/
# libtool and the pure-Python packaging stack into $LFS, and records one
# stamp per package under $LFS_STAMPS/chapter08/.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

PKG_STAMPS="$LFS_STAMPS/chapter08"
mkdir -p "$PKG_STAMPS" "$LFS_SRC" "$LFS_BUILD"
pkg_done() { [[ -f "$PKG_STAMPS/$1.done" ]]; }
pkg_mark() { touch "$PKG_STAMPS/$1.done"; }
pkg_log()  { log "[ch8-lang:$1] $*"; }

# Do not inherit target cross-compiler flags from chapter08-extra-packages.sh.
unset CC CXX AR RANLIB CFLAGS CXXFLAGS LDFLAGS CPPFLAGS \
      PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR PKG_CONFIG_PATH || true

need_p1=0
for _stamp in perl python autoconf automake libtool flit_core packaging \
              wheel jinja2 setuptools markupsafe meson; do
  pkg_done "$_stamp" || need_p1=1
done
if (( need_p1 == 0 )); then
  log "[ch8-lang] all Perl/Python artifacts already stamped; skipping"
  exit 0
fi

HOST_TOOLS_ROOT="${HOST_INTERPRETERS_ROOT:-$GNU_LFS_ROOT/build/host/cross-interpreters}"
HOST_PERL_PREFIX="$HOST_TOOLS_ROOT/perl-5.44"
HOST_PY_PREFIX="$HOST_TOOLS_ROOT/python-3.14"
HOST_PERL="$HOST_PERL_PREFIX/bin/perl"
HOST_GEN="$HOST_PERL_PREFIX/bin/generate_uudmap"
HOST_PY="$HOST_PY_PREFIX/bin/python3.14"

# --- shared host Perl 5.44.0 -------------------------------------------------
if [[ ! -x "$HOST_PERL" || ! -x "$HOST_GEN" ]]; then
  pkg_log host-perl "building host Perl 5.44.0 in $HOST_PERL_PREFIX"
  mkdir -p "$HOST_TOOLS_ROOT"
  hsrc="$HOST_TOOLS_ROOT/perl-host-src"
  rm -rf "$hsrc"; mkdir -p "$hsrc"
  tar -xf "$LFS_SOURCES/perl-5.44.0.tar.xz" -C "$hsrc" --strip-components=1
  chmod -R u+w "$hsrc"
  (
    cd "$hsrc"
    sh ./Configure -des -Dprefix="$HOST_PERL_PREFIX" \
      -Dman1dir=none -Dman3dir=none -Dcc=gcc -Dusethreads \
      -Uinstallusrbinperl > "$LOGS_ROOT/build-perl-host-configure.log" 2>&1
    make -j"$JOBS" > "$LOGS_ROOT/build-perl-host-make.log" 2>&1
    make install > "$LOGS_ROOT/build-perl-host-install.log" 2>&1
  )
  install -m 0755 "$hsrc/generate_uudmap" "$HOST_GEN"
fi
require_exec "$HOST_PERL"
require_exec "$HOST_GEN"

# --- shared host Python 3.14.7 ----------------------------------------------
if [[ ! -x "$HOST_PY" ]]; then
  pkg_log host-python "building host Python 3.14.7 in $HOST_PY_PREFIX"
  mkdir -p "$HOST_TOOLS_ROOT"
  psrc="$HOST_TOOLS_ROOT/python-host-src"
  pbuild="$HOST_TOOLS_ROOT/python-host-build"
  rm -rf "$psrc" "$pbuild"; mkdir -p "$psrc" "$pbuild"
  tar -xf "$LFS_SOURCES/Python-3.14.7.tar.xz" -C "$psrc" --strip-components=1
  (
    cd "$pbuild"
    "$psrc/configure" --prefix="$HOST_PY_PREFIX" \
      --without-ensurepip --disable-test-modules \
      > "$LOGS_ROOT/build-python-host-configure.log" 2>&1
    make -j"$JOBS" > "$LOGS_ROOT/build-python-host-make.log" 2>&1
    make install > "$LOGS_ROOT/build-python-host-install.log" 2>&1
  )
fi
require_exec "$HOST_PY"
if ! "$HOST_PY" -m pip --version >/dev/null 2>&1; then
  pkg_log host-python "bootstrapping host pip from bundled wheel"
  "$HOST_PY" -m ensurepip --default-pip > "$LOGS_ROOT/build-python-host-ensurepip.log" 2>&1
fi
"$HOST_PY" -m pip --version >/dev/null 2>&1 || die "host pip unavailable in $HOST_PY"

# --- target Perl 5.44.0 ------------------------------------------------------
if ! pkg_done perl; then
  pkg_log perl "cross-building target Perl 5.44.0"
  if [[ ! -d "$LFS_SRC/perl-5.44.0" ]]; then
    tar -xf "$LFS_SOURCES/perl-5.44.0.tar.xz" -C "$LFS_SRC"
  fi
  build="$LFS_BUILD/extra-perl"
  rm -rf "$build"; mkdir -p "$build"
  cp -a "$LFS_SRC/perl-5.44.0"/. "$build"/
  chmod -R u+w "$build"
  lfs_apply_patches perl "$build"

  targetdir="$TMP_ROOT/perl-targetdir"
  mkdir -p "$targetdir"
  if [[ "$TARGET_ARCH_LABEL" == "x86_64" ]]; then
    loader="$LFS/lib64/ld-linux-x86-64.so.2"
    require_file "$loader"
    cat > "$build/Cross/run-adb" <<EOF
#!/bin/sh
cwd=""; envcmd=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -cwd) cwd="\$2"; shift 2 ;;
    -env) envcmd="\$2"; shift 2 ;;
    *) break ;;
  esac
done
exe="\$1"; shift
[ -n "\$cwd" ] && cd "\$cwd" || true
[ -n "\$envcmd" ] && eval "\$envcmd"
exec "$loader" --library-path "$LFS/lib64:$LFS/lib:$LFS/usr/lib:$LFS/usr/lib64" "\$exe" "\$@"
EOF
  else
    cat > "$build/Cross/run-adb" <<EOF
#!/bin/sh
cwd=""; envcmd=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -cwd) cwd="\$2"; shift 2 ;;
    -env) envcmd="\$2"; shift 2 ;;
    *) break ;;
  esac
done
exe="\$1"; shift
[ -n "\$cwd" ] && cd "\$cwd" || true
[ -n "\$envcmd" ] && eval "\$envcmd"
exec "$QEMU_USER" -E LD_LIBRARY_PATH="$TARGET_SLIBDIR:$TARGET_LIBDIR:/lib:/usr/lib:/lib64:/usr/lib64:/lib64/lp64d" -L "$LFS" "\$exe" "\$@"
EOF
  fi
  chmod +x "$build/Cross/run-adb"

  (
    cd "$build"
    export PATH="$LFS_TOOLS/bin:$PATH"
    sh ./Configure -des \
      -Dusecrosscompile -Dtargetrun=adb -Dtargetto=cp -Dtargetfrom=cp \
      -Dtargethost="$TARGET_ARCH_LABEL" \
      -Dtargetarch="$LFS_TGT" \
      -Darchname="$TARGET_ARCH_LABEL-linux-gnu-thread-multi" \
      -Dtargetdir="$targetdir" \
      -Dcc="$LFS_TOOLS/bin/$LFS_TGT-gcc" \
      -Dar="$LFS_TOOLS/bin/$LFS_TGT-ar" \
      -Dranlib="$LFS_TOOLS/bin/$LFS_TGT-ranlib" \
      -Dnm="$LFS_TOOLS/bin/$LFS_TGT-nm" \
      -Dlibc="$TARGET_LIBC_SO_PATH" \
      -Dlibpth="$TARGET_SLIBDIR /lib /usr/lib $TARGET_LIBDIR" \
      -Dhostperl="$HOST_PERL" -Dhostgenerate="$HOST_GEN" \
      -Accflags=-fPIE -Aldflags=-pie -Doptimize=-O2 \
      -Dprefix=/usr -Dman1dir=none -Dman3dir=none \
      -Dusethreads -Uusedl -Uinstallusrbinperl \
      > "$LFS_LOGS_DIR/build-perl-target-configure.log" 2>&1

    python3 - "$build/makefile" "$build/Cross/run-adb" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
run_adb = sys.argv[2]
lines = p.read_text().splitlines()
out = []
i = 0
while i < len(lines):
    line = lines[i]
    if line.startswith("RUN_PERL = "):
        out.append("RUN_PERL = $(HOST_PERL)")
        i += 1
        continue
    if line.startswith("RUN = "):
        out.append("RUN = " + run_adb)
        i += 1
        continue
    if line.startswith("utilities:"):
        out.append("utilities:")
        out.append('\t@echo "skipping utilities for cross build"')
        i += 1
        while i < len(lines) and lines[i].startswith("\t"):
            i += 1
        continue
    out.append(line)
    i += 1
p.write_text("\n".join(out) + "\n")
PY

    host_archlib="$("$HOST_PERL" -MConfig -e 'print $Config{archlib}')"
    python3 - "$build/installperl" "$host_archlib" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
archlib = sys.argv[2]
s = p.read_text()
old = "    @INC = 'lib';\n"
new = "    @INC = ('lib', '%s');\n" % archlib.replace("'", "")
if old not in s:
    raise SystemExit("installperl INC anchor not found")
p.write_text(s.replace(old, new, 1))
PY

    export PERL_USE_UNSAFE_INC=1
    make -j"$JOBS" all > "$LFS_LOGS_DIR/build-perl-target-make-all.log" 2>&1
    make install.perl DESTDIR="$LFS" > "$LFS_LOGS_DIR/build-perl-target-install.log" 2>&1
  )
  require_file "$LFS/usr/bin/perl"
  pkg_mark perl
fi

# --- target Python 3.14.7 ----------------------------------------------------
if ! pkg_done python; then
  pkg_log python "cross-building target Python 3.14.7"
  if [[ ! -d "$LFS_SRC/Python-3.14.7" ]]; then
    tar -xf "$LFS_SOURCES/Python-3.14.7.tar.xz" -C "$LFS_SRC"
  fi
  psrc="$LFS_SRC/Python-3.14.7"
  lfs_use_config_sub "$psrc"

  # ncurses' pc generator baked LDFLAGS=-pie into Libs; strip it from target
  # pkg-config metadata before Python's curses module probe/compile.
  for d in "$LFS/usr/lib/pkgconfig" "$LFS/usr/lib64/pkgconfig" "$LFS/usr/share/pkgconfig"; do
    [[ -d "$d" ]] || continue
    for pc in "$d"/*.pc; do
      [[ -e "$pc" ]] || continue
      sed -i 's/ -pie//g' "$pc"
    done
  done

  build="$LFS_BUILD/extra-python"
  rm -rf "$build"; mkdir -p "$build"
  (
    cd "$build"
    export PATH="$LFS_TOOLS/bin:$PATH"
    env PKG_CONFIG_LIBDIR="$LFS/usr/lib/pkgconfig:$LFS/usr/lib64/pkgconfig:$LFS/usr/share/pkgconfig" \
      PKG_CONFIG_SYSROOT_DIR="$LFS" PKG_CONFIG_PATH="" \
      CC="$LFS_TOOLS/bin/$LFS_TGT-gcc" \
      CXX="$LFS_TOOLS/bin/$LFS_TGT-g++" \
      AR="$LFS_TOOLS/bin/$LFS_TGT-ar" \
      RANLIB="$LFS_TOOLS/bin/$LFS_TGT-ranlib" \
      CFLAGS="-O2 -fPIE" LDFLAGS="" \
      ac_cv_buggy_getaddrinfo=no \
      ac_cv_file__dev_ptmx=yes \
      ac_cv_file__dev_ptc=no \
      "$psrc/configure" \
        --host="$LFS_TGT" --build="$TARGET_BUILD_TRIPLET" \
        --prefix=/usr --without-ensurepip --disable-test-modules \
        --with-build-python="$HOST_PY" \
        > "$LFS_LOGS_DIR/build-python-target-configure.log" 2>&1

    python3 - Makefile <<'PY'
from pathlib import Path
p = Path("Makefile")
s = p.read_text()
# Avoid -pie on shared extension links; add it only to the python executable.
s = s.replace("-pie", "")
s = s.replace("LINKFORSHARED=\t-Xlinker -export-dynamic",
              "LINKFORSHARED=\t-Xlinker -export-dynamic -pie")
# OpenSSL 4 removed legacy version-specific method functions.
ssl_flags = (" -DOPENSSL_NO_SSL3 -DOPENSSL_NO_SSL3_METHOD"
             " -DOPENSSL_NO_TLS1_METHOD -DOPENSSL_NO_TLS1_1_METHOD"
             " -DOPENSSL_NO_TLS1_2_METHOD")
lines = s.splitlines()
for i, line in enumerate(lines):
    if line.startswith("MODULE__SSL_CFLAGS="):
        lines[i] = line + ssl_flags
        break
p.write_text("\n".join(lines) + "\n")
PY

    make -j"$JOBS" > "$LFS_LOGS_DIR/build-python-target-make.log" 2>&1
    make install DESTDIR="$LFS" > "$LFS_LOGS_DIR/build-python-target-install.log" 2>&1
  )
  # Static libpython.a is only for embedding and bloats the image (47–238 MB);
  # the interpreter and all extension modules are already complete.
  rm -f "$LFS"/usr/lib/python3.14/config-*/libpython3.14.a
  require_file "$LFS/usr/bin/python3.14"
  pkg_mark python
fi

# --- autoconf / automake / libtool ------------------------------------------
build_autotools() {
  name="$1"; tarball="$2"; shift 2
  if pkg_done "$name"; then return 0; fi
  pkg_log "$name" "building $name"
  src="$LFS_BUILD/extra-$name"
  rm -rf "$src"; mkdir -p "$src"
  tar -xf "$LFS_SOURCES/$tarball" -C "$src" --strip-components=1
  lfs_use_config_sub "$src"
  (
    cd "$src"
    if [[ "$name" == libtool ]]; then
      # libtool also builds libltdl; cross-build it for the target rather than
      # installing host-architecture libltdl objects into $LFS.
      rm -f "$LFS"/usr/lib/libltdl*
      env CC="$LFS_TOOLS/bin/$LFS_TGT-gcc" \
          CXX="$LFS_TOOLS/bin/$LFS_TGT-g++" \
          AR="$LFS_TOOLS/bin/$LFS_TGT-ar" \
          RANLIB="$LFS_TOOLS/bin/$LFS_TGT-ranlib" \
          ./configure --prefix=/usr --host="$LFS_TGT" \
            --build="$TARGET_BUILD_TRIPLET" "$@" \
          > "$LFS_LOGS_DIR/build-$name-configure.log" 2>&1
    else
      ./configure --prefix=/usr "$@" > "$LFS_LOGS_DIR/build-$name-configure.log" 2>&1
    fi
    make -j"$JOBS" > "$LFS_LOGS_DIR/build-$name-make.log" 2>&1
    make DESTDIR="$LFS" install > "$LFS_LOGS_DIR/build-$name-install.log" 2>&1
  )
  pkg_mark "$name"
}
build_autotools autoconf autoconf-2.73.tar.xz
build_autotools automake automake-1.18.1.tar.xz --docdir=/usr/share/doc/automake-1.18.1
build_autotools libtool libtool-2.6.2.tar.xz

# --- Python packaging stack --------------------------------------------------
SP="$LFS/usr/lib/python3.14/site-packages"
mkdir -p "$SP" "$LFS_BUILD/python-pkgs"
install_py_pkg() {
  stamp="$1"; tarball="$2"; dir="$3"; probe="$4"; force_no_cc="${5:-0}"
  if pkg_done "$stamp"; then return 0; fi
  pkg_log "$stamp" "installing Python package $dir"
  rm -rf "$LFS_BUILD/python-pkgs/$dir"
  tar -xf "$LFS_SOURCES/$tarball" -C "$LFS_BUILD/python-pkgs"
  if [[ "$force_no_cc" == 1 ]]; then
    env CC=/bin/false PYTHONPATH="$SP" "$HOST_PY" -m pip install \
      --no-index --no-deps --no-build-isolation --no-compile \
      --root "$LFS" --prefix /usr \
      "$LFS_BUILD/python-pkgs/$dir" \
      > "$LFS_LOGS_DIR/build-python-pkg-$stamp.log" 2>&1
  else
    env PYTHONPATH="$SP" "$HOST_PY" -m pip install \
      --no-index --no-deps --no-build-isolation --no-compile \
      --root "$LFS" --prefix /usr \
      "$LFS_BUILD/python-pkgs/$dir" \
      > "$LFS_LOGS_DIR/build-python-pkg-$stamp.log" 2>&1
  fi
  [[ -e "$LFS/$probe" ]] || die "Python package $stamp missing probe: $probe"
  pkg_mark "$stamp"
}
install_py_pkg flit_core flit_core-4.0.2.tar.gz flit_core-4.0.2 \
  usr/lib/python3.14/site-packages/flit_core/__init__.py
install_py_pkg packaging packaging-26.3.tar.gz packaging-26.3 \
  usr/lib/python3.14/site-packages/packaging/__init__.py
install_py_pkg wheel wheel-0.48.0.tar.gz wheel-0.48.0 \
  usr/bin/wheel
install_py_pkg jinja2 jinja2-3.1.6.tar.gz jinja2-3.1.6 \
  usr/lib/python3.14/site-packages/jinja2/__init__.py
install_py_pkg setuptools setuptools-84.0.0.tar.gz setuptools-84.0.0 \
  usr/lib/python3.14/site-packages/setuptools/__init__.py
install_py_pkg markupsafe markupsafe-3.0.3.tar.gz markupsafe-3.0.3 \
  usr/lib/python3.14/site-packages/markupsafe/__init__.py 1
install_py_pkg meson meson-1.12.0.tar.gz meson-1.12.0 \
  usr/bin/meson

# Console-script shebangs generated by host pip point at the host toolchain;
# rewrite them to the target interpreter.
python3 - "$LFS" "$HOST_PY_PREFIX" <<'PY'
import sys
from pathlib import Path
lfs = Path(sys.argv[1])
prefix = sys.argv[2].encode()
needle = b"#!" + prefix + b"/bin/python3.14"
bindir = lfs / "usr" / "bin"
if bindir.is_dir():
    for p in bindir.iterdir():
        if not p.is_file() or p.is_symlink():
            continue
        data = p.read_bytes()
        if data.startswith(needle):
            p.write_bytes(b"#!/usr/bin/python3\n" + data[len(needle)+1:])
PY

log "chapter08 Perl/Python toolchain and packaging stack installed"
