#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 11.x (L4): mainstream independent UEFI+GRUB disk boot (100% pure-source).
#
# Disk layout (GPT):
#   p1 (ESP, FAT32, 64 MiB): /EFI/BOOT/BOOT*.EFI = GRUB 2.14 standalone EFI image
#                            (built purely from vendor/lfs13.1sd/grub-2.14.tar.xz)
#   p2 (ext4 root, 4 GiB):   rootfs copy with /etc/fstab -> /dev/vda2 and
#                            kernel installed under /boot/
#
# Boot chain (100% pure-source firmware from vendor/firmware/):
#   x86_64 / aarch64 / loongarch64 : pure-source EDK2 UEFI firmware (pflash) -> GRUB -> kernel
#   riscv64                        : pure-source OpenSBI v1.8.1 + RISC-V EDK2 UEFI (pflash) -> GRUB -> kernel
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter11-diskboot.done"
if [[ -f "$STAMP" && "${CI_FORCE_STAGE:-0}" != "1" ]]; then
  log "already done: $STAMP"
  exit 0
fi
if [[ "${CI_FORCE_STAGE:-0}" == "1" ]]; then
  log "CI_FORCE_STAGE=1: re-running chapter11-diskboot (overwrite evidence)"
fi

[[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 0 ]] ||
  die "chapter11-diskboot-uefi is for mainstream targets (target=$TARGET_NAME)"
require_file "$LFS_STAMPS/chapter10-kernel.done"
require_file "$LFS_STAMPS/chapter10-image.done"

ROOTFS_IMG="$LFS_BUILD/chapter10-image/$TARGET_IMAGE_FILE"
require_file "$ROOTFS_IMG"
require_exec "$QEMU_SYSTEM"
for tool in mke2fs debugfs e2fsck mkfs.vfat mmd mcopy sfdisk python3 \
            sha256sum dd truncate cp file; do
  command -v "$tool" >/dev/null || die "host tool not found: $tool"
done

