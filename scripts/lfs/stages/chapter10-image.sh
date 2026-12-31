#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 10.x: bootable ext4 root image (multi-target; for linx64 QEMU -kernel
# loads $LFS/$TARGET_KERNEL_BOOT_IMAGE, i.e. boot/vmlinux-7.1.8-linx).
#
# Inputs:
#   - $LFS (chapter10-kernel done, systemd base system installed)
#   - $LFS/$TARGET_KERNEL_BOOT_IMAGE
#   - $QEMU_SYSTEM (unified patched QEMU 11.2.0 system binary)
#
# Steps:
#   1. stage the trimmed rootfs (scripts/lfs/rootfs-stage.sh: prune, rootfs
#      fixes, hwdb, PTO note normalization to 184B, bash smoke)
#   2. pack it into an ext4 image (mke2fs -d root.tar, uid/gid 0)
#   3. verify the filesystem (e2fsck + debugfs metadata assertions) and that
#      image copies of libc.so.6 / ld.so carry the canonical 184B PTO note
#   4. boot the image with QEMU -kernel and a bash-init smoke command
#      (snapshot=on so the image file is not modified by the boot)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter10-image.done"
if [[ -f "$STAMP" && "${CI_FORCE_STAGE:-0}" != "1" ]]; then
  log "already done: $STAMP"
  exit 0
fi
if [[ "${CI_FORCE_STAGE:-0}" == "1" ]]; then
  log "CI_FORCE_STAGE=1: re-running chapter10-image (overwrite root image)"
fi

require_file "$LFS_STAMPS/chapter10-kernel.done"
KERNEL="$LFS/$TARGET_KERNEL_BOOT_IMAGE"
require_file "$KERNEL"
require_file "$LFS$TARGET_LIBC_SO_PATH"
require_file "$LFS/usr/lib/systemd/systemd"
require_file "$ROOT/scripts/lfs/rootfs-stage.sh"
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  require_file "$ROOT/scripts/normalize-pto-note.py"
fi

# 目标系统调试工具：原生 gdb + gdbserver（缺失时按需构建）。
if [[ ! -x "$TARGET_OUT_ROOT/gdb-target/bin/${LFS_TGT}-gdb" && ! -x "$TARGET_OUT_ROOT/gdb-target/bin/gdb" ]]; then
  log "building target-native gdb for image"
  bash "$ROOT/scripts/build-gdb-target.sh"
fi
if [[ ! -x "$TARGET_OUT_ROOT/gdbserver/bin/gdbserver" ]]; then
  log "building target gdbserver for image"
  bash "$ROOT/scripts/build-gdbserver.sh"
fi
GDB_SRC="$TARGET_OUT_ROOT/gdb-target/bin/${LFS_TGT}-gdb"
if [[ ! -x "$GDB_SRC" ]]; then
  GDB_SRC="$TARGET_OUT_ROOT/gdb-target/bin/gdb"
fi
require_exec "$GDB_SRC"
# 将目标 gdb/gdbserver 同步安装到 $LFS，使手工 chroot 环境与最终镜像一致
# （rootfs-stage 仍会把它们安装进 staging rootfs）。
install -m 0755 "$GDB_SRC" "$LFS/usr/bin/gdb"
ln -sfn gdb "$LFS/usr/bin/${LFS_TGT}-gdb"
install -m 0755 "$TARGET_OUT_ROOT/gdbserver/bin/gdbserver" "$LFS/usr/bin/gdbserver"
if [[ -d "$TARGET_OUT_ROOT/gdb-target/share/gdb" ]]; then
  mkdir -p "$LFS/usr/share/gdb"
  cp -a "$TARGET_OUT_ROOT/gdb-target/share/gdb/." "$LFS/usr/share/gdb/"
fi

QEMU_BIN="${QEMU_SYSTEM_BIN:-$QEMU_SYSTEM}"
if [[ ! -x "$QEMU_BIN" ]]; then
  die "patched QEMU system binary not found: $QEMU_BIN (build build/host/qemu-11.2.0/qemu-system-linx64)"
