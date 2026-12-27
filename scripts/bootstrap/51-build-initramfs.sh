#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从 Linux 7.1.8-linx 内核树 tools/linxisa/initramfs/ 源码（trap_init.c、busybox.c、sig_tramp.c）
#          编译并打包生成 Initramfs（initramfs-userspace-proof.cpio 与 initramfs-interactive.cpio）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

INITRD_BUILDER="$BOOT_REPO/kernel/linux/tools/linxisa/initramfs/build.sh"
WORK_O="$BOOT_WORK/build/initramfs-o"
PROOF_DIR="$WORK_O/proof"
INTER_DIR="$WORK_O/interactive"
LOG="$BOOT_LOG_DIR/51-initramfs.log"

require_file "$INITRD_BUILDER"
require_exec "$LLVM_BIN/clang"
require_exec "$LLVM_BIN/ld.lld"

rm -rf "$WORK_O"
mkdir -p "$PROOF_DIR" "$INTER_DIR" "$(dirname "$PROOF_INITRD")"

log "[51] building Initramfs initramfs-userspace-proof.cpio (INIT_VARIANT=tinytrap)"
env INIT_VARIANT=tinytrap \
  O="$WORK_O" \
  OUT_DIR="$PROOF_DIR" \
  LLVM_BUILD="$(dirname "$LLVM_BIN")" \
  CLANG="$LLVM_BIN/clang" \
  bash "$INITRD_BUILDER" >"$LOG" 2>&1 || { tail -n 50 "$LOG" >&2; die "proof initramfs build failed; see $LOG"; }

require_file "$PROOF_DIR/initramfs.cpio"
cp -f "$PROOF_DIR/initramfs.cpio" "$PROOF_INITRD"

log "[51] building Initramfs initramfs-interactive.cpio (INIT_VARIANT=busybox)"
env INIT_VARIANT=busybox \
  O="$WORK_O" \
  OUT_DIR="$INTER_DIR" \
  LLVM_BUILD="$(dirname "$LLVM_BIN")" \
  CLANG="$LLVM_BIN/clang" \
  bash "$INITRD_BUILDER" >>"$LOG" 2>&1 || { tail -n 50 "$LOG" >&2; die "interactive initramfs build failed; see $LOG"; }

require_file "$INTER_DIR/initramfs.cpio"
cp -f "$INTER_DIR/initramfs.cpio" "$INTERACTIVE_INITRD"

# 归一化 CPIO newc 头部中的 inode/mtime/devmajor/devminor，确保不同构建时刻与宿主文件系统的字节级一致性
python3 - "$SOURCE_DATE_EPOCH" "$PROOF_INITRD" "$INTERACTIVE_INITRD" <<'PY'
import pathlib, sys

mtime_hex = f"{int(sys.argv[1]):08x}".encode("ascii")
for cpio_file in sys.argv[2:]:
    p = pathlib.Path(cpio_file)
    buf = bytearray(p.read_bytes())
    off = 0
    ino = 1
    while off + 110 <= len(buf):
        assert buf[off:off+6] == b"070701", f"unexpected cpio magic in {cpio_file} at {off}"
        filesize = int(buf[off+54:off+62], 16)
        namesize = int(buf[off+94:off+102], 16)
        noff = off + 110
        name = bytes(buf[noff:noff+namesize-1]).decode("utf-8", "replace")
        if name != "TRAILER!!!":
            buf[off+6:off+14] = f"{ino:08x}".encode("ascii")
            buf[off+46:off+54] = mtime_hex
            buf[off+62:off+70] = b"00000000"
            buf[off+70:off+78] = b"00000001"
            ino += 1
        doff = (noff + namesize + 3) & ~3
        off = (doff + filesize + 3) & ~3
        if name == "TRAILER!!!":
            break
    p.write_bytes(buf)
PY

log "[51] Initramfs ready: $PROOF_INITRD & $INTERACTIVE_INITRD"