case "$TARGET_NAME" in
  x86_64)
    GRUB_FORMAT="x86_64-efi"
    EFI_NAME="BOOTX64.EFI"
    KERNEL_IMG_SRC="$LFS/$TARGET_KERNEL_BOOT_IMAGE"
    KERNEL_NAME="$(basename "$TARGET_KERNEL_BOOT_IMAGE")"
    KERNEL_CMDLINE="root=/dev/vda2 rw console=ttyS0 earlycon loglevel=2 panic=-1 init=/sbin/init"
    QEMU_MACHINE_ARGS=(-machine q35)
    FW_CODE_FD="edk2-x86_64-code.fd"
    FW_VARS_FD="edk2-i386-vars.fd"
    FW_MARKERS=("BdsDxe" "GRUB_START")
    BOOT_SCHEME="UEFI+GRUB (pure-source EDK2 OVMF x86_64 pflash + pure-source GRUB 2.14 x86_64-efi; ESP p1 + ext4 root p2)"
    ;;
  aarch64)
    GRUB_FORMAT="arm64-efi"
    EFI_NAME="BOOTAA64.EFI"
    KERNEL_IMG_SRC="$LFS/$TARGET_KERNEL_BOOT_IMAGE"
    KERNEL_NAME="$(basename "$TARGET_KERNEL_BOOT_IMAGE")"
    KERNEL_CMDLINE="root=/dev/vda2 rw console=ttyAMA0 loglevel=2 panic=-1 init=/sbin/init"
    QEMU_MACHINE_ARGS=(-machine virt -cpu max)
    FW_CODE_FD="edk2-aarch64-code.fd"
    FW_VARS_FD="edk2-arm-vars.fd"
    FW_MARKERS=("UEFI firmware" "GRUB_START")
    BOOT_SCHEME="UEFI+GRUB (pure-source EDK2 AAVMF aarch64 pflash + pure-source GRUB 2.14 arm64-efi; ESP p1 + ext4 root p2)"
    ;;
  riscv64)
    GRUB_FORMAT="riscv64-efi"
    EFI_NAME="BOOTRISCV64.EFI"
    KERNEL_IMG_SRC="$LFS/$TARGET_KERNEL_BOOT_IMAGE"
    KERNEL_NAME="$(basename "$TARGET_KERNEL_BOOT_IMAGE")"
    KERNEL_CMDLINE="root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init"
    QEMU_MACHINE_ARGS=(-machine virt)
    FW_CODE_FD="edk2-riscv-code.fd"
    FW_VARS_FD="edk2-riscv-vars.fd"
    FW_MARKERS=("OpenSBI v" "RISC-V EDK2 firmware" "GRUB_START")
    BOOT_SCHEME="OpenSBI+UEFI+GRUB (pure-source OpenSBI v1.8.1 + RISC-V EDK2 pflash + pure-source GRUB 2.14 riscv64-efi; ESP p1 + ext4 root p2)"
    ;;
  loongarch64)
    GRUB_FORMAT="loongarch64-efi"
    EFI_NAME="BOOTLOONGARCH64.EFI"
    KERNEL_IMG_SRC="$LFS/boot/vmlinux-$TARGET_KERNEL_VERSION.efi"
    if [[ ! -f "$KERNEL_IMG_SRC" && -f "$LFS_BUILD/kernel-$TARGET_KERNEL_VERSION/arch/loongarch/boot/vmlinux.efi" ]]; then
      cp "$LFS_BUILD/kernel-$TARGET_KERNEL_VERSION/arch/loongarch/boot/vmlinux.efi" "$KERNEL_IMG_SRC"
    fi
    KERNEL_NAME="vmlinux-$TARGET_KERNEL_VERSION.efi"
    KERNEL_CMDLINE="root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init"
    QEMU_MACHINE_ARGS=(-machine virt)
    FW_CODE_FD="edk2-loongarch64-code.fd"
    FW_VARS_FD="edk2-loongarch64-vars.fd"
    FW_MARKERS=("BdsDxe" "GRUB_START")
    BOOT_SCHEME="UEFI+GRUB (pure-source EDK2 LoongArch64 pflash + pure-source GRUB 2.14 loongarch64-efi + vmlinux.efi; ESP p1 + ext4 root p2)"
    ;;
  *) die "unsupported mainstream L4 target: $TARGET_NAME" ;;
esac

require_file "$KERNEL_IMG_SRC"

# --- 0. Pure-source EDK2 UEFI firmware & GNU GRUB 2.14 EFI standalone ------
if [[ ! -f "$FIRMWARE_DIR/$FW_CODE_FD" || ! -f "$FIRMWARE_DIR/$FW_VARS_FD" ]]; then
  bash "$ROOT/scripts/build-edk2-firmware.sh" --target "$TARGET_NAME"
fi
require_file "$FIRMWARE_DIR/$FW_CODE_FD"
require_file "$FIRMWARE_DIR/$FW_VARS_FD"
if [[ "$TARGET_NAME" == riscv64 ]]; then
  require_file "$FIRMWARE_DIR/opensbi-riscv64-generic-fw_dynamic.bin"
fi

bash "$ROOT/scripts/build-grub-efi.sh" --target "$TARGET_NAME"
GRUB_PREFIX="$TARGET_HOST_BUILD_ROOT/grub-efi"
GRUB_MKSTANDALONE="$GRUB_PREFIX/bin/grub-mkstandalone"
GRUB_MODDIR="$GRUB_PREFIX/lib/grub/$GRUB_FORMAT"
require_exec "$GRUB_MKSTANDALONE"
require_dir "$GRUB_MODDIR"
GRUB_VERSION_STR="$("$GRUB_PREFIX/bin/grub-mkimage" --version)"

