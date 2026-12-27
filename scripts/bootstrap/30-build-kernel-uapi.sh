#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从官方 linux-7.1.8 + kernel-7.1.8 补丁源码树执行 `make ARCH=linx headers` 导出 UAPI-Headers。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

LINUX_SRC="$BOOT_REPO/kernel/linux"
BUILD="$BOOT_WORK/build/kernel-uapi"
DEST="$BASELINE/kernel/uapi-headers-7.1.8-linx"
LOG="$BOOT_LOG_DIR/30-kernel-uapi.log"

require_file "$LINUX_SRC/Makefile"
rm -rf "$BUILD" "$DEST"
mkdir -p "$BUILD" "$DEST"

log "[30] exporting Linux 7.1.8-linx LinxISA UAPI headers (-j$BOOTSTRAP_JOBS)"
make -C "$LINUX_SRC" O="$BUILD" ARCH=linx \
  HOSTCC=cc HOSTCXX=c++ -j"$BOOTSTRAP_JOBS" headers \
  >"$LOG" 2>&1 || { tail -n 50 "$LOG" >&2; die "make headers failed; see $LOG"; }

find "$BUILD/usr/include" -type f ! -name '*.h' -delete
cp -a "$BUILD/usr/include/." "$DEST/"
cp -f "$LINUX_SRC/COPYING" "$BASELINE/kernel/COPYING"

count="$(find "$DEST" -type f -name '*.h' | wc -l)"
log "[30] UAPI-Headers ready: exported $count pure UAPI .h files into $DEST"
