#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Five-ISA LFS 13.1-systemd extended ecosystem smoke test (target guest).
#
# Boots a temporary copy of the target rootfs image with a guest script as init
# and verifies the extended LFS 13.1-systemd ecosystem packages, libffi C API &
# closure trampolines, Perl 5.44.0, Python 3.14.7 (_ctypes + packaging stack),
# autotools, and standard /etc files across all five architectures.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

KERNEL="${KERNEL:-$LFS/$TARGET_KERNEL_BOOT_IMAGE}"
if [[ -z "${IMAGE:-}" ]]; then
  if [[ -f "$TARGET_IMAGES_ROOT/$TARGET_IMAGE_FILE" ]]; then
    IMAGE="$TARGET_IMAGES_ROOT/$TARGET_IMAGE_FILE"
  else
    IMAGE="$LFS_BUILD/chapter10-image/$TARGET_IMAGE_FILE"
  fi
fi
QEMU_SYSTEM_BIN="${QEMU_SYSTEM_BIN:-$QEMU_SYSTEM}"
QEMU_BIN="$QEMU_SYSTEM_BIN"
LOG="${LFS_ECOSYSTEM_LOG:-$LFS_LOGS_DIR/test-lfs-ecosystem.log}"
CLEAN="${LFS_ECOSYSTEM_CLEAN_LOG:-$LFS_LOGS_DIR/test-lfs-ecosystem.clean.log}"
TIMEOUT="${LFS_ECOSYSTEM_TIMEOUT:-300}"

