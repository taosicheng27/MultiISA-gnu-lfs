#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从官方 linux-7.1.8 + patches/targets/linx64/kernel-7.1.8/0001..0005-*.patch
#          与 linx_lfs_defconfig（CONFIG_LINX_INTC=n + CONFIG_DEBUG_INFO_DWARF4=y）编译并引导验证
#          LFS-Kernel（vendor/kernel/lfs-7.1.8-linx/）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "usage: 32-build-kernel-lfs.sh [--force]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

LFS_KDIR="$BASELINE/kernel/lfs-7.1.8-linx"
if (( FORCE == 0 )) && [[ -f "$LFS_KDIR/vmlinux-7.1.8-linx" && -f "$LFS_KDIR/System.map-7.1.8-linx" && -f "$LFS_KDIR/config-7.1.8-linx" ]]; then
  log "[32] reusing existing LFS-Kernel LFS kernel in $LFS_KDIR (use --force to rebuild)"
  exit 0
fi

LINUX_BASE="$BOOT_REPO/kernel/linux"
WORK_SRC="$BOOT_WORK/src/linux-lfs"
BUILD="$BOOT_WORK/build/kernel-lfs"
LOG="$BOOT_LOG_DIR/32-kernel-lfs.log"
BOOT_LOG="$BOOT_LOG_DIR/32-kernel-lfs-boot.log"

require_file "$LINUX_BASE/Makefile"
require_exec "$LLVM_BIN/clang"
require_exec "$LLVM_BIN/ld.lld"
require_exec "$QEMU_SYSTEM_BASELINE"
require_file "$PROOF_INITRD"

rm -rf "$WORK_SRC" "$BUILD"
mkdir -p "$WORK_SRC" "$BUILD" "$LFS_KDIR" "$(dirname "$KERNEL_SRC")"
tar -C "$LINUX_BASE" --exclude='.git' -cf - . | tar -C "$WORK_SRC" -xf -

