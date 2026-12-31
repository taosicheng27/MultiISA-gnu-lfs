#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 11.x (L4): linx64 independent disk boot.
#
# Disk layout (raw, MBR):
#   LBA 2048 ..               partition 1 (type 0xea): raw stripped kernel ELF
#   (1 MiB aligned) ..        partition 2 (type 0x83): ext4 root filesystem
#
# Linx virt has no UEFI/BIOS firmware and no GRUB port; the patched QEMU
# virt machine provides a built-in disk boot ROM used when -kernel is not
# supplied: it reads MBR partition 1 from block backend "vd0", loads the ELF
# kernel into RAM, and passes the -append cmdline/FDT as usual.  This stage
# verifies the firmware-chain limitation and boots the disk with no -kernel,
# logging in over serial and confirming root is mounted from /dev/vda2.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

# Mainstream targets use UEFI+GRUB (riscv64: OpenSBI+UEFI+GRUB); linx64 keeps
# the QEMU virt built-in MBR disk boot ROM path below.
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" != 1 ]]; then
  exec bash "$(dirname "${BASH_SOURCE[0]}")/chapter11-diskboot-uefi.sh"
fi

STAMP="$LFS_STAMPS/chapter11-diskboot.done"
if [[ -f "$STAMP" && "${CI_FORCE_STAGE:-0}" != "1" ]]; then
  log "already done: $STAMP"
  exit 0
fi
if [[ "${CI_FORCE_STAGE:-0}" == "1" ]]; then
  log "CI_FORCE_STAGE=1: re-running chapter11-diskboot (overwrite evidence)"
fi

[[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]] ||
  die "chapter11-diskboot is the linx64 L4 path (target=$TARGET_NAME)"
require_file "$LFS_STAMPS/chapter10-kernel.done"
require_file "$LFS_STAMPS/chapter10-image.done"
require_file "$LFS/$TARGET_KERNEL_BOOT_IMAGE"
require_file "$LFS_BUILD/chapter10-image/lfs-linx.img"
QEMU_BIN="${QEMU_SYSTEM_BIN:-$QEMU_SYSTEM}"
require_exec "$QEMU_BIN"
for tool in mke2fs debugfs e2fsck python3 sha256sum dd truncate cp; do
  command -v "$tool" >/dev/null || die "host tool not found: $tool"
done
qemu_test_lock

DISK_DIR="$LFS_BUILD/chapter11-diskboot"
DISK="$DISK_DIR/lfs-linx-disk.img"
ROOTFS_IMG="$LFS_BUILD/chapter10-image/lfs-linx.img"
ROOT_WORK="$DISK_DIR/rootfs-disk.img"
FSTAB_TMP="$DISK_DIR/fstab"
BOOT_LOG="$LFS_LOGS_DIR/chapter11-diskboot-boot.log"
CLEAN_LOG="$LFS_LOGS_DIR/chapter11-diskboot-boot.clean.log"
FW_LOG="$LFS_LOGS_DIR/chapter11-diskboot-firmware.log"
FIFO="$TMP_ROOT/chapter11-diskboot.fifo"
BOOT_PART_MB="${BOOT_PART_MB:-64}"
BOOT_START=2048
BOOT_TIMEOUT="${BOOT_TIMEOUT:-300}"

rm -rf "$DISK_DIR"
mkdir -p "$DISK_DIR" "$LFS_LOGS_DIR"

# --- 0. firmware-chain probe (no Linx BIOS/UEFI firmware) ------------------
log "probing QEMU linx firmware availability"
{
  printf 'QEMU: %s\n' "${QEMU_BIN#"$WORKSPACE"/}"
  printf 'firmware probe (no -kernel, no disk, -bios default):\n'
  probe_out="$(timeout 5s "$QEMU_BIN" -machine virt -bios default \
    -display none -monitor none -serial stdio 2>&1 || true)"
  printf '%s\n' "$probe_out"
  printf '=> linx virt has no built-in BIOS/UEFI firmware or GRUB port;\n'
  printf '   L4 uses the virt machine built-in MBR disk boot ROM (partition 1 ELF kernel).\n'
} >"$FW_LOG"
grep -q 'missing -kernel.*no boot disk' "$FW_LOG" ||
  { cat "$FW_LOG" >&2; die "unexpected linx firmware probe result (see $FW_LOG)"; }