DISK_DIR="$LFS_BUILD/chapter11-diskboot"
DISK="$DISK_DIR/lfs-$TARGET_NAME-disk.img"
ROOT_WORK="$DISK_DIR/rootfs-disk.img"
ESP_IMG="$DISK_DIR/esp.img"
FSTAB_TMP="$DISK_DIR/fstab"
GRUB_CFG="$DISK_DIR/grub.cfg"
EFI_PATH="$DISK_DIR/$EFI_NAME"
FW_CODE="$DISK_DIR/fw-code.fd"
FW_VARS="$DISK_DIR/fw-vars.fd"
BOOT_LOG="$LFS_LOGS_DIR/chapter11-diskboot-boot.log"
CLEAN_LOG="$LFS_LOGS_DIR/chapter11-diskboot-boot.clean.log"
FW_LOG="$LFS_LOGS_DIR/chapter11-diskboot-firmware.log"
FIFO="$TMP_ROOT/chapter11-diskboot-$TARGET_NAME.fifo"
ESP_MB="${ESP_MB:-64}"
ESP_START=2048
ESP_SECTORS=$((ESP_MB * 1024 * 1024 / 512))
ROOT_START=$((ESP_START + ESP_SECTORS))
BOOT_TIMEOUT="${BOOT_TIMEOUT:-300}"

rm -rf "$DISK_DIR"
mkdir -p "$DISK_DIR" "$LFS_LOGS_DIR"

# --- 1. Stage pure-source firmware images (zeroed vars) --------------------
cp -f "$FIRMWARE_DIR/$FW_CODE_FD" "$FW_CODE"
VARS_SIZE="$(stat -c '%s' "$FIRMWARE_DIR/$FW_VARS_FD")"
truncate -s "$VARS_SIZE" "$FW_VARS"
FW_CODE_SHA="$(sha256sum "$FW_CODE" | awk '{print $1}')"
log "firmware: $FIRMWARE_DIR/$FW_CODE_FD (sha256 $FW_CODE_SHA), zeroed vars $VARS_SIZE bytes"

# --- 2. Prepare rootfs copy (/dev/vda2 fstab) + kernel under /boot ---------
log "preparing rootfs copy and kernel $KERNEL_NAME"
cp --sparse=always "$ROOTFS_IMG" "$ROOT_WORK"
cat >"$FSTAB_TMP" <<'EOF'
/dev/vda2 / ext4 defaults 0 0
proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devpts /dev/pts devpts gid=5,mode=620 0 0
tmpfs /tmp tmpfs defaults 0 0
tmpfs /run tmpfs mode=0755 0 0
EOF
debugfs -w -R "rm /etc/fstab" "$ROOT_WORK" >/dev/null 2>&1 || true
debugfs -w -R "write $FSTAB_TMP /etc/fstab" "$ROOT_WORK" >/dev/null 2>&1 ||
  die "failed to update /etc/fstab in diskboot rootfs copy"
debugfs -w -R "set_inode_field /etc/fstab mode 0100644" "$ROOT_WORK" >/dev/null 2>&1 || true
debugfs -w -R "set_inode_field /etc/fstab uid 0" "$ROOT_WORK" >/dev/null 2>&1 || true
debugfs -w -R "set_inode_field /etc/fstab gid 0" "$ROOT_WORK" >/dev/null 2>&1 || true
debugfs -R "stat /boot" "$ROOT_WORK" 2>/dev/null | grep -q 'Type: directory' ||
  die "rootfs copy has no /boot directory"
debugfs -w -R "rm /boot/$KERNEL_NAME" "$ROOT_WORK" >/dev/null 2>&1 || true
debugfs -w -R "write $KERNEL_IMG_SRC /boot/$KERNEL_NAME" "$ROOT_WORK" >/dev/null 2>&1 ||
  die "failed to write kernel into rootfs copy: /boot/$KERNEL_NAME"
debugfs -w -R "set_inode_field /boot/$KERNEL_NAME mode 0100644" "$ROOT_WORK" >/dev/null 2>&1 || true
debugfs -w -R "set_inode_field /boot/$KERNEL_NAME uid 0" "$ROOT_WORK" >/dev/null 2>&1 || true
debugfs -w -R "set_inode_field /boot/$KERNEL_NAME gid 0" "$ROOT_WORK" >/dev/null 2>&1 || true
e2fsck -fn "$ROOT_WORK" >/dev/null 2>&1 || { e2fsck -fn "$ROOT_WORK" >&2; die "rootfs copy fsck failed"; }
debugfs -R "cat /etc/fstab" "$ROOT_WORK" 2>/dev/null | grep -q '^/dev/vda2 / ext4' ||
  die "rootfs copy /etc/fstab not updated to /dev/vda2"
