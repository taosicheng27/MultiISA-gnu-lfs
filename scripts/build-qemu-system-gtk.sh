#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Compatibility wrapper for the legacy linx64 system-QEMU build entry.
#
# Unified QEMU 11.2.0 layout: canonical system/user binaries are produced
# once by scripts/build-qemu-unified.sh into $QEMU_BIN_DIR
# (build/host/qemu-11.2.0/qemu-system-* and qemu-*). This wrapper delegates to
# that build and refreshes build/targets/linx64/host/qemu-system-gtk/ as
# compatibility symlinks.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help)
      echo "usage: build-qemu-system-gtk.sh [--force]"
      echo "  compatibility wrapper: builds unified QEMU 11.2.0 into $QEMU_BIN_DIR"
      exit 0
      ;;
    *) die "unknown argument: $arg" ;;
  esac
done

if (( FORCE == 1 )); then
  bash "$ROOT/scripts/build-qemu-unified.sh" --force
else
  bash "$ROOT/scripts/build-qemu-unified.sh"
fi

LEGACY="$ROOT/build/targets/linx64/host/qemu-system-gtk"
rm -rf "$LEGACY"
mkdir -p "$LEGACY"
for arch in x86_64 aarch64 riscv64 loongarch64 linx64; do
  src="$QEMU_BIN_DIR/qemu-system-$arch"
  [[ -x "$src" ]] || continue
  rel="$(realpath --relative-to="$LEGACY" "$src")"
  ln -sfn "$rel" "$LEGACY/qemu-system-$arch"
done
require_exec "$LEGACY/qemu-system-linx64"
"$LEGACY/qemu-system-linx64" --version | head -1
log "system QEMU OK (canonical: $QEMU_BIN_DIR/qemu-system-linx64; legacy symlink dir: $LEGACY)"