PASS=0
FAIL=0
ok()  { printf '  PASS [%s] %s\n' "$TARGET_NAME" "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL [%s] %s\n' "$TARGET_NAME" "$*"; FAIL=$((FAIL + 1)); }

[[ -x "$QEMU_BIN" ]] || { printf 'SKIP: qemu-system missing: %s\n' "$QEMU_BIN"; exit 0; }
[[ -f "$KERNEL" ]] || { printf 'SKIP: kernel missing: %s\n' "$KERNEL"; exit 0; }
[[ -f "$IMAGE" ]] || { printf 'SKIP: image missing: %s\n' "$IMAGE"; exit 0; }
command -v debugfs >/dev/null || { printf 'SKIP: debugfs missing\n'; exit 0; }

qemu_test_lock
mkdir -p "$LFS_LOGS_DIR"
rm -f "$LOG" "$CLEAN"
: >"$LOG"
WORK="$(mktemp -d --tmpdir="$TMP_ROOT" "lfs-ecosystem-${TARGET_NAME}.XXXXXX")"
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
mount -t tmpfs tmpfs /tmp 2>/dev/null
echo BC_RESULT=$(echo 2+2 | /usr/bin/bc)
echo BISON_VERSION=$(/usr/bin/bison --version | head -1)
echo FLEX_VERSION=$(/usr/bin/flex --version)
echo BZIP2_VERSION_START
/usr/bin/bzip2 --version 2>&1
echo BZIP2_VERSION_END
echo "multiisa lfs" > /tmp/eco.in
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
echo EU_READELF_VERSION=$(/usr/bin/eu-readelf --version | head -1)
echo GETTEXT_VERSION=$(/usr/bin/gettext --version | head -1)
echo MSGFMT_VERSION=$(/usr/bin/msgfmt --version | head -1)
echo NINJA_VERSION=$(/usr/bin/ninja --version)
echo LIBFFI_LIB=$(test -f /usr/lib/libffi.so && echo yes || echo no)
cat > /tmp/ffi_test.c <<'EOF'
#include <ffi.h>
#include <stdio.h>
static long add2(long a, long b) { return a + b; }
struct S { long a, b; };
static struct S swapadd(int x, struct S s, long y) {
    struct S r = { x + s.a, s.b + y };
    return r;
}
static void cb(ffi_cif *cif, void *ret, void **args, void *u) {
    (void)cif; (void)u;
    *(long *)ret = *(long *)args[0] * 10 + *(long *)args[1];
}
int main(void) {
    ffi_cif cif;
    ffi_type *args[2] = { &ffi_type_sint64, &ffi_type_sint64 };
    void *vals[2];
    long a = 20, b = 22, r = 0;
    vals[0] = &a; vals[1] = &b;
    if (ffi_prep_cif(&cif, FFI_DEFAULT_ABI, 2, &ffi_type_sint64, args) != FFI_OK)
        return 1;
    ffi_call(&cif, FFI_FN(add2), &r, vals);
    if (r != 42)
        return 2;
    ffi_type *se[3] = { &ffi_type_sint64, &ffi_type_sint64, NULL };
    ffi_type st = { 0, 0, FFI_TYPE_STRUCT, se };
    ffi_type *sargs[3] = { &ffi_type_sint32, &st, &ffi_type_sint64 };
    int x = 5; long y = 10;
    struct S s = { 7, 8 }, sr = { 0, 0 };
    vals[0] = &x; vals[1] = &s; vals[2] = &y;
    if (ffi_prep_cif(&cif, FFI_DEFAULT_ABI, 3, &st, sargs) != FFI_OK)
        return 3;
    ffi_call(&cif, FFI_FN(swapadd), &sr, vals);
    if (sr.a != 12 || sr.b != 18)
        return 4;
    ffi_cif cc;
    ffi_type *cargs[2] = { &ffi_type_sint64, &ffi_type_sint64 };
    if (ffi_prep_cif(&cc, FFI_DEFAULT_ABI, 2, &ffi_type_sint64, cargs) != FFI_OK)
        return 5;
    ffi_closure *cl; void *code;
    cl = ffi_closure_alloc(sizeof(ffi_closure), &code);
    if (!cl)
        return 6;
    if (ffi_prep_closure_loc(cl, &cc, cb, NULL, code) != FFI_OK)
        return 7;
    long (*fn)(long, long) = (long (*)(long, long))code;
    if (fn(3, 4) != 34)
        return 8;
    ffi_closure_free(cl);
    printf("FFI_RESULT=ok\n");
    return 0;
}
EOF
/usr/bin/gcc -O1 /tmp/ffi_test.c -o /tmp/ffi_test -lffi
echo FFI_COMPILE_RC=$?
/tmp/ffi_test
echo FFI_RUN_RC=$?
echo READLINE_LIB=$(test -f /usr/lib/libreadline.so && echo yes || echo no)
echo LIBELF_LIB=$(test -f /usr/lib/libelf.so && echo yes || echo no)
echo LIBDW_LIB=$(test -f /usr/lib/libdw.so && echo yes || echo no)
echo LIBPIPELINE_LIB=$(test -f /usr/lib/libpipeline.so && echo yes || echo no)
echo PERL_VERSION=$(/usr/bin/perl -e 'print $^V' 2>&1)
echo PYTHON_VERSION=$(/usr/bin/python3.14 --version 2>&1)
echo AUTOCONF_VERSION=$(/usr/bin/autoconf --version | head -1)
echo AUTOMAKE_VERSION=$(/usr/bin/automake --version | head -1)
echo LIBTOOL_VERSION=$(/usr/bin/libtool --version | head -1)
echo MESON_VERSION=$(/usr/bin/meson --version)
/usr/bin/python3.14 -c 'import importlib.metadata as m, ctypes, jinja2, markupsafe, packaging, wheel, setuptools, flit_core; print("PY_PACKAGING="+m.version("packaging")); print("PY_WHEEL="+m.version("wheel")); print("PY_SETUPTOOLS="+m.version("setuptools")); print("PY_FLIT="+m.version("flit_core")); print("PY_JINJA="+jinja2.Template("{{x}}").render(x=42)); print("PY_MARKUPSAFE="+str(markupsafe.escape("<x>"))); print("PY_CTYPES="+str(ctypes.CDLL("libc.so.6").strlen(b"linx")))' 2>&1
echo IANA_PROTO=$(grep -c "^icmp[[:space:]]" /etc/protocols)
echo IANA_SERVICE=$(grep -c "^http[[:space:]]" /etc/services)
echo TZDATA_UTC=$(test -f /usr/share/zoneinfo/UTC && echo yes || echo no)
echo LOCALTIME=$(readlink /etc/localtime)
echo LFS_RELEASE=$(cat /etc/lfs-release)
echo SHELLS_BASH=$(grep -c "^/bin/bash$" /etc/shells)
echo PROFILE_FILE=$(test -f /etc/profile && echo yes || echo no)
echo OS_RELEASE_ID=$(awk -F= '/^ID=/{gsub(/"/, "", $2); print $2}' /usr/lib/os-release)
echo ECOSYSTEM_DONE
/usr/sbin/poweroff -f
EOS
chmod 0755 "$WORK/eco.sh"

IMG="$WORK/$TARGET_IMAGE_FILE"
cp --sparse=always "$IMAGE" "$IMG"
debugfs -w -R "mkdir /ecotest" "$IMG" >/dev/null 2>&1 || true
debugfs -w -R "write $WORK/eco.sh /ecotest/eco.sh" "$IMG" >/dev/null 2>&1 ||
  { printf 'FAIL: cannot inject ecosystem script\n'; exit 1; }
debugfs -w -R "set_inode_field /ecotest/eco.sh mode 0100755" "$IMG" >/dev/null 2>&1 || true

case "$TARGET_KERNEL_ARCH" in
  linx)
    QEMU_ARCH_ARGS=(-machine virt -bios none
      -device virtio-blk-device,drive=vd0
      -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/usr/bin/bash -- /ecotest/eco.sh') ;;
  x86)
    QEMU_ARCH_ARGS=(-machine pc
      -device virtio-blk-pci,drive=vd0
      -append 'loglevel=2 console=ttyS0 panic=-1 root=/dev/vda rw init=/usr/bin/bash -- /ecotest/eco.sh') ;;
  arm64)
    QEMU_ARCH_ARGS=(-machine virt -cpu max
      -device virtio-blk-device,drive=vd0
      -append 'loglevel=2 console=ttyAMA0 panic=-1 root=/dev/vda rw init=/usr/bin/bash -- /ecotest/eco.sh') ;;
  riscv)
    QEMU_ARCH_ARGS=(-machine virt -bios default
      -device virtio-blk-device,drive=vd0
      -append 'loglevel=2 console=ttyS0 panic=-1 root=/dev/vda rw init=/usr/bin/bash -- /ecotest/eco.sh') ;;
  loongarch)
    QEMU_ARCH_ARGS=(-machine virt
      -device virtio-blk-pci,drive=vd0
      -append 'loglevel=2 console=ttyS0 panic=-1 root=/dev/vda rw init=/usr/bin/bash -- /ecotest/eco.sh') ;;
  *) printf 'SKIP: unsupported kernel arch: %s\n' "$TARGET_KERNEL_ARCH"; exit 0 ;;