debugfs -R "stat /boot/$KERNEL_NAME" "$ROOT_WORK" 2>/dev/null |
  grep -q "Size: $(stat -c '%s' "$KERNEL_IMG_SRC")" ||
  die "rootfs copy kernel size mismatch: /boot/$KERNEL_NAME"

# --- 3. Build GRUB standalone EFI image with embedded boot config ----------
cat >"$GRUB_CFG" <<EOF
set timeout=0
set default=0
echo GRUB_START
search --no-floppy --file --set=root /boot/$KERNEL_NAME
echo GRUB_ROOT=\$root
linux /boot/$KERNEL_NAME $KERNEL_CMDLINE
echo GRUB_LINUX_OK
boot
EOF
GRUB_MODULES="part_gpt part_msdos fat ext2 normal linux boot search search_fs_file search_fs_uuid search_label echo serial terminal test configfile"
PATH="$GRUB_PREFIX/bin:$PATH" "$GRUB_MKSTANDALONE" \
  -O "$GRUB_FORMAT" -d "$GRUB_MODDIR" \
  --modules="$GRUB_MODULES" --locales="" --fonts="" --themes="" \
  -o "$EFI_PATH" "boot/grub/grub.cfg=$GRUB_CFG"
require_file "$EFI_PATH"
file "$EFI_PATH" | grep -q 'PE32+ executable.*EFI' ||
  die "GRUB output is not an EFI application: $EFI_PATH"
log "GRUB standalone: $EFI_PATH ($(stat -c '%s' "$EFI_PATH") bytes, $GRUB_VERSION_STR, $GRUB_FORMAT)"

# --- 4. Build GPT disk image: p1 ESP FAT32, p2 ext4 root -------------------
truncate -s "${ESP_MB}M" "$ESP_IMG"
mkfs.vfat -F 32 -n LFSESP "$ESP_IMG" >/dev/null
mmd -i "$ESP_IMG" ::/EFI ::/EFI/BOOT
mcopy -i "$ESP_IMG" "$EFI_PATH" "::/EFI/BOOT/$EFI_NAME"
if [[ "$TARGET_NAME" == loongarch64 ]]; then
  mcopy -i "$ESP_IMG" "$EFI_PATH" "::/EFI/BOOT/BOOTLOONG64.EFI"
fi

ROOT_SECTORS=$(( $(stat -c '%s' "$ROOT_WORK") / 512 ))
TOTAL_SECTORS=$(( ROOT_START + ROOT_SECTORS + 4096 ))
log "building GPT disk: ESP=${ESP_MB}M@LBA$ESP_START root=$((ROOT_SECTORS/2048))M@LBA$ROOT_START"
rm -f "$DISK"
truncate -s $((TOTAL_SECTORS * 512)) "$DISK"
printf 'label: gpt\nlabel-id: 11111111-2222-3333-4444-555555555555\nstart=%s, size=%s, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, uuid=22222222-3333-4444-5555-666666666666, name="EFI System"\nstart=%s, size=%s, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, uuid=33333333-4444-5555-6666-777777777777, name="LFS root"\n' \
  "$ESP_START" "$ESP_SECTORS" "$ROOT_START" "$ROOT_SECTORS" | sfdisk -q "$DISK"
dd if="$ESP_IMG" of="$DISK" bs=1M seek=$((ESP_START / 2048)) conv=notrunc status=none
dd if="$ROOT_WORK" of="$DISK" bs=1M seek=$((ROOT_START / 2048)) conv=notrunc,sparse status=none

