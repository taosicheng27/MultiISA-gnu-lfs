#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从锁定 LinxISA/linux (6.18.8) 源码树执行 `make ARCH=linx headers` 导出 UAPI-Headers（985 个纯文本 UAPI 头文件）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

LINUX_SRC="$BOOT_REPO/kernel/linux"
BUILD="$BOOT_WORK/build/kernel-uapi"
DEST="$BASELINE/kernel/uapi-headers-6.18.8-linx"
LOG="$BOOT_LOG_DIR/30-kernel-uapi.log"

require_file "$LINUX_SRC/Makefile"
rm -rf "$BUILD" "$DEST"
mkdir -p "$BUILD" "$DEST"

log "[30] exporting Linux 6.18.8 LinxISA UAPI headers (-j$BOOTSTRAP_JOBS)"
make -C "$LINUX_SRC" O="$BUILD" ARCH=linx \
  HOSTCC=cc HOSTCXX=c++ -j"$BOOTSTRAP_JOBS" headers \
  >"$LOG" 2>&1 || { tail -n 50 "$LOG" >&2; die "make headers failed; see $LOG"; }

find "$BUILD/usr/include" -type f ! -name '*.h' -delete
cp -a "$BUILD/usr/include/." "$DEST/"
cp -f "$LINUX_SRC/COPYING" "$BASELINE/kernel/COPYING"

count="$(find "$DEST" -type f -name '*.h' | wc -l)"
log "[30] UAPI-Headers ready: exported $count pure UAPI .h files into $DEST"
