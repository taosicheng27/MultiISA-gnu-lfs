#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 6.x: file (target).  magic.mgc is compiled by the just-built target
# `file` under qemu (the host file version differs, so the cross rule
# rejects it).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter06-file.done"
[[ -f "$STAMP" ]] && { log "already done: $STAMP"; exit 0; }
require_file "$LFS_STAMPS/chapter06-glibc-shared.done"

extract_tarball file-5.48.tar.gz
SRC="$LFS_SRC/file-5.48"
lfs_use_config_sub "$SRC"
BUILD="$LFS_BUILD/file"
rm -rf "$BUILD"; mkdir -p "$BUILD"; cd "$BUILD"

log "configure file (host=$LFS_TGT)"
CC="$LFS_TGT-gcc" CXX="$LFS_TGT-g++" \
CFLAGS="-O2 -fPIE" LDFLAGS="-pie" \
ac_cv_c_stack_direction=-1 \
sv_cv_stack_direction=-1 \
sv_cv_stack_direction_msg="grows down" \
"$SRC/configure" \
  --prefix=/usr \
  --host="$LFS_TGT" \
  --build="$TARGET_BUILD_TRIPLET" \
  --disable-nls

log "build file"
make -j"$JOBS" -C "$BUILD/src"

# Wrapper so the cross magic.mgc rule runs the real target binary (libtool
# leaves a shell script in src/file).  Non-native targets run it under
# qemu-user; a native target (x86_64) runs it with the target sysroot loader
# (the host loader may be an older glibc than the freshly built one).
if [[ "$TARGET_ARCH_LABEL" == "$(uname -m)" ]]; then
  cat >"$BUILD/file-wrap.sh" <<EOF
#!/bin/sh
exec "$LFS$TARGET_DYNAMIC_LOADER_PATH" \\
  --library-path "$BUILD/src/.libs:$LFS$TARGET_LIBDIR:$LFS$TARGET_SLIBDIR:$LFS/usr/lib:$LFS/lib64" \\
  "$BUILD/src/.libs/file" "\$@"
EOF
else
  cat >"$BUILD/file-wrap.sh" <<EOF
#!/bin/sh
LD_LIBRARY_PATH="$BUILD/src/.libs" exec "$QEMU_USER" -L "$LFS" "$BUILD/src/.libs/file" "\$@"
EOF
fi
chmod +x "$BUILD/file-wrap.sh"

log "build file magic"
make -j"$JOBS" FILE_COMPILE="$BUILD/file-wrap.sh" FILE_COMPILE_DEP=

log "install file into $LFS"
make DESTDIR="$LFS" install

require_file "$LFS/usr/bin/file"
touch "$STAMP"