if [[ ! -f "$WORK_SRC/.linx-kernel-patchset-7.1.8-linx.applied" ]]; then
  kernel_patches=()
  for kp in "$ROOT"/patches/targets/linx64/kernel-7.1.8/*.patch; do
    [[ -f "$kp" ]] && kernel_patches+=("$kp")
  done
  apply_patch_series "linux-lfs" "$WORK_SRC" "${kernel_patches[@]}"
  if [[ -d "$WORK_SRC/arch/linx" ]]; then
    find "$WORK_SRC/arch/linx" -type f \( -name '*.sh' -o -name '*.py' \) -exec chmod 0755 {} +
  fi
  if [[ -d "$WORK_SRC/tools/linxisa" ]]; then
    find "$WORK_SRC/tools/linxisa" -type f \( -name '*.sh' -o -name '*.py' \) -exec chmod 0755 {} +
  fi
  touch "$WORK_SRC/.linx-kernel-patchset-7.1.8-linx.applied"
fi

rm -rf "$KERNEL_SRC"
mkdir -p "$KERNEL_SRC"
tar -C "$WORK_SRC" -cf - . | tar -C "$KERNEL_SRC" -xf -

MAKE_K=(
  env "PATH=$LLVM_BIN:$PATH"
  KBUILD_BUILD_USER=build
  KBUILD_BUILD_HOST=linxisa
  KBUILD_BUILD_VERSION=1
  KBUILD_BUILD_TIMESTAMP="Thu Jan  1 00:00:00 UTC 2026"
  make -C "$WORK_SRC" O="$BUILD" ARCH=linx
  "LLVM=$LLVM_BIN/"
  "CC=$LLVM_BIN/clang --target=linx64-unknown-linux-gnu -fintegrated-as -ffile-prefix-map=$WORK_SRC=. -ffile-prefix-map=$BUILD=. -ffile-prefix-map=$WORKSPACE=."
  "HOSTCC=cc" "HOSTCXX=c++"
)

log "[32] configuring linx_lfs_defconfig (CONFIG_LINX_INTC=n, DWARF4=y)"
"${MAKE_K[@]}" linx_lfs_defconfig >"$LOG" 2>&1 || { tail -n 50 "$LOG" >&2; die "linx_lfs_defconfig failed; see $LOG"; }

for opt in LINX_INTC_DRIVER SERIAL_EARLYCON CGROUPS MEMCG CGROUP_SCHED \
           CGROUP_PIDS CGROUP_FREEZER CGROUP_DEVICE CGROUP_CPUACCT \
           BLK_CGROUP BPF_SYSCALL CGROUP_BPF EPOLL SIGNALFD TIMERFD EVENTFD \
           AIO INOTIFY_USER FANOTIFY SYSVIPC POSIX_MQUEUE PID_NS USER_NS \
           IPC_NS SECCOMP SECCOMP_FILTER EXT4_FS EXT4_FS_POSIX_ACL \
           UNIX98_PTYS BLK_DEV_LOOP VIRTIO_NET DEBUG_INFO_DWARF4; do
  grep -q "^CONFIG_${opt}=y$" "$BUILD/.config" || die "linx_lfs_defconfig missing CONFIG_${opt}=y"
done
if grep -q '^CONFIG_LINX_INTC=y$' "$BUILD/.config"; then
  die "linx_lfs_defconfig must keep CONFIG_LINX_INTC disabled"
fi

log "[32] building LFS-Kernel LFS vmlinux (-j$BOOTSTRAP_JOBS)"
"${MAKE_K[@]}" "KALLSYMS_EXTRA_PASS=128" -j"$BOOTSTRAP_JOBS" vmlinux \
  >>"$LOG" 2>&1 || { tail -n 80 "$LOG" >&2; die "LFS-Kernel LFS vmlinux build failed; see $LOG"; }

require_file "$BUILD/vmlinux"
require_file "$BUILD/System.map"
if ! "$LLVM_BIN/llvm-readelf" -S "$BUILD/vmlinux" 2>/dev/null | grep '\.debug_info' >/dev/null; then
  die "LFS-Kernel LFS vmlinux missing .debug_info section (check LLVM 0002 DWARF4 patch)"
fi

log "[32] running QEMU boot smoke test for LFS-Kernel LFS vmlinux"
: >"$BOOT_LOG"
set +e
env \
  "LINX_DEBUG_PC_WATCH=0x10000,0x10002" \
  "LINX_DEBUG_PC_WATCH_HIT_LIMIT=1" \
  "LINX_DEBUG_PC_WATCH_PRINT=1" \
  timeout --signal=TERM --kill-after=5s 20s \
  "$QEMU_SYSTEM_BASELINE" \
    -display none -serial stdio -monitor none -machine virt -m 512M -smp 1 \
    -kernel "$BUILD/vmlinux" \
    -initrd "$PROOF_INITRD" \
    -append "lpj=1000000 loglevel=7 console=ttyS0 earlycon panic=-1" \
    -bios none </dev/null >"$BOOT_LOG" 2>&1
set -e

if grep -Eq 'Unable to handle kernel paging request|Oops' "$BOOT_LOG"; then
  tail -n 40 "$BOOT_LOG" >&2
  die "LFS-Kernel LFS kernel oops during boot; see $BOOT_LOG"
fi
grep -Fq 'linx_pc_watch: pc=0x10000' "$BOOT_LOG" || { tail -n 40 "$BOOT_LOG" >&2; die "LFS-Kernel kernel missed pc=0x10000"; }
grep -Fq 'linx_pc_watch: pc=0x10002' "$BOOT_LOG" || { tail -n 40 "$BOOT_LOG" >&2; die "LFS-Kernel kernel missed pc=0x10002"; }

cp -f "$BUILD/vmlinux" "$LFS_KDIR/vmlinux-7.1.8-linx"
cp -f "$BUILD/System.map" "$LFS_KDIR/System.map-7.1.8-linx"
cp -f "$BUILD/.config" "$LFS_KDIR/config-7.1.8-linx"

log "[32] LFS-Kernel ready: $LFS_KDIR/vmlinux-7.1.8-linx"
