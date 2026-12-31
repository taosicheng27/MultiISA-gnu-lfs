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
QEMU_SYSTEM_BIN="${QEMU_SYSTEM_BIN:-$QEMU_SYSTEM}"
QEMU_BIN="$QEMU_SYSTEM_BIN"
LOOPS="${REBOOT_LOOPS:-2}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-220}"
LOG_DIR="$LFS_LOGS_DIR"
mkdir -p "$LOG_DIR"
qemu_test_lock

PASS=0
FAIL=0
RETRIES="${QEMU_BOOT_RETRIES:-2}"
RETRY_DELAY="${QEMU_BOOT_RETRY_DELAY:-2}"
[[ "$RETRIES" =~ ^[0-9]+$ ]] || RETRIES=2
[[ "$RETRY_DELAY" =~ ^[0-9]+$ ]] || RETRY_DELAY=2
MAX_ATTEMPTS=$((RETRIES + 1))
for i in $(seq 1 "$LOOPS"); do
  attempt=1
  while :; do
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
      if (( attempt > 1 )); then
        printf '  PASS boot %d reached login prompt (recovered on attempt %d/%d)\n' "$i" "$attempt" "$MAX_ATTEMPTS"
      else
        printf '  PASS boot %d reached login prompt without kernel errors\n' "$i"
      fi
      PASS=$((PASS + 1))
      break
    fi
    if (( attempt >= MAX_ATTEMPTS )); then
      printf '  FAIL boot %d (login_seen=%d, attempts=%d, log=%s)\n' "$i" "$seen" "$attempt" "$log_file"
      tail -20 "$log_file" | sed 's/^/       /'
      FAIL=$((FAIL + 1))
      break
    fi
    printf '  WARN boot %d attempt %d/%d failed (login_seen=%d); retrying in %ss\n' \
      "$i" "$attempt" "$MAX_ATTEMPTS" "$seen" "$RETRY_DELAY"
    sleep "$RETRY_DELAY"
    attempt=$((attempt + 1))
  done
done

printf 'RESULT: %d passed, %d failed (loops=%d)\n' "$PASS" "$FAIL" "$LOOPS"
(( FAIL == 0 ))
