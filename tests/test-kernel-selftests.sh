#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Kernel selftests subset on the Linx guest kernel (not qemu-user): build
# size/get_size.c and exec/execveat.c with the target compiler, inject them
# into a temporary copy of the ext4 image, boot the kernel with bash as init
# and check the TAP results plus the absence of kernel Oops/panic.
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
GCC="$LFS/tools/bin/$LFS_TGT-gcc"
SELFTESTS="$KERNEL_SRC/tools/testing/selftests"
LOG="${KERNEL_SELFTEST_LOG:-$LFS_LOGS_DIR/test-kernel-selftests.log}"
TIMEOUT="${KERNEL_SELFTEST_TIMEOUT:-150}"

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

[[ -x "$QEMU_BIN" ]] || { printf 'SKIP: qemu-system-linx64 missing: %s\n' "$QEMU_BIN"; exit 0; }
[[ -f "$KERNEL" ]] || { printf 'SKIP: kernel missing: %s\n' "$KERNEL"; exit 0; }
[[ -f "$IMAGE" ]] || { printf 'SKIP: image missing: %s\n' "$IMAGE"; exit 0; }
require_exec "$GCC"
require_file "$SELFTESTS/size/get_size.c"
require_file "$SELFTESTS/exec/execveat.c"
command -v debugfs >/dev/null || { printf 'SKIP: debugfs missing\n'; exit 0; }

WORK="$(mktemp -d --tmpdir="$TMP_ROOT" linx-kselftest.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root/subdir"

"$GCC" -O2 -static -ffreestanding -nostartfiles -s \
  "$SELFTESTS/size/get_size.c" -o "$WORK/root/get_size"
"$GCC" -O2 -static -I"$SELFTESTS" \
  "$SELFTESTS/exec/execveat.c" -o "$WORK/root/execveat"
cp "$WORK/root/execveat" "$WORK/root/execveat.denatured"
chmod 0644 "$WORK/root/execveat.denatured"
printf '#!/bin/bash\nexit $*\n' > "$WORK/root/script"
chmod 0755 "$WORK/root/script"
printf 'all:\n\t@true\n' > "$WORK/root/Makefile"
cat > "$WORK/root/run.sh" <<'EOS'
#!/usr/bin/bash
mkdir -p /proc /sys
/usr/bin/mount -t proc proc /proc
/usr/bin/mount -t sysfs sysfs /sys
/usr/bin/mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
/usr/bin/ln -sfn /proc/self/fd /dev/fd
/usr/bin/ln -sfn /proc/self/fd/0 /dev/stdin
/usr/bin/ln -sfn /proc/self/fd/1 /dev/stdout
/usr/bin/ln -sfn /proc/self/fd/2 /dev/stderr
cd /kselftests
./get_size
echo GET_SIZE_RC=$?
./execveat
echo EXECVEAT_RC=$?
echo KSELFTEST_DONE
/usr/sbin/poweroff -f
EOS
chmod 0755 "$WORK/root/run.sh"

IMG="$WORK/lfs-linx.img"
cp --sparse=always "$IMAGE" "$IMG"

dbg() { debugfs -w -R "$1" "$IMG" >/dev/null 2>&1; }
dbg "mkdir /kselftests"
dbg "mkdir /kselftests/subdir"
for f in get_size execveat execveat.denatured script Makefile run.sh; do
  dbg "write $WORK/root/$f /kselftests/$f"
done
for f in get_size execveat script run.sh; do
  dbg "set_inode_field /kselftests/$f mode 0100755"
done
dbg "set_inode_field /kselftests/execveat.denatured mode 0100644"
dbg "symlink /kselftests/execveat.symlink execveat"
debugfs -R "stat /kselftests/execveat" "$IMG" >/dev/null 2>&1 ||
  { printf 'FAIL: cannot inject selftests into image copy\n'; exit 1; }

rm -f "$LOG"
qemu_test_lock
set +e
timeout --signal=TERM --kill-after=5s "$TIMEOUT" \
  "$QEMU_BIN" -display none -serial "file:$LOG" -monitor none \
  -machine virt -m 512M -smp 1 \
  -kernel "$KERNEL" \
  -drive if=none,id=vd0,file="$IMG",format=raw,snapshot=on \
  -device virtio-blk-device,drive=vd0 \
  -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/usr/bin/bash -- /kselftests/run.sh' \
  -bios none </dev/null >/dev/null 2>&1
qemu_rc=$?
set -e

CLEAN="$LFS_LOGS_DIR/test-kernel-selftests.clean.log"
mkdir -p "$LFS_LOGS_DIR"
sed -E $'s/\x1B\\[[0-9;]*[A-Za-z]//g' "$LOG" | tr -d '\r' >"$CLEAN" 2>/dev/null || cp "$LOG" "$CLEAN"

if grep -aEq 'Oops|LINX_DIE|Unable to handle kernel|Kernel panic' "$CLEAN"; then
  bad "kernel error in selftest boot log"
else
  ok "no Oops/LINX_DIE/Kernel panic"
fi
if grep -aq 'KSELFTEST_DONE' "$CLEAN"; then
  ok "guest selftest run completed"
else
  bad "guest selftest run did not complete"
fi
if grep -aq 'GET_SIZE_RC=0' "$CLEAN" && grep -aq '^ok 1 get runtime memory use' "$CLEAN"; then
  ok "size/get_size TAP pass"
else
  bad "size/get_size failed"
fi
if grep -aq 'EXECVEAT_RC=0' "$CLEAN" && grep -aq '^1\.\.54' "$CLEAN" &&
   ! grep -aq '^not ok' "$CLEAN"; then
  ok "exec/execveat 54 TAP tests pass"
else
  bad "exec/execveat failed"
fi

printf '\nRESULT: %d passed, %d failed (qemu exit %s; log: %s)\n' \
  "$PASS" "$FAIL" "$qemu_rc" "$LOG"
(( FAIL == 0 ))
