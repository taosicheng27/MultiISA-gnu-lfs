#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Cold-boot loop: repeatedly boot the LFS image in QEMU and verify it reaches
# serial-getty login prompt without kernel Oops/panic.  Useful for catching
# intermittent bring-up regressions before release.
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
require_file "$KERNEL"
require_file "$IMAGE"
require_exec "$QEMU_BIN"
LOOPS="${REBOOT_LOOPS:-2}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-220}"
LOG_DIR="$LFS_LOGS_DIR"
mkdir -p "$LOG_DIR"
qemu_test_lock

PASS=0
FAIL=0
for i in $(seq 1 "$LOOPS"); do
  log_file="$LOG_DIR/test-reboot-loop-$i.log"
  rm -f "$log_file"
  : >"$log_file"
  set +e
  timeout --signal=TERM --kill-after=5s "$BOOT_TIMEOUT" \
    "$QEMU_BIN" -display none -serial "file:$log_file" -monitor none -machine virt -m 512M -smp 1 \
    -kernel "$KERNEL" \
    -drive if=none,id=vd0,file="$IMAGE",format=raw,snapshot=on \
    -device virtio-blk-device,drive=vd0 \
    -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/sbin/init' \
    -bios none </dev/null >/dev/null 2>&1 &
  qpid=$!
  set -e
  seen=0
  for _ in $(seq 1 "$BOOT_TIMEOUT"); do
    if grep -aq 'linx login:' "$log_file"; then
      seen=1
      break
    fi
    kill -0 "$qpid" 2>/dev/null || break
    sleep 1
  done
  kill "$qpid" 2>/dev/null || true
  wait "$qpid" 2>/dev/null || true

  if (( seen )) && ! grep -aEq 'Oops|LINX_DIE|Unable to handle kernel|Kernel panic' "$log_file"; then
    printf '  PASS boot %d reached login prompt without kernel errors\n' "$i"
    PASS=$((PASS + 1))
  else
    printf '  FAIL boot %d (login_seen=%d, log=%s)\n' "$i" "$seen" "$log_file"
    tail -20 "$log_file" | sed 's/^/       /'
    FAIL=$((FAIL + 1))
  fi
done

printf 'RESULT: %d passed, %d failed (loops=%d)\n' "$PASS" "$FAIL" "$LOOPS"
(( FAIL == 0 ))
