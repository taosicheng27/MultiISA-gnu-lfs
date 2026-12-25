#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 7.x: chroot environment preparation and validation (multi-target).
#
# Prepares the minimal chroot skeleton in $LFS (standard top-level dirs,
# /bin -> usr/bin, minimal /etc files, removes stale gcc specs) and validates
# it inside a private user/mount/pid namespace (or sudo):
#   - bash inside the chroot
#   - compile (gcc --sysroot=/) and run a dynamic hello
#   - ldd on the dynamic binary
# Non-native targets register binfmt_misc (TARGET_ELF_MACHINE magic) to the
# static qemu-user binary; x86_64 runs its target binaries natively.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAMP="$LFS_STAMPS/chapter07-chroot.done"
if [[ -f "$STAMP" ]]; then
  log "already done: $STAMP"
  exit 0
fi

QEMU_STATIC="${QEMU_STATIC_BIN:-$TARGET_QEMU_USER_STATIC}"
if [[ "$QEMU_STATIC" != */* ]]; then
  q_resolved="$(command -v "$QEMU_STATIC" 2>/dev/null || true)"
  [[ -n "$q_resolved" ]] && QEMU_STATIC="$q_resolved"
fi
if [[ ! -x "$QEMU_STATIC" && -x "$QEMU_USER" ]]; then
  QEMU_STATIC="$QEMU_USER"
fi
BINFMT_DIR=/proc/sys/fs/binfmt_misc
NAME="$TARGET_NAME"
NATIVE=0
if [[ "$TARGET_ARCH_LABEL" == "$(uname -m)" ]]; then
  NATIVE=1
fi
HOSTNAME_SHORT="${TARGET_OS_ID%-lfs}"
HOSTNAME_SHORT="${HOSTNAME_SHORT//_/-}"

require_file "$LFS_STAMPS/chapter06-gcc-pass2.done"
require_file "$LFS_STAMPS/chapter06-bash.done"
if (( NATIVE == 0 )); then
  require_exec "$QEMU_STATIC"
fi
require_exec "$LFS/usr/bin/bash"
require_exec "$LFS/usr/bin/ldd"
require_file "$LFS$TARGET_DYNAMIC_LOADER_PATH"
require_file "$LFS$TARGET_LIBC_SO_PATH"

# --- 1. rootfs skeleton (idempotent) -------------------------------------
log "preparing chroot skeleton in $LFS"
mkdir -p "$LFS/dev" "$LFS/proc" "$LFS/sys" "$LFS/run" "$LFS/tmp" \
         "$LFS/root" "$LFS/var/tmp" "$LFS/etc"
chmod 1777 "$LFS/tmp" "$LFS/var/tmp"

# /bin is traditionally a symlink to usr/bin (merged-/usr); bash/ldd scripts
# use the #!/bin/bash shebang.
if [[ -e "$LFS/bin" && ! -L "$LFS/bin" ]]; then
  rmdir "$LFS/bin" 2>/dev/null ||
    die "$LFS/bin exists and is not an empty directory"
fi
ln -sfn usr/bin "$LFS/bin"

# Minimal /etc files; only create when missing (do not overwrite local edits).
write_if_missing() {
  local path="$1"
  if [[ ! -e "$path" ]]; then
    cat >"$path"
    log "created $path"
  fi
}

write_if_missing "$LFS/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/bash
EOF
write_if_missing "$LFS/etc/group" <<'EOF'
root:x:0:
EOF
write_if_missing "$LFS/etc/hostname" <<EOF
$HOSTNAME_SHORT
EOF
write_if_missing "$LFS/etc/hosts" <<EOF
127.0.0.1 localhost $HOSTNAME_SHORT
::1       localhost
EOF
write_if_missing "$LFS/etc/os-release" <<EOF
NAME="$TARGET_OS_NAME"
ID=$TARGET_OS_ID
VERSION_ID="13.1-systemd"
PRETTY_NAME="$TARGET_OS_NAME 13.1-systemd ($TARGET_ARCH_LABEL)"
EOF

# Leftover hand-made specs files (e.g. a self_spec + --sysroot=/ experiment
# that drops -lgcc_eh) break static linking; remove them, but keep the managed
# specs written by chapter08-system (recognisable by its *libgcc section).
for gccdir in "$LFS"/usr/lib/gcc "$LFS"/usr/lib64/gcc; do
  for specs in "$gccdir/$LFS_TGT"/*/specs; do
    [[ -e "$specs" ]] || continue
    if grep -q '^\*libgcc:' "$specs"; then
      log "keeping managed specs: $specs"
      continue
    fi
    rm -f "$specs"
    log "removed stale specs: $specs"
  done
done

# --- 2. validate inside a private user/mount/pid namespace ---------------
if [[ "${CHAPTER07_IN_NS:-0}" != 1 ]]; then
  if (( EUID == 0 )); then
    export CHAPTER07_IN_NS=1
    exec unshare -m -p -f "$0" "$@"
  elif unshare -Ur -m -p -f true 2>/dev/null; then
    export CHAPTER07_IN_NS=1
    export CHAPTER07_IN_USERNS=1
    exec unshare -Ur -m -p -f "$0" "$@"
  elif sudo -n true 2>/dev/null; then
    exec sudo -E "$0" "$@"
  else
    die "need unprivileged user namespaces or sudo for chroot validation"
  fi
fi

REGISTERED=0
cleanup() {
  if (( REGISTERED )) && [[ -e "$BINFMT_DIR/$NAME" ]]; then
    echo -1 >"$BINFMT_DIR/$NAME" 2>/dev/null || true
  fi
  rm -f "$LFS/tmp/ch07-hello" "$LFS/tmp/ch07-hello.c"
}
trap cleanup EXIT

# Register the target ELF machine -> qemu-user in a private binfmt_misc
# instance (user namespace) or the system one (root/sudo).  The kernel decodes
# the \xNN escapes itself, so the entry must be written verbatim (%s, not %b).
# Native targets (x86_64) execute their binaries directly, so skip binfmt.
if (( NATIVE == 0 )); then
  elf_m="$((TARGET_ELF_MACHINE))"
  m_lo="$(printf '%02x' $((elf_m & 0xff)))"
  m_hi="$(printf '%02x' $(((elf_m >> 8) & 0xff)))"
  MAGIC="\\x7fELF\\x02\\x01\\x01\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x02\\x00\\x${m_lo}\\x${m_hi}"
  MASK='\xff\xff\xff\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\xfe\xff\xff\xff'
  if [[ "${CHAPTER07_IN_USERNS:-0}" == 1 ]]; then
    mkdir -p "$BINFMT_DIR"
    mount -t binfmt_misc binfmt_misc "$BINFMT_DIR" ||
      die "failed to mount private binfmt_misc"
  fi
  require_dir "$BINFMT_DIR"
  if [[ -e "$BINFMT_DIR/$NAME" ]]; then
    echo -1 >"$BINFMT_DIR/$NAME" 2>/dev/null || true
  fi
  printf '%s\n' ":${NAME}:M::${MAGIC}:${MASK}:${QEMU_STATIC}:F" \
    >"$BINFMT_DIR/register"
  REGISTERED=1
  require_file "$BINFMT_DIR/$NAME"
  log "registered binfmt_misc $NAME (machine=$TARGET_ELF_MACHINE) in private namespace"
else
  log "native target $TARGET_ARCH_LABEL: skipping binfmt_misc registration"
fi

# Mount proc/dev for the chroot; mounts live only in this namespace.
mount --rbind /dev "$LFS/dev" 2>/dev/null || true
mount -t proc proc "$LFS/proc" 2>/dev/null || true
mount -t sysfs sysfs "$LFS/sys" 2>/dev/null || true

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

CHROOT_ENV=(/usr/bin/env -i PATH=/usr/bin:/bin HOME=/root TMPDIR=/tmp)

run_chroot() {
  local out rc
  set +e
  out="$(timeout 30 chroot "$LFS" "$@" 2>&1)"
  rc=$?
  set -e
  LAST_OUT="$out"
  LAST_RC="$rc"
}

# 1. bash inside the chroot
run_chroot /usr/bin/bash -c 'echo chroot-bash-ok'
if (( LAST_RC == 0 )) && [[ "$LAST_OUT" == "chroot-bash-ok" ]]; then
  ok "chroot /usr/bin/bash (rc=0)"
else
  bad "chroot bash: rc=$LAST_RC out='$LAST_OUT'"
fi

# 2. compile a dynamic hello inside the chroot (gcc is configured with the
#    host sysroot path, so pass --sysroot=/ inside the chroot)
cat >"$LFS/tmp/ch07-hello.c" <<'CEOF'
#include <stdio.h>
int main(void)
{
  printf("hello chroot\n");
  return 7;
}
CEOF
if run_chroot "${CHROOT_ENV[@]}" /usr/bin/gcc --sysroot=/ -fPIE -pie \
    /tmp/ch07-hello.c -o /tmp/ch07-hello; then
  if [[ -x "$LFS/tmp/ch07-hello" ]]; then
    ok "chroot gcc dynamic compile"
  else
    bad "chroot gcc did not produce /tmp/ch07-hello"
  fi
else
  bad "chroot gcc compile: rc=$LAST_RC out='$LAST_OUT'"
fi

# 3. run the dynamic binary (return code 7)
if [[ -x "$LFS/tmp/ch07-hello" ]]; then
  run_chroot /tmp/ch07-hello
  if (( LAST_RC == 7 )) && [[ "$LAST_OUT" == "hello chroot" ]]; then
    ok "chroot dynamic hello (rc=7, output)"
  else
    bad "chroot dynamic hello: rc=$LAST_RC out='$LAST_OUT'"
  fi

  # 4. ldd against the chroot's dynamic loader
  run_chroot /usr/bin/ldd /tmp/ch07-hello
  if (( LAST_RC == 0 )) &&
     [[ "$LAST_OUT" == *"libc.so.6 => $TARGET_LIBC_SO_PATH"* ]]; then
    ok "chroot ldd (libc.so.6 => $TARGET_LIBC_SO_PATH)"
  else
    bad "chroot ldd: rc=$LAST_RC out='$LAST_OUT'"
  fi
else
  bad "skipped run/ldd: no dynamic binary"
fi

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))

touch "$STAMP"
log "chroot ok: $LFS"
