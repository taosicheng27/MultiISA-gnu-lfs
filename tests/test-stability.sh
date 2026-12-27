#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Stability regression: cold-boot loop + guest CPU/memory/IO stress boot.
# Also records the QEMU Linx machine SMP constraint: linx virt accepts only
# -smp 1 or -smp 4 (Core4); -smp 2 is rejected, and the current kernel is
# built with CONFIG_SMP=n, so true SMP bring-up remains blocked on QEMU IPI/
# INTC modeling.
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
BOOTS="${STABILITY_BOOTS:-2}"
STRESS_TIMEOUT="${STRESS_TIMEOUT:-100}"
LOG="$LFS_LOGS_DIR/test-stability-stress.log"
mkdir -p "$LFS_LOGS_DIR"

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

[[ -x "$QEMU_BIN" ]] || { printf 'SKIP: qemu-system-linx64 missing: %s\n' "$QEMU_BIN"; exit 0; }
[[ -f "$KERNEL" ]] || { printf 'SKIP: kernel missing: %s\n' "$KERNEL"; exit 0; }
[[ -f "$IMAGE" ]] || { printf 'SKIP: image missing: %s\n' "$IMAGE"; exit 0; }
qemu_test_lock

# 1. Cold-boot loop (login prompt + no Oops/LINX_DIE/panic).
if REBOOT_LOOPS="$BOOTS" bash "$ROOT/tests/test-reboot-loop.sh"; then
  ok "cold boot loop ($BOOTS boots)"
else
  bad "cold boot loop ($BOOTS boots)"
fi

# 2. Stress boot: 4 CPU busy loops + 3x32 MiB file I/O in /tmp + sync/poweroff.
rm -f "$LOG"
set +e
timeout --signal=TERM --kill-after=5s "$STRESS_TIMEOUT" \
  "$QEMU_BIN" -display none -serial "file:$LOG" -monitor none \
  -machine virt -m 512M -smp 1 \
  -kernel "$KERNEL" \
  -drive if=none,id=vd0,file="$IMAGE",format=raw,snapshot=on \
  -device virtio-blk-device,drive=vd0 \
  -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/usr/bin/bash -- -c "cd /tmp; echo STRESS_START; j=0; while [ $j -lt 4 ]; do (k=0; while [ $k -lt 3000 ]; do k=$((k+1)); done) & j=$((j+1)); done; i=0; while [ $i -lt 3 ]; do dd if=/dev/zero of=/tmp/f$i bs=1M count=32 2>/dev/null; i=$((i+1)); done; wait; sync; echo STRESS_DONE; poweroff -f"' \
  -bios none </dev/null >/dev/null 2>&1
qemu_rc=$?
set -e
CLEAN="$LFS_LOGS_DIR/test-stability-stress.clean.log"
sed -E $'s/\x1B\\[[0-9;]*[A-Za-z]//g' "$LOG" | tr -d '\r' >"$CLEAN" 2>/dev/null || cp "$LOG" "$CLEAN"
if grep -aEq 'Oops|LINX_DIE|Unable to handle kernel|Kernel panic' "$CLEAN"; then
  bad "kernel error in stress boot"
else
  ok "stress boot no Oops/LINX_DIE/Kernel panic"
fi
if grep -aq 'STRESS_DONE' "$CLEAN"; then
  ok "guest CPU/IO stress completed"
else
  bad "guest CPU/IO stress did not complete"
fi

# 3. Record SMP constraint (informational, not a failure).
SMPLOG="$LFS_LOGS_DIR/test-stability-smp2.log"
set +e
timeout 10 "$QEMU_BIN" -display none -serial none -monitor none \
  -machine virt -m 512M -smp 2 -kernel "$KERNEL" -append 'console=ttyS0' -bios none \
  >"$SMPLOG" 2>&1
smp_rc=$?
set -e
if (( smp_rc != 0 )) && grep -q 'supports either 1 PE or Core4' "$SMPLOG"; then
  printf '  INFO QEMU linx virt rejects -smp 2 (supports 1 PE or Core4 -smp 4); kernel CONFIG_SMP=n -> SMP bring-up blocked on QEMU IPI/INTC model\n'
elif (( smp_rc == 124 )); then
  printf '  INFO QEMU -smp 2 booted (timeout expected)\n'
else
  printf '  INFO QEMU -smp 2 rc=%s: %s\n' "$smp_rc" "$(head -n 1 "$SMPLOG" 2>/dev/null || true)"
fi

printf '\nRESULT: %d passed, %d failed (boots=%d; stress log: %s)\n' \
  "$PASS" "$FAIL" "$BOOTS" "$LOG"
(( FAIL == 0 ))