python3 - "$DISK" "$ESP_START" "$ROOT_START" <<'PY'
import sys
disk, esp_start, root_start = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
with open(disk, 'rb') as f:
    mbr = f.read(512)
    assert mbr[446 + 4] == 0xee, 'protective MBR missing'
    f.seek(512)
    assert f.read(8) == b'EFI PART', 'GPT header missing'
    f.seek(esp_start * 512 + 82)
    assert f.read(8) == b'FAT32   ', 'p1 is not FAT32 ESP'
    f.seek(root_start * 512 + 1024 + 56)
    assert int.from_bytes(f.read(2), 'little') == 0xef53, 'p2 is not ext4'
print(f'GPT ok: p1 FAT32 ESP LBA={esp_start}, p2 ext4 root LBA={root_start}')
PY

ROOT_WORK_SHA="$(sha256sum "$ROOT_WORK" | awk '{print $1}')"
DISK_SHA="$(sha256sum "$DISK" | awk '{print $1}')"
KERNEL_SHA="$(sha256sum "$KERNEL_IMG_SRC" | awk '{print $1}')"
ROOTFS_IMG_SHA="$(sha256sum "$ROOTFS_IMG" | awk '{print $1}')"
EFI_SHA="$(sha256sum "$EFI_PATH" | awk '{print $1}')"
log "rootfs copy sha256: $ROOT_WORK_SHA"
log "kernel sha256: $KERNEL_SHA"
log "disk image sha256: $DISK_SHA"

# --- 5. Boot via firmware -> GRUB -> kernel -> systemd login checks --------
qemu_test_lock
log "booting L4 UEFI+GRUB disk image (no -kernel; log=$BOOT_LOG)"
rm -f "$FIFO" "$BOOT_LOG" "$CLEAN_LOG"
mkfifo "$FIFO"
QPID=""
cleanup() {
  exec 9>&- 2>/dev/null || true
  [[ -n "$QPID" ]] && kill "$QPID" 2>/dev/null || true
  rm -f "$FIFO"
}
trap cleanup EXIT

QEMU_ROM_ARGS=()
if [[ -d "$BASELINE/qemu/share/qemu" ]]; then
  QEMU_ROM_ARGS=(-L "$BASELINE/qemu/share/qemu")
fi

set +e
timeout --signal=TERM --kill-after=5s "$BOOT_TIMEOUT" \
  "$QEMU_SYSTEM" "${QEMU_ROM_ARGS[@]}" "${QEMU_MACHINE_ARGS[@]}" -m 512M -smp 1 -no-reboot \
    -display none -serial stdio -monitor none \
    -drive if=pflash,format=raw,readonly=on,file="$FW_CODE" \
    -drive if=pflash,format=raw,file="$FW_VARS" \
    -drive if=none,id=vd0,file="$DISK",format=raw,snapshot=on \
    -device virtio-blk-pci,drive=vd0 \
    -netdev user,id=n0 -device virtio-net-pci,netdev=n0 \
    <"$FIFO" >"$BOOT_LOG" 2>&1 &
QPID=$!
set -e
exec 9>"$FIFO"

prompt_seen=0
for _ in $(seq 1 240); do
  if grep -aq 'login:' "$BOOT_LOG"; then
    prompt_seen=1
    break
  fi
  if grep -aq 'grub>' "$BOOT_LOG"; then
    break
  fi
  kill -0 "$QPID" 2>/dev/null || break
  sleep 1
done
(( prompt_seen )) || { tail -n 80 "$BOOT_LOG" >&2; die "diskboot: login prompt not reached"; }
sleep 2
printf 'root\n' >&9
pwd_seen=0
for _ in $(seq 1 30); do
  if grep -aq 'Password:' "$BOOT_LOG"; then pwd_seen=1; break; fi
  sleep 1
done
(( pwd_seen )) || { tail -n 80 "$BOOT_LOG" >&2; die "diskboot: password prompt not reached"; }
sleep 2
printf 'linx\n' >&9
bash_seen=0
for _ in $(seq 1 60); do
  if grep -aq 'bash-5\.3#' "$BOOT_LOG"; then bash_seen=1; break; fi
  kill -0 "$QPID" 2>/dev/null || break
  sleep 1