fi
for tool in mke2fs debugfs e2fsck tar truncate sha256sum python3; do
  command -v "$tool" >/dev/null || die "host tool not found: $tool"
done

IMG_DIR="$LFS_BUILD/chapter10-image"
STAGE_DIR="${STAGE_DIR:-$IMG_DIR/root}"
IMG="$IMG_DIR/$TARGET_IMAGE_FILE"
ROOT_TAR="$IMG_DIR/root.tar"
BOOT_LOG="$LFS_LOGS_DIR/chapter10-image-boot.log"
IMAGE_SIZE_MB="${IMAGE_SIZE_MB:-4096}"
IMAGE_LABEL="${IMAGE_LABEL:-$TARGET_OS_ID}"
# Fixed UUID keeps the label/identity stable across rebuilds.
IMAGE_UUID="${IMAGE_UUID:-5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-90}"

log "chapter10-image: kernel=$KERNEL qemu=$QEMU_BIN"
log "image: $IMG (${IMAGE_SIZE_MB}M, label=$IMAGE_LABEL, uuid=$IMAGE_UUID)"

# --- 1. staging rootfs (includes PTO note normalization) -------------------
log "staging rootfs"
STAGE_DIR="$STAGE_DIR" bash "$ROOT/scripts/lfs/rootfs-stage.sh"
require_dir "$STAGE_DIR"
require_file "$STAGE_DIR/usr/lib/systemd/systemd"
require_file "$STAGE_DIR/etc/fstab"
require_file "$STAGE_DIR/usr/lib/udev/hwdb.bin"

# --- 2. build ext4 image ---------------------------------------------------
rm -f "$IMG" "$ROOT_TAR"
truncate -s "${IMAGE_SIZE_MB}M" "$IMG"
if command -v fakeroot-tcp >/dev/null 2>&1; then
  log "fakeroot-tcp mke2fs -t ext4 -E root_owner=0:0 -d $STAGE_DIR"
  fakeroot-tcp -- mke2fs -q -F -t ext4 -E root_owner=0:0 -L "$IMAGE_LABEL" -U "$IMAGE_UUID" -d "$STAGE_DIR" "$IMG"
elif unshare -Ur true 2>/dev/null; then
  log "unshare -Ur mke2fs -t ext4 -E root_owner=0:0 -d $STAGE_DIR"
  unshare -Ur mke2fs -q -F -t ext4 -E root_owner=0:0 -L "$IMAGE_LABEL" -U "$IMAGE_UUID" -d "$STAGE_DIR" "$IMG"
else
  log "packing rootfs.tar (uid/gid 0)"
  tar --numeric-owner --owner=0 --group=0 -C "$STAGE_DIR" -cf "$ROOT_TAR" .
  tar_mb=$(( ($(stat -c '%s' "$ROOT_TAR") + 1024 * 1024 - 1) / (1024 * 1024) ))
  log "root.tar: ${tar_mb}M"
  log "mke2fs -t ext4 -d root.tar"
  mke2fs -q -F -t ext4 -L "$IMAGE_LABEL" -U "$IMAGE_UUID" -d "$ROOT_TAR" "$IMG"
  rm -f "$ROOT_TAR"
fi

img_bytes=$(stat -c '%s' "$IMG")
img_mb=$(( img_bytes / (1024 * 1024) ))
log "image written: ${img_mb}M bytes=$img_bytes"
du_mb=$(du -m "$IMG" | awk '{print $1}')
log "image on-disk (sparse): ${du_mb}M"

# --- 3. filesystem/content verification ------------------------------------
log "e2fsck -fn"
e2fsck -fn "$IMG" >/dev/null

dstat() { debugfs -R "stat $1" "$IMG" 2>/dev/null; }
dcheck() { debugfs -R "$1" "$IMG" 2>/dev/null; }
dstat_any() {
  local p
  for p in "$@"; do
    dstat "$p" | grep -q 'Type: regular' && return 0
  done
  return 1
}

