#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# linx64 block request-merge regression (attempt_merge Oops).
#
# Historical failure: under writeback, blk-mq request merging entered
# attempt_merge() and faulted at attempt_merge+0x216 (bpc +0x1fc):
#   Unable to handle kernel paging request at next->start_time_ns + 24
# Root cause: baseline Linx clang miscompiled the inlined
# blk_discard_mergable(req) after next->start_time_ns was loaded into a0,
# emitting "lbui [a0, 24]" instead of reading req->cmd_flags via s1.
#
# This test creates many small dirty files and syncs, which reliably exercises
# the request-merge path.  It passes only if the guest completes the I/O and
# powers off without Oops/LINX_DIE/attempt_merge.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

KERNEL="${KERNEL:-$LFS/$TARGET_KERNEL_BOOT_IMAGE}"
if [[ -z "${IMAGE:-}" ]]; then
  if [[ -f "$TARGET_IMAGES_ROOT/lfs-linx.img" ]]; then
    IMAGE="$TARGET_IMAGES_ROOT/lfs-linx.img"
  else
    IMAGE="$LFS_BUILD/chapter10-image/lfs-linx.img"
  fi
fi
if [[ -z "${QEMU_SYSTEM_BIN:-}" ]]; then
  if [[ -x "$TARGET_HOST_BUILD_ROOT/qemu-system-gtk/qemu-system-linx64" ]]; then
    QEMU_SYSTEM_BIN="$TARGET_HOST_BUILD_ROOT/qemu-system-gtk/qemu-system-linx64"
  else
    QEMU_SYSTEM_BIN="$QEMU_SYSTEM"
  fi
fi
QEMU_BIN="$QEMU_SYSTEM_BIN"
LOG="${ATTEMPT_MERGE_LOG:-$LFS_LOGS_DIR/test-attempt-merge.log}"
CLEAN="${ATTEMPT_MERGE_CLEAN_LOG:-$LFS_LOGS_DIR/test-attempt-merge.clean.log}"
TIMEOUT="${ATTEMPT_MERGE_TIMEOUT:-100}"

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

[[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]] ||
  { printf 'SKIP: attempt_merge regression is linx64-specific (target=%s)\n' "$TARGET_NAME"; exit 0; }
[[ -x "$QEMU_BIN" ]] || { printf 'SKIP: qemu-system-linx64 missing: %s\n' "$QEMU_BIN"; exit 0; }
[[ -f "$KERNEL" ]] || { printf 'SKIP: kernel missing: %s\n' "$KERNEL"; exit 0; }
[[ -f "$IMAGE" ]] || { printf 'SKIP: image missing: %s\n' "$IMAGE"; exit 0; }

qemu_test_lock
mkdir -p "$LFS_LOGS_DIR"
rm -f "$LOG" "$CLEAN"
: >"$LOG"

# Guest command: 400 x 4 KiB writes followed by sync triggers writeback request
# merging; SCHED= records the active mq scheduler for diagnostics.
GUEST_CMD='mount -t proc proc /proc 2>/dev/null; mount -t sysfs sysfs /sys 2>/dev/null; echo SCHED=$(cat /sys/block/vda/queue/scheduler 2>/dev/null); mkdir -p /tmp/io; i=0; while [ $i -lt 400 ]; do dd if=/dev/zero of=/tmp/io/f$i bs=4096 count=1 2>/dev/null; i=$((i+1)); done; sync; echo ATTEMPT_MERGE_IO_DONE; poweroff -f'

set +e
timeout --signal=TERM --kill-after=5s "$TIMEOUT" \
  "$QEMU_BIN" -display none -serial "file:$LOG" -monitor none \
  -machine virt -m 512M -smp 1 \
  -kernel "$KERNEL" \
  -drive if=none,id=vd0,file="$IMAGE",format=raw,snapshot=on \
  -device virtio-blk-device,drive=vd0 \
  -append "lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/usr/bin/bash -- -c \"$GUEST_CMD\"" \
  -bios none </dev/null >/dev/null 2>&1
qemu_rc=$?
set -e

sed -E $'s/\x1B\\[[0-9;]*[A-Za-z]//g' "$LOG" | tr -d '\r' >"$CLEAN" 2>/dev/null || cp "$LOG" "$CLEAN"

if grep -aEq 'Oops|LINX_DIE|Unable to handle kernel|Kernel panic' "$CLEAN"; then
  bad "kernel error during writeback request-merge stress"
  grep -aE 'Unable to handle kernel|LINX_DIE|bpc : attempt_merge|\[<.*attempt_merge' "$CLEAN" | head -10 | sed 's/^/       /' || true
else
  ok "no Oops/LINX_DIE/Kernel panic during writeback merge stress"
fi
if grep -aq 'attempt_merge' "$CLEAN"; then
  bad "attempt_merge appeared in kernel log"
else
  ok "attempt_merge absent from kernel log"
fi
if grep -aq 'ATTEMPT_MERGE_IO_DONE' "$CLEAN"; then
  ok "guest writeback stress completed"
else
  bad "guest writeback stress did not complete"
fi
if (( qemu_rc == 0 )); then
  ok "QEMU exited 0 after poweroff"
else
  bad "QEMU exit=$qemu_rc (want 0 after poweroff)"
fi
if grep -aq 'SCHED=' "$CLEAN"; then
  printf '  INFO %s\n' "$(grep -a 'SCHED=' "$CLEAN" | tail -1)"
fi

printf '\nRESULT: %d passed, %d failed (qemu exit %s; log: %s)\n' \
  "$PASS" "$FAIL" "$qemu_rc" "$LOG"
(( FAIL == 0 ))