done
(( bash_seen )) || { tail -n 80 "$BOOT_LOG" >&2; die "diskboot: root login did not reach bash"; }
sleep 2

{
  printf 'echo CMDLINE=$(cat /proc/cmdline)\n'
  printf 'echo ROOT_SRC=$(findmnt -n -o SOURCE /)\n'
  printf 'echo ROOT_FSTYPE=$(findmnt -n -o FSTYPE /)\n'
  printf 'echo SYSTEM_STATE=$(/usr/bin/systemctl is-system-running)\n'
  printf 'echo VDA2_PART=$(cat /proc/partitions | grep -w vda2 | wc -l)\n'
  printf 'echo DISKBOOT_CHECK_DONE\n'
} >&9
for _ in $(seq 1 45); do
  grep -aq 'DISKBOOT_CHECK_DONE' "$BOOT_LOG" && break
  kill -0 "$QPID" 2>/dev/null || break
  sleep 1
done
printf '/usr/bin/systemctl poweroff\n' >&9 2>/dev/null || true
sleep 1
exec 9>&-
set +e
wait "$QPID" 2>/dev/null
qemu_rc=$?
set -e
QPID=""

sed -E $'s/\x1B\\[[0-9;]*[A-Za-z]//g' "$BOOT_LOG" | tr -d '\r' >"$CLEAN_LOG" 2>/dev/null || cp "$BOOT_LOG" "$CLEAN_LOG"

for pat in "${FW_MARKERS[@]}"; do
  grep -aqE "$pat" "$CLEAN_LOG" ||
    { tail -n 80 "$CLEAN_LOG" >&2; die "diskboot: firmware/GRUB marker missing: $pat"; }
done
grep -aq 'GRUB_ROOT=hd0,gpt2' "$CLEAN_LOG" ||
  { tail -n 80 "$CLEAN_LOG" >&2; die "diskboot: GRUB did not locate root partition"; }
grep -aq 'GRUB_LINUX_OK' "$CLEAN_LOG" ||
  { tail -n 80 "$CLEAN_LOG" >&2; die "diskboot: GRUB did not load kernel"; }
grep -aq 'CMDLINE=.*root=/dev/vda2' "$CLEAN_LOG" ||
  { tail -n 40 "$CLEAN_LOG" >&2; die "diskboot: cmdline missing root=/dev/vda2"; }
grep -aq 'ROOT_SRC=/dev/vda2' "$CLEAN_LOG" ||
  { tail -n 40 "$CLEAN_LOG" >&2; die "diskboot: findmnt root source is not /dev/vda2"; }
grep -aq 'ROOT_FSTYPE=ext4' "$CLEAN_LOG" ||
  { tail -n 40 "$CLEAN_LOG" >&2; die "diskboot: root fstype is not ext4"; }
grep -aq 'SYSTEM_STATE=running' "$CLEAN_LOG" ||
  { tail -n 40 "$CLEAN_LOG" >&2; die "diskboot: systemd is not running"; }
grep -aq 'VDA2_PART=1' "$CLEAN_LOG" ||
  { tail -n 40 "$CLEAN_LOG" >&2; die "diskboot: /dev/vda2 partition not present"; }
grep -aq 'DISKBOOT_CHECK_DONE' "$CLEAN_LOG" ||
  { tail -n 40 "$CLEAN_LOG" >&2; die "diskboot: guest check did not complete"; }
if grep -aEq 'Oops|LINX_DIE|Unable to handle kernel|Kernel panic' "$CLEAN_LOG"; then
  tail -n 40 "$CLEAN_LOG" >&2
  die "diskboot: kernel error in boot log"
fi
(( qemu_rc == 0 )) || die "diskboot: QEMU exit=$qemu_rc (want 0 after poweroff)"
log "L4 UEFI+GRUB disk boot passed: firmware/GRUB markers ok, root=/dev/vda2, systemd running, qemu exit=0"