dstat /sbin/init | grep -q 'Type: symlink' ||
  die "image: /sbin/init is not a symlink"
dstat /sbin/init | grep -q 'Fast link dest: "../usr/lib/systemd/systemd"' ||
  die "image: /sbin/init target mismatch"
dstat /etc/systemd/system/systemd-journal-flush.service | grep -q 'Fast link dest: "/dev/null"' ||
  die "image: journal-flush service not masked"
dstat /usr/lib/systemd/systemd | grep -q 'Type: regular' ||
  die "image: /usr/lib/systemd/systemd missing"
dstat /usr/lib/systemd/systemd | grep -q 'User:     0   Group:     0' ||
  die "image: systemd not owned by root"
dstat /usr/bin/bash | grep -q 'Type: regular' ||
  die "image: /usr/bin/bash missing"
dstat /usr/bin/bash | grep -q 'User:     0   Group:     0' ||
  die "image: bash not owned by root"
dstat /tmp | grep -q 'Mode:  01777' ||
  die "image: /tmp is not 1777 (got: $(dstat /tmp | head -1))"
dstat /var/tmp | grep -q 'Mode:  01777' ||
  die "image: /var/tmp is not 1777"
dstat /etc/fstab | grep -q 'Type: regular' || die "image: /etc/fstab missing"
dstat /etc/machine-id | grep -q 'Type: regular' || die "image: /etc/machine-id missing"
dstat /usr/lib/udev/hwdb.bin | grep -q 'Type: regular' || die "image: hwdb.bin missing"
# 校验目标机原生 gcc/g++ 开发环境已完整包含在根文件系统镜像内。
dstat /usr/bin/gcc | grep -q 'Type: regular' || die "image: /usr/bin/gcc missing"
dstat /usr/bin/cc | grep -q 'Type: symlink' || die "image: /usr/bin/cc symlink missing"
dstat /usr/bin/g++ | grep -q 'Type: regular' || die "image: /usr/bin/g++ missing"
dstat /usr/libexec/gcc/$LFS_TGT/16.2.0/cc1 | grep -q 'Type: regular' ||
  die "image: cc1 missing"
dstat /usr/libexec/gcc/$LFS_TGT/16.2.0/cc1plus | grep -q 'Type: regular' ||
  die "image: cc1plus missing"
dstat /usr/include/stdio.h | grep -q 'Type: regular' || die "image: /usr/include/stdio.h missing"
dstat /usr/include/c++/16.2.0/iostream | grep -q 'Type: regular' ||
  die "image: C++ headers missing"
dstat_any "$TARGET_LIBDIR/libc.a" || die "image: libc.a missing"
dstat_any /usr/lib/libstdc++.a /usr/lib64/libstdc++.a || die "image: libstdc++.a missing"
dstat_any /usr/lib/libstdc++.so.6.0.36 /usr/lib64/libstdc++.so.6.0.36 ||
  die "image: libstdc++.so missing"
dstat /usr/lib/gcc/$LFS_TGT/16.2.0/libgcc_eh.a | grep -q 'Type: regular' ||
  die "image: libgcc_eh.a missing"
if [[ -f "$LFS$TARGET_LIBDIR/rcrt1.o" ]]; then
  dstat "$TARGET_LIBDIR/rcrt1.o" | grep -q 'Type: regular' ||
    die "image: rcrt1.o missing"
fi
dstat /usr/bin/gdb | grep -q 'Type: regular' || die "image: /usr/bin/gdb missing"
dstat "/usr/bin/${LFS_TGT}-gdb" | grep -q 'Type: symlink' ||
  die "image: /usr/bin/${LFS_TGT}-gdb symlink missing"
dstat /usr/bin/gdbserver | grep -q 'Type: regular' ||
  die "image: /usr/bin/gdbserver missing"