esac

boot_attempt=1
boot_max=$(( ${QEMU_BOOT_RETRIES:-2} + 1 ))
boot_delay="${QEMU_BOOT_RETRY_DELAY:-2}"
qemu_rc=0
while :; do
  : >"$LOG"
  set +e
  timeout --signal=TERM --kill-after=5s "$TIMEOUT" \
    "$QEMU_BIN" -display none -serial "file:$LOG" -monitor none -m 512M -smp 1 -no-reboot \
      -kernel "$KERNEL" \
      -drive if=none,id=vd0,file="$IMG",format=raw,snapshot=on \
      "${QEMU_ARCH_ARGS[@]}" </dev/null >/dev/null 2>&1
  qemu_rc=$?
  set -e
  if grep -aq 'ECOSYSTEM_DONE' "$LOG" && (( qemu_rc == 0 )); then
    break
  fi
  if (( boot_attempt >= boot_max )); then
    break
  fi
  sleep "$boot_delay"
  boot_attempt=$((boot_attempt + 1))
done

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
check_eq "bzip2 roundtrip" '^BZIP2_ROUNDTRIP=multiisa lfs$'
check_eq "zstd roundtrip" '^ZSTD_ROUNDTRIP=multiisa lfs$'
check_eq "lz4 roundtrip" '^LZ4_ROUNDTRIP=multiisa lfs$'
check_eq "less version" '^LESS_VERSION=less 704'
check_eq "pkgconf version" '^PKGCONF_VERSION=3\.0\.5$'
check_eq "pkg-config symlink" '^PKGCONFIG_VERSION=3\.0\.5$'
check_eq "sqlite query" '^SQLITE_RESULT=42$'
check_eq "gdbm version" '^GDBM_VERSION=.*1\.26'
check_eq "e2fsck version" '^E2FSCK_VERSION=.*1\.47\.4'
check_eq "mke2fs version" '^MKFS_VERSION=.*1\.47\.4'
check_eq "eu-readelf version" '^EU_READELF_VERSION=.*0\.195'
check_eq "gettext version" '^GETTEXT_VERSION=.*1\.0'
check_eq "msgfmt version" '^MSGFMT_VERSION=.*1\.0'
check_eq "ninja version" '^NINJA_VERSION=1\.13\.2$'
check_eq "libffi shared lib" '^LIBFFI_LIB=yes$'
check_eq "libffi C compile" '^FFI_COMPILE_RC=0$'
check_eq "libffi call & closure" '^FFI_RESULT=ok$'
check_eq "libffi run rc" '^FFI_RUN_RC=0$'
check_eq "readline library" '^READLINE_LIB=yes$'
check_eq "libelf library" '^LIBELF_LIB=yes$'
check_eq "libdw library" '^LIBDW_LIB=yes$'
check_eq "libpipeline library" '^LIBPIPELINE_LIB=yes$'
check_eq "perl 5.44.0" '^PERL_VERSION=v5\.44\.0$'
check_eq "python 3.14.7" '^PYTHON_VERSION=Python 3\.14\.7$'
check_eq "autoconf 2.73" '^AUTOCONF_VERSION=.*2\.73'
check_eq "automake 1.18.1" '^AUTOMAKE_VERSION=.*1\.18\.1'
check_eq "libtool 2.6.2" '^LIBTOOL_VERSION=.*2\.6\.2'
check_eq "meson 1.12.0" '^MESON_VERSION=1\.12\.0$'
check_eq "python packaging" '^PY_PACKAGING=26\.3$'
check_eq "python wheel" '^PY_WHEEL=0\.48\.0$'
check_eq "python setuptools" '^PY_SETUPTOOLS=84\.0\.0$'
check_eq "python flit_core" '^PY_FLIT=4\.0\.2$'
check_eq "python jinja2" '^PY_JINJA=42$'
check_eq "python markupsafe" '^PY_MARKUPSAFE=&lt;x&gt;$'
check_eq "python ctypes FFI" '^PY_CTYPES=4$'
check_eq "iana-etc protocols" '^IANA_PROTO=[1-9]'
check_eq "iana-etc services" '^IANA_SERVICE=[1-9]'
check_eq "tzdata UTC" '^TZDATA_UTC=yes$'
check_eq "localtime link" '^LOCALTIME=/usr/share/zoneinfo/UTC$'
check_eq "lfs-release" '^LFS_RELEASE=13\.1-systemd$'
check_eq "etc/shells" '^SHELLS_BASH=1$'
check_eq "etc/profile" '^PROFILE_FILE=yes$'
check_eq "usr/lib/os-release" "^OS_RELEASE_ID=${TARGET_OS_ID}$"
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