log "firmware probe: no Linx UEFI/BIOS/GRUB; using virt disk boot ROM"

# --- 1. prepare stripped kernel ELF and rootfs copy with /dev/vda2 fstab ----
KERNEL="$DISK_DIR/vmlinux-$TARGET_KERNEL_VERSION"
cp "$LFS/$TARGET_KERNEL_BOOT_IMAGE" "$KERNEL"
"$LFS_TOOLS/bin/$LFS_TGT-strip" --strip-debug "$KERNEL"
[[ "$(stat -c '%s' "$KERNEL")" -le $((BOOT_PART_MB * 1024 * 1024)) ]] ||
  die "kernel ELF ($(stat -c '%s' "$KERNEL") bytes) exceeds ${BOOT_PART_MB}M boot partition"
log "disk kernel ELF: $KERNEL ($(stat -c '%s' "$KERNEL") bytes)"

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
e2fsck -fn "$ROOT_WORK" >/dev/null 2>&1 || { e2fsck -fn "$ROOT_WORK" >&2; die "rootfs copy fsck failed"; }
debugfs -R "cat /etc/fstab" "$ROOT_WORK" 2>/dev/null | grep -q '^/dev/vda2 / ext4' ||
  die "rootfs copy /etc/fstab not updated to /dev/vda2"

# --- 2. build MBR disk image (p1 kernel ELF, p2 ext4 root) -----------------
BOOT_SECTORS=$((BOOT_PART_MB * 1024 * 1024 / 512))
ROOT_START=$((BOOT_START + BOOT_SECTORS))   # 1 MiB aligned
ROOT_BYTES="$(stat -c '%s' "$ROOT_WORK")"
ROOT_SECTORS=$((ROOT_BYTES / 512))
TOTAL_BYTES=$(( (ROOT_START + ROOT_SECTORS) * 512 ))

log "building disk image: boot=${BOOT_PART_MB}M@LBA$BOOT_START root=$((ROOT_BYTES/1024/1024))M@LBA$ROOT_START"
rm -f "$DISK"
truncate -s "$TOTAL_BYTES" "$DISK"
dd if="$KERNEL" of="$DISK" bs=1M seek=$((BOOT_START / 2048)) conv=notrunc,sparse status=none
dd if="$ROOT_WORK" of="$DISK" bs=1M seek=$((ROOT_START / 2048)) conv=notrunc,sparse status=none

python3 - "$DISK" "$BOOT_START" "$BOOT_SECTORS" "$ROOT_START" "$ROOT_SECTORS" <<'PY'
import struct
import sys
disk, bstart, bsect, rstart, rsect = sys.argv[1], *map(int, sys.argv[2:])
mbr = bytearray(512)
def part(off, typ, start, count):
    mbr[off:off + 16] = struct.pack('<B3sB3sII', 0x00, b'\xfe\xff\xff', typ,
                                    b'\xfe\xff\xff', start, count)
part(446, 0xea, bstart, bsect)   # p1: raw kernel ELF
part(462, 0x83, rstart, rsect)   # p2: ext4 root
mbr[510] = 0x55
mbr[511] = 0xaa
with open(disk, 'r+b') as f:
    f.seek(0)
    f.write(mbr)
PY

# Validate partition table + ext4 magic at p2 start.
python3 - "$DISK" <<'PY'
import sys
disk = sys.argv[1]
with open(disk, 'rb') as f:
    mbr = f.read(512)
    assert mbr[510:512] == b'\x55\xaa', 'bad MBR signature'
    p1 = mbr[446:462]
    p2 = mbr[462:478]
    bstart, bsect = int.from_bytes(p1[8:12], 'little'), int.from_bytes(p1[12:16], 'little')
    rstart, rsect = int.from_bytes(p2[8:12], 'little'), int.from_bytes(p2[12:16], 'little')
    assert bstart > 0 and bsect > 0 and rstart > bstart and rsect > 0
    f.seek(bstart * 512)
    assert f.read(4) == b'\x7fELF', 'p1 is not an ELF kernel'
    f.seek(rstart * 512 + 1024 + 56)
    assert int.from_bytes(f.read(2), 'little') == 0xef53, 'p2 is not ext4'
    print(f'MBR ok: p1 raw ELF LBA={bstart}+{bsect}, p2 ext4 LBA={rstart}+{rsect}')
