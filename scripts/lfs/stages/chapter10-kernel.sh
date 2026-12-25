#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 10.x: kernel build (multi-target).
#
# linx64: linux-6.18.8-linx + linx_lfs_defconfig + clang/lld (INTC graduated,
#   DWARF4 debug vmlinux, linx_pc_watch proof initrd smoke).
# Mainstream (x86_64/aarch64/riscv64/loongarch64): linux-7.1.8 extracted from
#   the read-only 13.1 pool, <arch> defconfig + systemd/virtio/ext4 options,
#   build bzImage/Image, boot smoke with a tiny static init cpio.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter10-kernel.done"
if [[ -f "$STAMP" && "${CI_FORCE_STAGE:-0}" != "1" ]]; then
  log "already done: $STAMP"
  exit 0
fi
if [[ "${CI_FORCE_STAGE:-0}" == "1" ]]; then
  log "CI_FORCE_STAGE=1: re-running chapter10-kernel (overwrite vmlinux)"
fi

KERNEL_ROOT="${KERNEL_ROOT:-$TARGET_KERNEL_ROOT}"
lfs_ensure_kernel_source "$KERNEL_ROOT"
case "$KERNEL_ROOT" in
  "$LINX_ISA"/*|"$BASELINE"/*)
    die "refusing to patch read-only vendor kernel: $KERNEL_ROOT" ;;
esac
require_dir "$KERNEL_ROOT"
require_file "$QEMU_SYSTEM"

if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  require_file "$KERNEL_ROOT/include/linux/linx_vuart.h"
  require_file "$LLVM_BIN/clang"
  require_file "$PROOF_INITRD"

  # vendor/llvm/bin/clang is built with 0002-linx-mc-asm-info-dwarf-debug.patch
  # and natively emits DWARF4 .debug_info sections without binary patching.
  KERNEL_LLVM_BIN="${KERNEL_LLVM_BIN:-$LLVM_BIN}"
  require_file "$KERNEL_LLVM_BIN/clang"

  if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
    log "MANUAL_DEV=1: using hand-maintained kernel source (skip patches)"
  else
  for kernel_patch in "$TARGET_PATCH_DIR"/kernel/*.patch; do
    [[ -e "$kernel_patch" ]] || continue
    if patch -Np1 --dry-run -d "$KERNEL_ROOT" <"$kernel_patch" >/dev/null 2>&1; then
      log "applying $(basename "$kernel_patch")"
      patch -Np1 -d "$KERNEL_ROOT" <"$kernel_patch"
    elif patch -R -Np1 --dry-run -d "$KERNEL_ROOT" <"$kernel_patch" >/dev/null 2>&1; then
      log "already applied: $(basename "$kernel_patch")"
    else
      die "kernel patch does not apply: $kernel_patch"
    fi
  done
  fi

  BUILD="${KERNEL_BUILD:-$LFS_BUILD/kernel-lfs}"
  rm -rf "$BUILD"
  mkdir -p "$BUILD"

  MAKE_KERNEL=(make -C "$KERNEL_ROOT" O="$BUILD" ARCH=linx
    "LLVM=$KERNEL_LLVM_BIN/"
    "CC=$KERNEL_LLVM_BIN/clang --target=linx64-unknown-linux-gnu -fintegrated-as"
    "HOSTCC=cc" "HOSTCXX=c++")

  log "configure linx_lfs_defconfig (O=$BUILD)"
  "${MAKE_KERNEL[@]}" linx_lfs_defconfig

  for opt in LINX_INTC_DRIVER SERIAL_EARLYCON CGROUPS MEMCG CGROUP_SCHED \
             CGROUP_PIDS CGROUP_FREEZER CGROUP_DEVICE CGROUP_CPUACCT \
             BLK_CGROUP BPF_SYSCALL CGROUP_BPF EPOLL SIGNALFD TIMERFD EVENTFD \
             AIO INOTIFY_USER FANOTIFY SYSVIPC POSIX_MQUEUE PID_NS USER_NS \
             IPC_NS SECCOMP SECCOMP_FILTER EXT4_FS EXT4_FS_POSIX_ACL \
             UNIX98_PTYS BLK_DEV_LOOP VIRTIO_NET DEBUG_INFO_DWARF4; do
    grep -q "^CONFIG_${opt}=y$" "$BUILD/.config" ||
      die "linx_lfs_defconfig: CONFIG_${opt} is not enabled"
  done
  if grep -q '^CONFIG_LINX_INTC=y$' "$BUILD/.config"; then
    die "linx_lfs_defconfig: CONFIG_LINX_INTC must stay disabled (INTC graduation)"
  fi
  log "config ok: CONFIG_LINX_INTC=n, INTC driver + earlycon + systemd options on"

  log "build vmlinux (clang/lld, jobs=$JOBS)"
  "${MAKE_KERNEL[@]}" "KALLSYMS_EXTRA_PASS=128" -j"$JOBS" vmlinux

  require_file "$BUILD/vmlinux"
  if grep -q '^#define CONFIG_LINX_INTC 1' "$BUILD/include/generated/autoconf.h" 2>/dev/null; then
    die "CONFIG_LINX_INTC is still enabled in the built kernel"
  fi
  if ! readelf -S "$BUILD/vmlinux" 2>/dev/null | grep -q '\.debug_info'; then
    die "vmlinux has no .debug_info section (CONFIG_DEBUG_INFO_DWARF4)"
  fi
  log "vmlinux size: $(stat -c '%s' "$BUILD/vmlinux") bytes (with DWARF4 debug info)"

  log "boot smoke test (QEMU system + proof initrd)"
  qemu_test_lock
  BOOT_LOG="$LFS_LOGS_DIR/chapter10-kernel-boot.log"
  : >"$BOOT_LOG"
  set +e
  env \
    "LINX_DEBUG_PC_WATCH=0x10000,0x10002" \
    "LINX_DEBUG_PC_WATCH_HIT_LIMIT=1" \
    "LINX_DEBUG_PC_WATCH_PRINT=1" \
    timeout --signal=TERM --kill-after=5s 60s \
    "$QEMU_SYSTEM" \
      -nographic -monitor none -machine virt -m 512M -smp 1 \
      -kernel "$BUILD/vmlinux" \
      -initrd "$PROOF_INITRD" \
      -append "lpj=1000000 loglevel=7 console=ttyS0 earlycon panic=-1" \
      -bios none \
      >"$BOOT_LOG" 2>&1
  boot_rc=$?
  set -e
  log "qemu exit=$boot_rc (124 = timeout expected: proof /init exits 5 and panic=-1 keeps QEMU alive)"

  if grep -Eq 'Unable to handle kernel paging request|Oops|Kernel panic - not syncing: Attempted to kill init' "$BOOT_LOG" &&
     ! grep -Fq 'linx_pc_watch: pc=0x10000' "$BOOT_LOG"; then
    tail -n 40 "$BOOT_LOG" >&2
    die "kernel failed before userspace; see $BOOT_LOG"
  fi
  if grep -Eq 'Unable to handle kernel paging request|Oops' "$BOOT_LOG"; then
    tail -n 40 "$BOOT_LOG" >&2
    die "kernel oops during boot; see $BOOT_LOG"
  fi
  grep -Fq 'linx_pc_watch: pc=0x10000' "$BOOT_LOG" ||
    { tail -n 40 "$BOOT_LOG" >&2; die "did not reach userspace pc=0x10000"; }
  grep -Fq 'linx_pc_watch: pc=0x10002' "$BOOT_LOG" ||
    { tail -n 40 "$BOOT_LOG" >&2; die "did not reach userspace pc=0x10002"; }
  if grep -q 'sysctl table check failed' "$BOOT_LOG"; then
    tail -n 40 "$BOOT_LOG" >&2
    die "sysctl table check failed during boot"
  fi

  log "install vmlinux into $LFS/boot and $TARGET_OUT_ROOT/kernel"
  mkdir -p "$LFS/boot" "$TARGET_OUT_ROOT/kernel"
  cp "$BUILD/vmlinux" "$LFS/boot/vmlinux-6.18.8-linx"
  cp "$BUILD/System.map" "$LFS/boot/System.map-6.18.8-linx"
  cp "$BUILD/.config" "$LFS/boot/config-6.18.8-linx"
  cp "$BUILD/vmlinux" "$TARGET_OUT_ROOT/kernel/vmlinux"
  cp "$BUILD/System.map" "$TARGET_OUT_ROOT/kernel/System.map"
  cp "$BUILD/.config" "$TARGET_OUT_ROOT/kernel/config"

  require_file "$LFS/boot/vmlinux-6.18.8-linx"
  touch "$STAMP"
  log "kernel ok: $LFS/boot/vmlinux-6.18.8-linx (INTC graduated, linx_lfs_defconfig)"
  exit 0
fi

# --- Mainstream target: linux-7.1.8 stable kernel --------------------------
BUILD="${KERNEL_BUILD:-$LFS_BUILD/kernel-$TARGET_KERNEL_VERSION}"
rm -rf "$BUILD"
mkdir -p "$BUILD"
MAKE_KERNEL=(make -C "$KERNEL_ROOT" O="$BUILD" ARCH="$TARGET_KERNEL_ARCH"
  "HOSTCC=cc" "HOSTCXX=c++")
if [[ "$TARGET_KERNEL_ARCH" != x86 ]]; then
  require_exec "$LFS_TOOLS/bin/$LFS_TGT-gcc"
  MAKE_KERNEL+=("CROSS_COMPILE=$LFS_TOOLS/bin/$LFS_TGT-")
fi

log "configure $TARGET_KERNEL_CONFIG (ARCH=$TARGET_KERNEL_ARCH, O=$BUILD)"
"${MAKE_KERNEL[@]}" "$TARGET_KERNEL_CONFIG"

KCONFIG="$KERNEL_ROOT/scripts/config"
require_exec "$KCONFIG"
# systemd + rootfs + virtio + console options shared by mainstream QEMU boots.
for opt in \
  DEVTMPFS DEVTMPFS_MOUNT BINFMT_MISC TMPFS TMPFS_POSIX_ACL PROC_FS SYSFS \
  BLK_DEV_INITRD EXT4_FS EXT4_FS_POSIX_ACL BLK_DEV_LOOP \
  CGROUPS CGROUP_SCHED CGROUP_PIDS CGROUP_FREEZER CGROUP_DEVICE CGROUP_CPUACCT \
  MEMCG BLK_CGROUP BPF_SYSCALL CGROUP_BPF \
  NAMESPACES PID_NS UTS_NS IPC_NS NET_NS USER_NS \
  EPOLL SIGNALFD TIMERFD EVENTFD AIO INOTIFY_USER FANOTIFY \
  SYSVIPC POSIX_MQUEUE SECCOMP SECCOMP_FILTER FHANDLE UNIX98_PTYS \
  NET UNIX INET PACKET \
  VIRTIO VIRTIO_PCI VIRTIO_MMIO VIRTIO_BLK VIRTIO_NET \
  SERIAL_EARLYCON; do
  "$KCONFIG" --file "$BUILD/.config" --enable "$opt"
done
case "$TARGET_KERNEL_ARCH" in
  x86)
    for opt in SERIAL_8250 SERIAL_8250_CONSOLE ACPI EFI EFI_STUB; do
      "$KCONFIG" --file "$BUILD/.config" --enable "$opt"
    done ;;
  arm64)
    for opt in SERIAL_AMBA_PL011 SERIAL_AMBA_PL011_CONSOLE ARM_PSCI_FW PCI PCI_HOST_GENERIC EFI EFI_STUB; do
      "$KCONFIG" --file "$BUILD/.config" --enable "$opt"
    done ;;
  riscv)
    for opt in SERIAL_8250 SERIAL_8250_CONSOLE RISCV_SBI EFI EFI_STUB; do
      "$KCONFIG" --file "$BUILD/.config" --enable "$opt"
    done ;;
  loongarch)
    for opt in SERIAL_8250 SERIAL_8250_CONSOLE EFI EFI_STUB EFI_ZBOOT; do
      "$KCONFIG" --file "$BUILD/.config" --enable "$opt"
    done ;;
  *) die "unsupported kernel arch: $TARGET_KERNEL_ARCH" ;;
esac
"${MAKE_KERNEL[@]}" olddefconfig

for opt in DEVTMPFS DEVTMPFS_MOUNT TMPFS EXT4_FS CGROUPS INOTIFY_USER EPOLL \
           SIGNALFD TIMERFD EVENTFD AIO UNIX98_PTYS FHANDLE VIRTIO_BLK VIRTIO_NET; do
  grep -q "^CONFIG_${opt}=y$" "$BUILD/.config" ||
    die "$TARGET_KERNEL_CONFIG: CONFIG_${opt} is not enabled"
done
case "$TARGET_KERNEL_ARCH" in
  x86)       grep -q '^CONFIG_SERIAL_8250_CONSOLE=y$' "$BUILD/.config" || die "x86 serial console missing" ;;
  arm64)     grep -q '^CONFIG_SERIAL_AMBA_PL011_CONSOLE=y$' "$BUILD/.config" || die "arm64 PL011 console missing" ;;
  riscv)     grep -q '^CONFIG_SERIAL_8250_CONSOLE=y$' "$BUILD/.config" || die "riscv serial console missing" ;;
  loongarch) grep -q '^CONFIG_SERIAL_8250_CONSOLE=y$' "$BUILD/.config" || die "loongarch serial console missing" ;;
esac
for opt in EFI EFI_STUB; do
  grep -q "^CONFIG_${opt}=y$" "$BUILD/.config" ||
    die "$TARGET_KERNEL_CONFIG: CONFIG_${opt} is not enabled (needed for UEFI+GRUB L4)"
done
log "config ok: systemd/virtio/ext4/console/EFI-stub options enabled"

log "build $TARGET_KERNEL_ARTIFACT (jobs=$JOBS)"
"${MAKE_KERNEL[@]}" -j"$JOBS" "$TARGET_KERNEL_ARTIFACT"

case "$TARGET_KERNEL_ARCH" in
  x86)       ARTIFACT="$BUILD/arch/x86/boot/bzImage" ;;
  arm64)     ARTIFACT="$BUILD/arch/arm64/boot/Image" ;;
  riscv)     ARTIFACT="$BUILD/arch/riscv/boot/Image" ;;
  loongarch) ARTIFACT="$BUILD/arch/loongarch/boot/vmlinux.elf" ;;
  *) die "unsupported kernel arch: $TARGET_KERNEL_ARCH" ;;
esac
require_file "$ARTIFACT"
log "$TARGET_KERNEL_ARTIFACT size: $(stat -c '%s' "$ARTIFACT") bytes"

# LoongArch UEFI+GRUB needs the EFI-stub PE image (vmlinux.efi), not the raw
# stripped ELF (vmlinux.elf) used for direct QEMU -kernel boots.
EFI_ARTIFACT=""
if [[ "$TARGET_KERNEL_ARCH" == loongarch ]]; then
  log "build loongarch EFI-stub artifact (vmlinux.efi)"
  "${MAKE_KERNEL[@]}" -j"$JOBS" vmlinux.efi
  EFI_ARTIFACT="$BUILD/arch/loongarch/boot/vmlinux.efi"
  require_file "$EFI_ARTIFACT"
  log "loongarch EFI artifact size: $(stat -c '%s' "$EFI_ARTIFACT") bytes"
fi

# Boot smoke: minimal initramfs with a static init from the chapter05
# toolchain; verifies kernel + console + initramfs userspace execution.
SMOKE="$TMP_ROOT/kernel-smoke-$TARGET_NAME"
rm -rf "$SMOKE"
mkdir -p "$SMOKE/root"
cat >"$SMOKE/init.c" <<'CEOF'
#include <unistd.h>
#include <sys/reboot.h>
int main(void)
{
  const char msg[] = "KERNEL_BOOT_USERSPACE_OK\n";
  write(1, msg, sizeof(msg) - 1);
  sync();
  reboot(RB_POWER_OFF);
  for (;;)
    pause();
}
CEOF
"$LFS_TOOLS/bin/$LFS_TGT-gcc" -static "$SMOKE/init.c" -o "$SMOKE/root/init"
(cd "$SMOKE/root" && printf 'init\n' | cpio -o -H newc --quiet) >"$SMOKE/initrd.cpio"
require_file "$SMOKE/initrd.cpio"

QEMU_ROM_ARGS=()
if [[ -d "$BASELINE/qemu/share/qemu" ]]; then
  QEMU_ROM_ARGS=(-L "$BASELINE/qemu/share/qemu")
fi

case "$TARGET_KERNEL_ARCH" in
  x86)
    QEMU_ARGS=("${QEMU_ROM_ARGS[@]}" -machine pc -m 512M -smp 1 -nographic -monitor none -no-reboot
      -kernel "$ARTIFACT" -initrd "$SMOKE/initrd.cpio"
      -append "console=ttyS0 panic=-1 rdinit=/init") ;;
  arm64)
    QEMU_ARGS=("${QEMU_ROM_ARGS[@]}" -machine virt -cpu max -m 512M -smp 1 -nographic -monitor none -no-reboot
      -kernel "$ARTIFACT" -initrd "$SMOKE/initrd.cpio"
      -append "console=ttyAMA0 panic=-1 rdinit=/init") ;;
  riscv)
    QEMU_ARGS=("${QEMU_ROM_ARGS[@]}" -machine virt -m 512M -smp 1 -nographic -monitor none -no-reboot
      -bios default
      -kernel "$ARTIFACT" -initrd "$SMOKE/initrd.cpio"
      -append "console=ttyS0 panic=-1 rdinit=/init") ;;
  loongarch)
    QEMU_ARGS=("${QEMU_ROM_ARGS[@]}" -machine virt -m 512M -smp 1 -nographic -monitor none -no-reboot
      -kernel "$ARTIFACT" -initrd "$SMOKE/initrd.cpio"
      -append "console=ttyS0 panic=-1 rdinit=/init") ;;
esac

BOOT_LOG="$LFS_LOGS_DIR/chapter10-kernel-boot.log"
: >"$BOOT_LOG"
qemu_test_lock
log "boot smoke test (static initramfs, log=$BOOT_LOG)"
"$QEMU_SYSTEM" "${QEMU_ARGS[@]}" >"$BOOT_LOG" 2>&1 &
qpid=$!
boot_ok=0
for _ in $(seq 1 60); do
  if grep -Fq 'KERNEL_BOOT_USERSPACE_OK' "$BOOT_LOG" 2>/dev/null; then
    boot_ok=1
    break
  fi
  kill -0 "$qpid" 2>/dev/null || break
  sleep 1
done
if (( boot_ok )); then sleep 1; fi
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true
if (( boot_ok == 0 )); then
  tail -n 60 "$BOOT_LOG" >&2
  die "kernel boot smoke failed: userspace marker not reached (see $BOOT_LOG)"
fi
if grep -Eq 'Oops|Unable to handle kernel|Kernel panic - not syncing: VFS' "$BOOT_LOG"; then
  tail -n 60 "$BOOT_LOG" >&2
  die "kernel error during boot smoke (see $BOOT_LOG)"
fi
log "boot smoke ok: reached userspace init and powered off"

log "install $TARGET_KERNEL_ARTIFACT into $LFS/boot and $TARGET_OUT_ROOT/kernel"
mkdir -p "$LFS/boot" "$TARGET_OUT_ROOT/kernel"
cp "$ARTIFACT" "$LFS/$TARGET_KERNEL_BOOT_IMAGE"
cp "$BUILD/System.map" "$LFS/boot/System.map-$TARGET_KERNEL_VERSION"
cp "$BUILD/.config" "$LFS/boot/config-$TARGET_KERNEL_VERSION"
cp "$ARTIFACT" "$TARGET_OUT_ROOT/kernel/$TARGET_KERNEL_ARTIFACT"
cp "$BUILD/System.map" "$TARGET_OUT_ROOT/kernel/System.map"
cp "$BUILD/.config" "$TARGET_OUT_ROOT/kernel/config"
if [[ -n "$EFI_ARTIFACT" ]]; then
  cp "$EFI_ARTIFACT" "$LFS/boot/vmlinux-$TARGET_KERNEL_VERSION.efi"
  cp "$EFI_ARTIFACT" "$TARGET_OUT_ROOT/kernel/vmlinux.efi"
fi

require_file "$LFS/$TARGET_KERNEL_BOOT_IMAGE"
touch "$STAMP"
log "kernel ok: $LFS/$TARGET_KERNEL_BOOT_IMAGE ($TARGET_KERNEL_CONFIG)"