# --- 6. Firmware-chain evidence + L4.done + publish link -------------------
{
  printf 'QEMU: %s\n' "${QEMU_SYSTEM#"$WORKSPACE"/}"
  printf 'machine: %s\n' "${QEMU_MACHINE_ARGS[*]}"
  printf 'boot_scheme: %s\n' "$BOOT_SCHEME"
  printf 'firmware_code: %s (copied to %s, sha256 %s)\n' "${FIRMWARE_DIR#"$WORKSPACE"/}/$FW_CODE_FD" "${FW_CODE#"$WORKSPACE"/}" "$FW_CODE_SHA"
  printf 'firmware_vars: zeroed %s bytes (template %s)\n' "$VARS_SIZE" "${FIRMWARE_DIR#"$WORKSPACE"/}/$FW_VARS_FD"
  printf 'grub: %s\n' "$GRUB_VERSION_STR"
  printf 'grub_format: %s\n' "$GRUB_FORMAT"
  printf 'efi_boot_file: /EFI/BOOT/%s\n' "$EFI_NAME"
  printf 'firmware_chain_markers:\n'
  grep -aE 'OpenSBI v|UEFI firmware|RISC-V EDK2 firmware|BdsDxe|UEFI Misc Device|GRUB_START|GRUB_ROOT|GRUB_LINUX_OK' "$CLEAN_LOG" | head -40 || true
} >"$FW_LOG"

mkdir -p "$TARGET_IMAGES_ROOT"
ln -sfn "../../../build/targets/$LFS_TARGET_NAME/lfs-build/chapter11-diskboot/lfs-$TARGET_NAME-disk.img" \
  "$TARGET_IMAGES_ROOT/lfs-$TARGET_NAME-disk.img"
{
  echo "target: $TARGET_NAME"
  echo "level: L4 (independent pure-source UEFI+GRUB disk boot)"
  echo "boot_scheme: $BOOT_SCHEME"
  echo "disk_image: ${DISK#"$WORKSPACE"/}"
  echo "disk_image_sha256: $DISK_SHA"
  echo "rootfs_image: ${ROOTFS_IMG#"$WORKSPACE"/}"
  echo "rootfs_image_sha256: $ROOTFS_IMG_SHA"
  echo "disk_rootfs_copy_sha256: $ROOT_WORK_SHA"
  echo "kernel: ${KERNEL_IMG_SRC#"$WORKSPACE"/}"
  echo "kernel_sha256: $KERNEL_SHA"
  echo "grub: $GRUB_VERSION_STR ($GRUB_FORMAT)"
  echo "grub_efi: ${EFI_PATH#"$WORKSPACE"/}"
  echo "grub_efi_sha256: $EFI_SHA"
  echo "firmware_code: ${FIRMWARE_DIR#"$WORKSPACE"/}/$FW_CODE_FD"
  echo "firmware_code_sha256: $FW_CODE_SHA"
  echo "firmware_vars: zeroed $VARS_SIZE bytes (template ${FIRMWARE_DIR#"$WORKSPACE"/}/$FW_VARS_FD)"
  echo "partitions: p1=FAT32 ESP LBA=$ESP_START sectors=$ESP_SECTORS ; p2=ext4 root LBA=$ROOT_START sectors=$ROOT_SECTORS"
  echo "cmdline: $KERNEL_CMDLINE"
  echo "firmware_probe_log: ${FW_LOG#"$WORKSPACE"/}"
  echo "boot_log: ${BOOT_LOG#"$WORKSPACE"/}"
  echo "boot_clean_log: ${CLEAN_LOG#"$WORKSPACE"/}"
  echo "verification: GPT/FAT32/ext4 validated; firmware+GRUB markers present; ext4 root /dev/vda2 mounted; systemd state=running; serial root login OK; qemu exit=0"
  echo "result: PASS"
} >"$TARGET_ROOT/L4.done"
touch "$STAMP"
log "L4 done: $TARGET_ROOT/L4.done; stamp=$STAMP"
