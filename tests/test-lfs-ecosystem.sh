#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS extended ecosystem smoke test (target guest).
#
# Boots a temporary copy of the rootfs image with a guest script as init and
# verifies the additional LFS 13.1-systemd ecosystem packages and standard
# /etc files:
#   bc, bison, bzip2, e2fsprogs, flex, gdbm, iana-etc, less, lz4,
#   mpdecimal, pkgconf, readline, sqlite, tzdata, zstd, /etc/lfs-release.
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
LOG="${LFS_ECOSYSTEM_LOG:-$LFS_LOGS_DIR/test-lfs-ecosystem.log}"
CLEAN="${LFS_ECOSYSTEM_CLEAN_LOG:-$LFS_LOGS_DIR/test-lfs-ecosystem.clean.log}"
TIMEOUT="${LFS_ECOSYSTEM_TIMEOUT:-100}"

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

[[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]] ||
  { printf 'SKIP: lfs ecosystem test is linx64-specific (target=%s)\n' "$TARGET_NAME"; exit 0; }
[[ -x "$QEMU_BIN" ]] || { printf 'SKIP: qemu-system-linx64 missing: %s\n' "$QEMU_BIN"; exit 0; }
[[ -f "$KERNEL" ]] || { printf 'SKIP: kernel missing: %s\n' "$KERNEL"; exit 0; }
[[ -f "$IMAGE" ]] || { printf 'SKIP: image missing: %s\n' "$IMAGE"; exit 0; }
command -v debugfs >/dev/null || { printf 'SKIP: debugfs missing\n'; exit 0; }