# 目标系统 vim / psmisc 功能。
dstat /usr/bin/vim | grep -q 'Type: regular' || die "image: /usr/bin/vim missing"
dstat /usr/bin/vi | grep -q 'Type: symlink' || die "image: /usr/bin/vi symlink missing"
dstat /usr/bin/killall | grep -q 'Type: regular' || die "image: /usr/bin/killall missing"
dstat /usr/bin/fuser | grep -q 'Type: regular' || die "image: /usr/bin/fuser missing"
dstat /usr/bin/pstree | grep -q 'Type: regular' || die "image: /usr/bin/pstree missing"

# PTO note canonical check on files extracted from the image (linx64 only).
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  CHECK_DIR="$IMG_DIR/.check"
  rm -rf "$CHECK_DIR"
  mkdir -p "$CHECK_DIR"
  for f in /lib/libc.so.6 /lib/ld-linux-linx64.so.1; do
    base="$(basename "$f")"
    debugfs -R "dump $f $CHECK_DIR/$base" "$IMG" >/dev/null 2>&1 ||
      die "image: cannot dump $f"
    require_file "$CHECK_DIR/$base"
  done
  note_out="$(python3 "$ROOT/scripts/normalize-pto-note.py" --check \
    "$CHECK_DIR/libc.so.6" "$CHECK_DIR/ld-linux-linx64.so.1" 2>&1)" ||
    { printf '%s\n' "$note_out" >&2; die "image: PTO note check failed"; }
  log "image PTO note: $(printf '%s\n' "$note_out" | tail -1)"
  rm -rf "$CHECK_DIR"
fi

# --- 4. boot smoke on the image (bash as init, snapshot overlay) -----------
qemu_test_lock
log "QEMU boot smoke (bash init, log=$BOOT_LOG)"
: >"$BOOT_LOG"
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  BOOT_CMD='echo CHAPTER10_IMAGE_BOOT_OK; /usr/bin/gdb --version | head -1; /usr/bin/gdbserver --version | head -1; echo TARGET_GDB_OK; poweroff -f'
  BOOT_APPEND="lpj=1000000 loglevel=7 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/usr/bin/bash -- -c \"$BOOT_CMD\""
  QEMU_ARGS=(-nographic -monitor none -machine virt -m 512M -smp 1
    -kernel "$KERNEL"
    -drive if=none,id=vd0,file="$IMG",format=raw,snapshot=on
    -device virtio-blk-device,drive=vd0
    -append "$BOOT_APPEND" -bios none)
else
  BOOT_CMD='echo CHAPTER10_IMAGE_BOOT_OK; /usr/bin/systemctl --version | head -1; poweroff -f'
  case "$TARGET_KERNEL_ARCH" in
    x86)
      BOOT_APPEND="loglevel=7 console=ttyS0 panic=-1 root=/dev/vda rw init=/usr/bin/bash -- -c \"$BOOT_CMD\""
      QEMU_ARGS=(-nographic -monitor none -machine pc -m 512M -smp 1 -no-reboot
        -kernel "$KERNEL"
        -drive if=none,id=vd0,file="$IMG",format=raw,snapshot=on
        -device virtio-blk-pci,drive=vd0
        -append "$BOOT_APPEND") ;;
    arm64)
      BOOT_APPEND="loglevel=7 console=ttyAMA0 panic=-1 root=/dev/vda rw init=/usr/bin/bash -- -c \"$BOOT_CMD\""
      QEMU_ARGS=(-nographic -monitor none -machine virt -cpu max -m 512M -smp 1 -no-reboot
        -kernel "$KERNEL"
        -drive if=none,id=vd0,file="$IMG",format=raw,snapshot=on
        -device virtio-blk-device,drive=vd0
        -append "$BOOT_APPEND") ;;
    riscv)
      BOOT_APPEND="loglevel=7 console=ttyS0 panic=-1 root=/dev/vda rw init=/usr/bin/bash -- -c \"$BOOT_CMD\""
      QEMU_ARGS=(-nographic -monitor none -machine virt -m 512M -smp 1 -no-reboot
        -bios default
        -kernel "$KERNEL"
        -drive if=none,id=vd0,file="$IMG",format=raw,snapshot=on
        -device virtio-blk-device,drive=vd0
        -append "$BOOT_APPEND") ;;
    loongarch)
      BOOT_APPEND="loglevel=7 console=ttyS0 panic=-1 root=/dev/vda rw init=/usr/bin/bash -- -c \"$BOOT_CMD\""
      QEMU_ARGS=(-nographic -monitor none -machine virt -m 512M -smp 1 -no-reboot
        -kernel "$KERNEL"
        -drive if=none,id=vd0,file="$IMG",format=raw,snapshot=on
        -device virtio-blk-pci,drive=vd0
        -append "$BOOT_APPEND") ;;
  esac
