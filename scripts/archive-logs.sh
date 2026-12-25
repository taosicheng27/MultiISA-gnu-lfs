#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Compress large historical build/QEMU evidence logs under $LOGS_ROOT to keep
# the workspace /logs footprint bounded.  Small reports and release evidence
# files stay uncompressed; already compressed files are skipped.
#
# Usage: bash scripts/archive-logs.sh [MIN_SIZE_KB]   (default 2048 KiB)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

MIN_KB="${1:-2048}"
[[ "$MIN_KB" =~ ^[0-9]+$ ]] || die "MIN_SIZE_KB must be numeric: $MIN_KB"
require_dir "$LOGS_ROOT"

before_kb="$(du -sk "$LOGS_ROOT" | awk '{print $1}')"
count=0
while IFS= read -r -d '' f; do
  case "$f" in
    *.gz) continue ;;
    "$LFS_LOGS_DIR/results.tsv") continue ;;
    "$LFS_LOGS_DIR/chapter10-image-boot.log") continue ;;
    "$LFS_LOGS_DIR/chapter10-kernel-boot.log") continue ;;
    "$LFS_LOGS_DIR/test-systemd-boot.clean.log") continue ;;
    "$LFS_LOGS_DIR/test-systemd-boot.log") continue ;;
    "$LFS_LOGS_DIR/chapter11-diskboot-boot.clean.log") continue ;;
    "$LFS_LOGS_DIR/chapter11-diskboot-firmware.log") continue ;;
  esac
  # Keep top-level test logs uncompressed; only archive nested build/QEMU logs.
  [[ "$(dirname "$f")" == "$LOGS_ROOT" ]] && continue
  gzip -9 -f -- "$f"
  count=$((count + 1))
done < <(find "$LOGS_ROOT" -type f -size +"${MIN_KB}"k -print0)
after_kb="$(du -sk "$LOGS_ROOT" | awk '{print $1}')"
log "archive-logs: compressed $count files; ${before_kb} KiB -> ${after_kb} KiB"
