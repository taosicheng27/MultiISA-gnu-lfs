#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 构建系统态 GTK QEMU（linx64-softmmu）：
#   $TARGET_HOST_BUILD_ROOT/qemu-system-gtk/qemu-system-linx64
# 依赖已打补丁的 QEMU 工作树 $TARGET_SRC_ROOT/qemu-linx
# （由 scripts/build-qemu-static.sh 首次创建并应用 patches/targets/<t>/qemu/*.patch）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "usage: build-qemu-system-gtk.sh [--force]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

SRC="${QEMU_WORK_SRC:-$TARGET_SRC_ROOT/qemu-linx}"
BUILD="${QEMU_SYSTEM_BUILD:-$TARGET_HOST_BUILD_ROOT/qemu-system-gtk}"
LOG="$LOGS_ROOT/qemu-system-build.log"
require_dir "$SRC"
mkdir -p "$(dirname "$BUILD")" "$LOGS_ROOT"

if [[ ! -f "$SRC/.linx-qemu-patches-applied" && ! -f "$SRC/target/linx/gdbstub.c" ]]; then
  die "QEMU source not patched yet: $SRC (run scripts/build-qemu-static.sh first)"
fi

if [[ -x "$BUILD/qemu-system-linx64" ]] && ((FORCE == 0)); then
  log "reusing existing $BUILD/qemu-system-linx64 (use --force to rebuild)"
else
  log "configuring system QEMU (linx64-softmmu, gtk) in $BUILD (source $SRC)"
  rm -rf "$BUILD"
  mkdir -p "$BUILD"
  (
    cd "$BUILD"
    "$SRC/configure" \
        --target-list=linx64-softmmu \
        --disable-download \
        --disable-install-blobs \
        --disable-docs \
        --disable-werror \
        --disable-sdl \
        --disable-vnc \
        --disable-spice \
        --disable-opengl \
        --disable-curses \
        --disable-brlapi \
        --disable-libudev \
        --disable-libusb \
        --disable-seccomp \
        --enable-gtk
  ) >"$LOG" 2>&1 || {
    tail -n 40 "$LOG" >&2
    die "configure failed; see $LOG"
  }
  if grep -q '^werror = true$' "$BUILD/config-meson.cross" 2>/dev/null; then
    sed -i 's/^werror = true$/werror = false/' "$BUILD/config-meson.cross"
    (cd "$BUILD" && pyvenv/bin/meson --internal regenerate "$SRC" .) >>"$LOG" 2>&1 ||
      die "meson regenerate failed; see $LOG"
  fi
  log "building qemu-system-linx64 (gtk)"
  if ! ninja -C "$BUILD" -j "$JOBS" qemu-system-linx64 >>"$LOG" 2>&1; then
    tail -n 60 "$LOG" >&2
    die "ninja failed; see $LOG"
  fi
fi

require_exec "$BUILD/qemu-system-linx64"
"$BUILD/qemu-system-linx64" --version | head -1
log "system QEMU OK: $BUILD/qemu-system-linx64"