PY
ROOT_WORK_SHA="$(sha256sum "$ROOT_WORK" | awk '{print $1}')"
DISK_SHA="$(sha256sum "$DISK" | awk '{print $1}')"
KERNEL_SHA="$(sha256sum "$KERNEL" | awk '{print $1}')"
log "rootfs copy sha256: $ROOT_WORK_SHA"
log "disk image sha256: $DISK_SHA"

# --- 3. boot the disk with QEMU (no -kernel) + serial login checks ---------
cleanup() {
  exec 9>&- 2>/dev/null || true
  [[ -n "${QPID:-}" ]] && kill "$QPID" 2>/dev/null || true
  rm -f "$FIFO"
}
trap cleanup EXIT
QPID=""

disk_boot_abort() {
  local msg="$1"
  tail -n 60 "$BOOT_LOG" >&2 2>/dev/null || true
  log "diskboot attempt failed: $msg" >&2
  exec 9>&- 2>/dev/null || true
  if [[ -n "${QPID:-}" ]]; then
    kill "$QPID" 2>/dev/null || true
    wait "$QPID" 2>/dev/null || true
    QPID=""
  fi
  return 1
}

run_diskboot_boot() {
  rm -f "$FIFO" "$BOOT_LOG" "$CLEAN_LOG"
  mkfifo "$FIFO"
  set +e
  timeout --signal=TERM --kill-after=5s "$BOOT_TIMEOUT" \
    "$QEMU_BIN" -display none -serial stdio -monitor none -machine virt -m 512M -smp 1 -no-reboot \
      -drive if=none,id=vd0,file="$DISK",format=raw,snapshot=on \
      -device virtio-blk-device,drive=vd0 \
      -netdev user,id=n0 -device virtio-net-device,netdev=n0 \
      -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda2 rw init=/sbin/init' \
      -bios none <"$FIFO" >"$BOOT_LOG" 2>&1 &
  QPID=$!
  set -e
  exec 9>"$FIFO"

  local prompt_seen=0
  for _ in $(seq 1 240); do
    if grep -aq 'linx login:' "$BOOT_LOG"; then
      prompt_seen=1
      break
    fi
    kill -0 "$QPID" 2>/dev/null || break
    sleep 1
  done
  (( prompt_seen )) || { disk_boot_abort "login prompt not reached"; return 1; }
  sleep 2
  printf 'root\n' >&9
  local pwd_seen=0
  for _ in $(seq 1 30); do
    if grep -aq 'Password:' "$BOOT_LOG"; then pwd_seen=1; break; fi
    sleep 1
  done
  (( pwd_seen )) || { disk_boot_abort "password prompt not reached"; return 1; }
  sleep 2
  printf 'linx\n' >&9
  local bash_seen=0
  for _ in $(seq 1 60); do
    if grep -aq 'bash-5\.3#' "$BOOT_LOG"; then bash_seen=1; break; fi
    kill -0 "$QPID" 2>/dev/null || break
    sleep 1
  done
  (( bash_seen )) || { disk_boot_abort "root login did not reach bash"; return 1; }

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
  local qemu_rc=$?
  set -e
  QPID=""

  sed -E $'s/\x1B\\[[0-9;]*[A-Za-z]//g' "$BOOT_LOG" | tr -d '\r' >"$CLEAN_LOG" 2>/dev/null || cp "$BOOT_LOG" "$CLEAN_LOG"
  grep -aq 'CMDLINE=.*root=/dev/vda2' "$CLEAN_LOG" || { disk_boot_abort "cmdline missing root=/dev/vda2"; return 1; }
  grep -aq 'ROOT_SRC=/dev/vda2' "$CLEAN_LOG" || { disk_boot_abort "findmnt root source is not /dev/vda2"; return 1; }
  grep -aq 'ROOT_FSTYPE=ext4' "$CLEAN_LOG" || { disk_boot_abort "root fstype is not ext4"; return 1; }
  grep -aq 'SYSTEM_STATE=running' "$CLEAN_LOG" || { disk_boot_abort "systemd is not running"; return 1; }
  grep -aq 'VDA2_PART=1' "$CLEAN_LOG" || { disk_boot_abort "/dev/vda2 partition not present"; return 1; }
  grep -aq 'DISKBOOT_CHECK_DONE' "$CLEAN_LOG" || { disk_boot_abort "guest check did not complete"; return 1; }
  if grep -aEq 'Oops|LINX_DIE|Unable to handle kernel|Kernel panic' "$CLEAN_LOG"; then
    disk_boot_abort "kernel error in boot log"; return 1
  fi
  (( qemu_rc == 0 )) || { disk_boot_abort "QEMU exit=$qemu_rc (want 0 after poweroff)"; return 1; }
  return 0
}

