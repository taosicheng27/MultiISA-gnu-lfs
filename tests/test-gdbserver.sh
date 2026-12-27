#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 目标系统 gdb/gdbserver 回归（真实 Linx guest 内核 + QEMU system）。
# 验证：镜像内置原生 gdb（disassemble、静态程序本地 break/run/bt）、
# gdbserver（ptrace 寄存器读写、软件断点、软件 single-step、线程、信号传递）
# 以及 host gdb-multiarch 远端目标描述与 backtrace。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" != 1 ]]; then
  exec bash "$ROOT/tests/test-gdbserver-mainstream.sh" "$@"
fi

GDB="${GDB:-$TARGET_OUT_ROOT/gdb/bin/gdb-multiarch}"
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
HOSTPORT="${GDB_TEST_HOSTPORT:-24610}"
GUESTPORT="${GDB_TEST_GUESTPORT:-2345}"
LOG="${GDSERVER_TEST_LOG:-$LFS_LOGS_DIR/test-gdbserver.log}"
TIMEOUT="${GDSERVER_TEST_TIMEOUT:-120}"

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

[[ -x "$QEMU_BIN" ]] || { printf 'SKIP: qemu-system-linx64 missing: %s\n' "$QEMU_BIN"; exit 0; }
[[ -f "$KERNEL" ]] || { printf 'SKIP: kernel missing: %s\n' "$KERNEL"; exit 0; }
[[ -f "$IMAGE" ]] || { printf 'SKIP: image missing: %s\n' "$IMAGE"; exit 0; }
[[ -x "$GDB" ]] || { printf 'SKIP: host gdb-multiarch missing: %s\n' "$GDB"; exit 0; }
require_exec "$GCC"
command -v debugfs >/dev/null || { printf 'SKIP: debugfs missing\n'; exit 0; }