qemu_test_lock
mkdir -p "$LFS_LOGS_DIR"
rm -f "$LOG" "$CLEAN"
: >"$LOG"
WORK="$(mktemp -d --tmpdir="$TMP_ROOT" lfs-ecosystem.XXXXXX)"
cleanup() {
  if [[ -n "${QPID:-}" ]]; then
    kill "$QPID" 2>/dev/null || true
    wait "$QPID" 2>/dev/null || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

cat >"$WORK/eco.sh" <<'EOS'
#!/usr/bin/bash
export PATH=/usr/bin:/usr/sbin:/bin:/sbin
mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
echo BC_RESULT=$(echo 2+2 | /usr/bin/bc)
echo BISON_VERSION=$(/usr/bin/bison --version | head -1)
echo FLEX_VERSION=$(/usr/bin/flex --version)
echo BZIP2_VERSION_START
/usr/bin/bzip2 --version 2>&1
echo BZIP2_VERSION_END
echo "linx lfs" > /tmp/eco.in
/usr/bin/bzip2 -c /tmp/eco.in > /tmp/eco.bz2
/usr/bin/bzip2 -dc /tmp/eco.bz2 > /tmp/eco.bz2.out
echo BZIP2_ROUNDTRIP=$(cat /tmp/eco.bz2.out)
/usr/bin/zstd -q -c /tmp/eco.in > /tmp/eco.zst
/usr/bin/zstd -q -dc /tmp/eco.zst > /tmp/eco.zst.out
echo ZSTD_ROUNDTRIP=$(cat /tmp/eco.zst.out)
/usr/bin/lz4 -q -c /tmp/eco.in > /tmp/eco.lz4
/usr/bin/lz4 -q -dc /tmp/eco.lz4 > /tmp/eco.lz4.out
echo LZ4_ROUNDTRIP=$(cat /tmp/eco.lz4.out)
echo LESS_VERSION=$(/usr/bin/less --version | head -1)
echo PKGCONF_VERSION=$(/usr/bin/pkgconf --version)
echo PKGCONFIG_VERSION=$(/usr/bin/pkg-config --version)
echo SQLITE_RESULT=$(/usr/bin/sqlite3 :memory: "select 40+2;")
echo GDBM_VERSION=$(/usr/bin/gdbmtool --version | head -1)
echo E2FSCK_VERSION=$(/usr/sbin/e2fsck -V 2>&1 | head -1)
echo MKFS_VERSION=$(/usr/sbin/mke2fs -V 2>&1 | head -1)
echo READLINE_LIB=$(test -f /usr/lib/libreadline.so && echo yes || echo no)
echo IANA_PROTO=$(grep -c "^icmp[[:space:]]" /etc/protocols)
echo IANA_SERVICE=$(grep -c "^http[[:space:]]" /etc/services)
echo TZDATA_UTC=$(test -f /usr/share/zoneinfo/UTC && echo yes || echo no)
echo LOCALTIME=$(readlink /etc/localtime)
echo LFS_RELEASE=$(cat /etc/lfs-release)
echo SHELLS_BASH=$(grep -c "^/bin/bash$" /etc/shells)
echo PROFILE_FILE=$(test -f /etc/profile && echo yes || echo no)
echo OS_RELEASE=$(grep -c "^ID=linx-lfs$" /usr/lib/os-release)
echo ECOSYSTEM_DONE
/usr/sbin/poweroff -f
EOS
chmod 0755 "$WORK/eco.sh"

IMG="$WORK/lfs-linx.img"
cp --sparse=always "$IMAGE" "$IMG"
debugfs -w -R "mkdir /ecotest" "$IMG" >/dev/null 2>&1 || true
debugfs -w -R "write $WORK/eco.sh /ecotest/eco.sh" "$IMG" >/dev/null 2>&1 ||
  { printf 'FAIL: cannot inject ecosystem script\n'; exit 1; }
debugfs -w -R "set_inode_field /ecotest/eco.sh mode 0100755" "$IMG" >/dev/null 2>&1 || true

set +e
timeout --signal=TERM --kill-after=5s "$TIMEOUT" \
  "$QEMU_BIN" -display none -serial "file:$LOG" -monitor none \
  -machine virt -m 512M -smp 1 \
  -kernel "$KERNEL" \
  -drive if=none,id=vd0,file="$IMG",format=raw,snapshot=on \
  -device virtio-blk-device,drive=vd0 \
  -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/usr/bin/bash -- /ecotest/eco.sh' \
  -bios none </dev/null >/dev/null 2>&1
qemu_rc=$?
set -e

sed -E $'s/\x1B\\[[0-9;]*[A-Za-z]//g' "$LOG" | tr -d '\r' >"$CLEAN" 2>/dev/null || cp "$LOG" "$CLEAN"

if grep -aEq 'Oops|LINX_DIE|Unable to handle kernel|Kernel panic' "$CLEAN"; then
  bad "kernel error during ecosystem smoke"
else
  ok "no Oops/LINX_DIE/Kernel panic"
fi
check_eq() {
  local label="$1" pat="$2"
  if grep -aqE "$pat" "$CLEAN"; then
    ok "$label"
  else
    bad "$label"
    grep -a "$label" "$CLEAN" | tail -2 | sed 's/^/       /' || true
  fi
}
check_eq "bc compute" 'BC_RESULT=4$'
check_eq "bison version" 'BISON_VERSION=.*[Bb]ison.*3\.8\.2'
check_eq "flex version" '^FLEX_VERSION=flex 2\.6\.4'
check_eq "bzip2 version" 'Version 1\.0\.8'
check_eq "bzip2 roundtrip" '^BZIP2_ROUNDTRIP=linx lfs$'
check_eq "zstd roundtrip" '^ZSTD_ROUNDTRIP=linx lfs$'
check_eq "lz4 roundtrip" '^LZ4_ROUNDTRIP=linx lfs$'
check_eq "less version" '^LESS_VERSION=less 704'
check_eq "pkgconf version" '^PKGCONF_VERSION=3\.0\.5$'
check_eq "pkg-config symlink" '^PKGCONFIG_VERSION=3\.0\.5$'
check_eq "sqlite query" '^SQLITE_RESULT=42$'
check_eq "gdbm version" '^GDBM_VERSION=.*1\.26'
check_eq "e2fsck version" '^E2FSCK_VERSION=.*1\.47\.4'
check_eq "mke2fs version" '^MKFS_VERSION=.*1\.47\.4'
check_eq "readline library" '^READLINE_LIB=yes$'
check_eq "iana-etc protocols" '^IANA_PROTO=[1-9]'
check_eq "iana-etc services" '^IANA_SERVICE=[1-9]'
check_eq "tzdata UTC" '^TZDATA_UTC=yes$'
check_eq "localtime link" '^LOCALTIME=/usr/share/zoneinfo/UTC$'
check_eq "lfs-release" '^LFS_RELEASE=13\.1-systemd$'
check_eq "etc/shells" '^SHELLS_BASH=1$'
check_eq "etc/profile" '^PROFILE_FILE=yes$'
check_eq "usr/lib/os-release" '^OS_RELEASE=1$'
if grep -aq 'ECOSYSTEM_DONE' "$CLEAN"; then
  ok "guest ecosystem checks completed"
else
  bad "guest ecosystem checks did not complete"
fi
if (( qemu_rc == 0 )); then
  ok "QEMU exited 0 after poweroff"
else
  bad "QEMU exit=$qemu_rc (want 0 after poweroff)"
fi

printf '\nRESULT: %d passed, %d failed (qemu exit %s; log: %s)\n' \
  "$PASS" "$FAIL" "$qemu_rc" "$LOG"
(( FAIL == 0 ))