boot_max=$(( ${QEMU_BOOT_RETRIES:-2} + 1 ))
boot_delay="${QEMU_BOOT_RETRY_DELAY:-2}"
boot_attempt=1
while :; do
  log "booting L4 disk image (no -kernel; attempt $boot_attempt/$boot_max; log=$BOOT_LOG)"
  if run_diskboot_boot; then
    log "L4 disk boot passed (attempt $boot_attempt/$boot_max): root=/dev/vda2, systemd running, qemu exit=0"
    break
  fi
  if (( boot_attempt >= boot_max )); then
    die "diskboot: failed after $boot_attempt attempt(s); see $BOOT_LOG"
  fi
  log "WARN: diskboot attempt $boot_attempt/$boot_max failed; retrying in ${boot_delay}s"
  sleep "$boot_delay"
  boot_attempt=$((boot_attempt + 1))
done

# --- 4. evidence + publish link + L4.done ---------------------------------
mkdir -p "$TARGET_IMAGES_ROOT"
ln -sfn "../../../build/targets/$LFS_TARGET_NAME/lfs-build/chapter11-diskboot/lfs-linx-disk.img" \
  "$TARGET_IMAGES_ROOT/lfs-linx-disk.img"
{
  echo "target: linx64"
  echo "level: L4 (independent disk boot; QEMU virt built-in disk boot ROM)"
  echo "disk_image: ${DISK#"$WORKSPACE"/}"
  echo "disk_image_sha256: $DISK_SHA"
  echo "rootfs_image: ${ROOTFS_IMG#"$WORKSPACE"/}"
  echo "rootfs_image_sha256: $(sha256sum "$ROOTFS_IMG" | awk '{print $1}')"
  echo "disk_rootfs_copy_sha256: $ROOT_WORK_SHA"
  echo "kernel_elf: ${KERNEL#"$WORKSPACE"/}"
  echo "kernel_elf_sha256: $KERNEL_SHA"
  echo "partitions: p1=raw ELF kernel LBA=$BOOT_START sectors=$BOOT_SECTORS ; p2=ext4 root LBA=$ROOT_START sectors=$ROOT_SECTORS"
  echo "cmdline: lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda2 rw init=/sbin/init"
  echo "firmware_probe_log: ${FW_LOG#"$WORKSPACE"/}"
  echo "note: Linx virt has no UEFI/BIOS firmware or GRUB port; QEMU virt disk boot ROM loads ELF from MBR p1; no -kernel used."
  echo "boot_log: ${BOOT_LOG#"$WORKSPACE"/}"
  echo "boot_clean_log: ${CLEAN_LOG#"$WORKSPACE"/}"
  echo "verification: e2fsck rootfs OK; MBR/ext4/ELF validated; ext4 root /dev/vda2 mounted; systemd state=running; serial root login OK"
  echo "result: PASS"
} >"$TARGET_ROOT/L4.done"
touch "$STAMP"
log "L4 done: $TARGET_ROOT/L4.done; stamp=$STAMP"