WORK="$(mktemp -d --tmpdir="$TMP_ROOT" linx-gdbserver.XXXXXX)"
cleanup() {
  if [[ -n "${QPID:-}" ]]; then
    kill "$QPID" 2>/dev/null || true
    wait "$QPID" 2>/dev/null || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "== build target test program =="
cat >"$WORK/gdbtest.c" <<'EOC'
#include <pthread.h>
#include <signal.h>
#include <stdio.h>

volatile int g;

static void on_usr1(int sig) { (void)sig; g += 100; }
int add(int a, int b) { return a + b; }

static void *worker(void *arg)
{
  long id = (long)arg;
  g += add((int)id, 1);
  return NULL;
}

int main(void)
{
  int x = add(40, 2);
  pthread_t t;

  signal(SIGUSR1, on_usr1);
  pthread_create(&t, NULL, worker, (void *)7);
  pthread_join(t, NULL);
  raise(SIGUSR1);
  printf("RESULT=%d g=%d\n", x, g);
  return 0;
}
EOC
"$GCC" -g -O0 -pthread "$WORK/gdbtest.c" -o "$WORK/gdbtest"
require_file "$WORK/gdbtest"

echo "== inject test program into image copy (target gdb/gdbserver installed) =="
IMG="$WORK/lfs-linx.img"
cp --sparse=always "$IMAGE" "$IMG"
cat >"$WORK/run.sh" <<'EOS'
#!/usr/bin/bash
mount -t proc proc /proc
mount -t sysfs sysfs /sys
/usr/sbin/ip link set lo up
/usr/sbin/ip addr add 10.0.2.15/24 dev eth0
/usr/sbin/ip link set eth0 up
cd /gdbtest
/usr/bin/gdb --batch -nx -ex "file /gdbtest/gdbtest" -ex "disassemble add" > /gdbtest/gdb-local.log 2>&1
echo GDB_LOCAL_RC=$?
cat /gdbtest/gdb-local.log
echo GDB_LOCAL_DONE
printf 'int add(int a,int b){return a+b;}\nint main(){return add(1,2);}\n' > /tmp/t.c
/usr/bin/gcc -g -O0 /tmp/t.c -o /tmp/t
/usr/bin/gdb --batch -nx -ex "file /tmp/t" -ex "break main" -ex "run" -ex "info registers pc sp" -ex "bt" -ex "continue" > /gdbtest/gdb-local-debug.log 2>&1
echo GDB_LOCAL_DEBUG_RC=$?
cat /gdbtest/gdb-local-debug.log
echo GDB_LOCAL_DEBUG_DONE
/usr/bin/gdbserver --once --no-startup-with-shell 0.0.0.0:2345 ./gdbtest > /gdbtest/gdbserver.log 2>&1 &
GSPID=$!
sleep 2
echo GDBTEST_READY
wait $GSPID
echo GDSERVER_RC=$?
cat /gdbtest/gdbserver.log
echo GDBTEST_DONE
/usr/sbin/poweroff -f
EOS
sed -i "s/2345/$GUESTPORT/g" "$WORK/run.sh"
chmod 0755 "$WORK/run.sh"

dbg() { debugfs -w -R "$1" "$IMG" >/dev/null 2>&1; }
debugfs -R "stat /usr/bin/gdbserver" "$IMG" >/dev/null 2>&1 ||
  { printf 'FAIL: image missing /usr/bin/gdbserver (rebuild chapter10-image)\n'; exit 1; }
debugfs -R "stat /usr/bin/gdb" "$IMG" >/dev/null 2>&1 ||
  { printf 'FAIL: image missing /usr/bin/gdb (rebuild chapter10-image)\n'; exit 1; }
dbg "mkdir /gdbtest"
dbg "write $WORK/gdbtest /gdbtest/gdbtest"
dbg "write $WORK/run.sh /gdbtest/run.sh"
for f in gdbtest run.sh; do
  dbg "set_inode_field /gdbtest/$f mode 0100755"
done
debugfs -R "stat /gdbtest/gdbtest" "$IMG" >/dev/null 2>&1 ||
  { printf 'FAIL: cannot inject gdbtest into image copy\n'; exit 1; }

rm -f "$LOG"
: >"$LOG"
qemu_test_lock
set +e
timeout --signal=TERM --kill-after=5s "$TIMEOUT" \
  "$QEMU_BIN" -display none -serial "file:$LOG" -monitor none \
  -machine virt -m 512M -smp 1 \
  -kernel "$KERNEL" \
  -drive if=none,id=vd0,file="$IMG",format=raw,snapshot=on \
  -device virtio-blk-device,drive=vd0 \
  -netdev "user,id=n0,hostfwd=tcp:127.0.0.1:${HOSTPORT}-:${GUESTPORT}" \
  -device virtio-net-device,netdev=n0 \
  -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/usr/bin/bash -- /gdbtest/run.sh' \
  -bios none </dev/null >/dev/null 2>&1 &
QPID=$!
set -e

ready=0
for _ in $(seq 1 "$TIMEOUT"); do
  if grep -aq 'GDBTEST_READY' "$LOG"; then
    ready=1
    break
  fi
  kill -0 "$QPID" 2>/dev/null || break
  sleep 1
done
if (( ready )); then
  ok "guest booted and gdbserver listening"
else
  bad "guest gdbserver did not become ready"
  tail -40 "$LOG" 2>/dev/null || true
fi

if (( ready )); then
  timeout 90 "$GDB" --batch -nx \
    -ex "set pagination off" \
    -ex "set confirm off" \
    -ex "file $WORK/gdbtest" \
    -ex "target remote 127.0.0.1:$HOSTPORT" \
    -ex "break main" \
    -ex "break add" \
    -ex "break worker" \
    -ex "break on_usr1" \
    -ex "continue" \
    -ex "info registers pc a0 sp" \
    -ex "bt" \
    -ex "continue" \
    -ex "info registers a0 a1 pc" \
    -ex "bt" \
    -ex "stepi" \
    -ex "info registers pc" \
    -ex "continue" \
    -ex "info threads" \
    -ex "thread apply all bt" \
    -ex "continue" \
    -ex "info registers pc" \
    -ex "continue" \
    -ex "bt" \
    -ex "continue" \
    -ex "continue" >"$WORK/gdb.out" 2>&1 || true

  sed -n '1,200p' "$WORK/gdb.out"

  if grep -q 'Breakpoint 1, main' "$WORK/gdb.out"; then
    ok "break main"
  else
    bad "break main"
  fi
  if grep -q 'Breakpoint 2, add' "$WORK/gdb.out" &&
     grep -q '#0  add' "$WORK/gdb.out" &&
     grep -q '#1  .* in main' "$WORK/gdb.out"; then
    ok "break add + backtrace"
  else
    bad "break add/backtrace"
  fi
  if grep -qE 'a0 +0x[0-9a-f]+ +[0-9]+' "$WORK/gdb.out" &&
     grep -qE 'a1 +0x[0-9a-f]+ +[0-9]+' "$WORK/gdb.out" &&
     grep -q 'Breakpoint 2, add (a=40, b=2)' "$WORK/gdb.out"; then
    ok "register read a0/a1 across ptrace"
  else
    bad "register read a0/a1"
  fi
  if grep -q 'pc             0x10704' "$WORK/gdb.out" &&
     ! grep -q 'Cannot access memory\|Remote connection closed' "$WORK/gdb.out"; then
    ok "software single-step in target gdbserver"
  else
    bad "software single-step"
  fi
  if grep -q 'Breakpoint 3, worker' "$WORK/gdb.out" &&
     grep -q 'Thread 2' "$WORK/gdb.out" &&
     grep -q '#0.*worker' "$WORK/gdb.out"; then
    ok "thread creation breakpoint + info threads"
  else
    bad "thread support"
  fi
  if grep -q 'received signal SIGUSR1' "$WORK/gdb.out" &&
     grep -q 'Breakpoint 4, on_usr1' "$WORK/gdb.out"; then
    ok "signal delivery/stop SIGUSR1"
  else
    bad "signal support"
  fi
  if grep -q 'exited normally\|exited with code 0' "$WORK/gdb.out"; then
    ok "inferior exit reported through gdbserver"
  else
    bad "inferior exit"
  fi
fi

# Wait briefly for guest script to finish and poweroff.
for _ in $(seq 1 10); do
  grep -aq 'GDBTEST_DONE' "$LOG" && break
  kill -0 "$QPID" 2>/dev/null || break
  sleep 1
done

CLEAN="$LFS_LOGS_DIR/test-gdbserver.clean.log"
mkdir -p "$LFS_LOGS_DIR"
sed -E $'s/\x1B\\[[0-9;]*[A-Za-z]//g' "$LOG" | tr -d '\r' >"$CLEAN" 2>/dev/null || cp "$LOG" "$CLEAN"
if grep -aEq 'Oops|LINX_DIE|Unable to handle kernel|Kernel panic' "$CLEAN"; then
  bad "kernel error in gdbserver boot log"
else
  ok "no Oops/LINX_DIE/Kernel panic"
fi
if grep -aq 'GDB_LOCAL_RC=0' "$CLEAN" &&
   grep -aq 'GDB_LOCAL_DONE' "$CLEAN" &&
   grep -aq 'Dump of assembler code for function add' "$CLEAN"; then
  ok "target native gdb disassembles add in guest"
else
  bad "target native gdb in guest"
  tail -30 "$CLEAN" | sed 's/^/       /'
fi
if grep -aq 'GDB_LOCAL_DEBUG_RC=0' "$CLEAN" &&
   grep -aq 'GDB_LOCAL_DEBUG_DONE' "$CLEAN" &&
   grep -aq 'Breakpoint 1, main' "$CLEAN" &&
   grep -aq '#0  main' "$CLEAN" &&
   grep -aq 'exited with code 03' "$CLEAN"; then
  ok "target native gdb local breakpoint/continue/backtrace in guest"
else
  bad "target native gdb local debugging"
  tail -40 "$CLEAN" | sed 's/^/       /'
fi
if grep -aq 'GDSERVER_RC=0' "$CLEAN"; then
  ok "guest gdbserver exited cleanly"
else
  bad "guest gdbserver exit status"
  tail -30 "$CLEAN" | sed 's/^/       /'
fi
if grep -aq 'GDBTEST_DONE' "$CLEAN"; then
  ok "guest test script completed"
else
  bad "guest test script did not complete"
fi

printf '\nRESULT: %d passed, %d failed (log: %s)\n' "$PASS" "$FAIL" "$LOG"
(( FAIL == 0 ))