fi
boot_attempt=1
boot_max_attempts=$(( ${QEMU_BOOT_RETRIES:-2} + 1 ))
boot_delay="${QEMU_BOOT_RETRY_DELAY:-2}"
while :; do
  : >"$BOOT_LOG"
  set +e
  timeout --signal=TERM --kill-after=5s "$BOOT_TIMEOUT" \
    "$QEMU_BIN" "${QEMU_ARGS[@]}" >"$BOOT_LOG" 2>&1
  boot_rc=$?
  set -e
  boot_err=""
  if ! grep -aq 'EXT4-fs (vda): mounted filesystem' "$BOOT_LOG"; then
    boot_err="ext4 root not mounted"
  elif ! grep -aq 'CHAPTER10_IMAGE_BOOT_OK' "$BOOT_LOG"; then
    boot_err="bash init did not run"
  elif [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]] && ! grep -aq 'TARGET_GDB_OK' "$BOOT_LOG"; then
    boot_err="target gdb/gdbserver did not run"
  elif [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]] && ! grep -aq 'GNU gdb' "$BOOT_LOG"; then
    boot_err="target gdb --version failed"
  elif [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]] && ! grep -aq 'GNU gdbserver' "$BOOT_LOG"; then
    boot_err="target gdbserver --version failed"
  elif ! grep -aq 'reboot: Power down' "$BOOT_LOG"; then
    boot_err="poweroff did not complete"
  elif grep -aEq 'Oops|Kernel panic|Unable to handle kernel|user fault' "$BOOT_LOG"; then
    boot_err="kernel error in boot log"
  elif (( boot_rc != 0 )); then
    boot_err="qemu exit=$boot_rc (want 0 after poweroff)"
  fi
  if [[ -z "$boot_err" ]]; then
    log "QEMU boot smoke PASS (attempt $boot_attempt/$boot_max_attempts, qemu exit=$boot_rc)"
    break
  fi
  if (( boot_attempt >= boot_max_attempts )); then
    tail -n 40 "$BOOT_LOG" >&2
    die "image boot: $boot_err (after $boot_attempt attempts; log=$BOOT_LOG)"
  fi
  log "WARN: image boot attempt $boot_attempt/$boot_max_attempts failed: $boot_err; retrying in ${boot_delay}s"
  sleep "$boot_delay"
  boot_attempt=$((boot_attempt + 1))
done

# --- 5. publish image link and stamp --------------------------------------
# 规范位置：images/targets/<target>/<image>（按五指令集目标命名空间独立存放）。
mkdir -p "$TARGET_IMAGES_ROOT"
ln -sfn "../../../build/targets/$LFS_TARGET_NAME/lfs-build/chapter10-image/$TARGET_IMAGE_FILE" \
  "$TARGET_IMAGES_ROOT/$TARGET_IMAGE_FILE"
img_sha="$(sha256sum "$IMG" | awk '{print $1}')"
log "image sha256: $img_sha"
touch "$STAMP"
log "chapter10-image done: $IMG -> $TARGET_IMAGES_ROOT/$TARGET_IMAGE_FILE"
