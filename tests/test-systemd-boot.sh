#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 验证五指令集目标内核与根文件系统镜像的 systemd 多用户启动闭环：
#   - QEMU -kernel 启动 ext4 镜像（systemd 作 init）
#   - 无 Oops / LINX_DIE / Kernel panic
#   - 到达 Login Prompts、Serial Getty 启动
#   - D-Bus System Message Bus 与 systemd-logind 启动成功
#   - serial-getty 经 /bin/login 以 root/linx 登录进入 bash，
#     systemctl is-system-running 返回 running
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
if [[ -z "${QEMU_SYSTEM_BIN:-}" ]]; then
  if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
    if [[ -x "$TARGET_HOST_BUILD_ROOT/qemu-system-gtk/qemu-system-linx64" ]]; then
      QEMU_SYSTEM_BIN="$TARGET_HOST_BUILD_ROOT/qemu-system-gtk/qemu-system-linx64"
    else
      QEMU_SYSTEM_BIN="$QEMU_SYSTEM"
    fi
  else
    QEMU_SYSTEM_BIN="$QEMU_SYSTEM"
  fi
fi
QEMU_BIN="$QEMU_SYSTEM_BIN"
LOG="${SYSTEMD_BOOT_LOG:-$LFS_LOGS_DIR/test-systemd-boot.log}"
CLEAN="${SYSTEMD_BOOT_CLEAN_LOG:-$LFS_LOGS_DIR/test-systemd-boot.clean.log}"
TIMEOUT="${SYSTEMD_BOOT_TIMEOUT:-220}"
FIFO="${SYSTEMD_BOOT_FIFO:-$TMP_ROOT/systemd-boot-stdin.fifo}"

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

[[ -x "$QEMU_BIN" ]] || { printf 'SKIP: qemu-system missing: %s\n' "$QEMU_BIN"; exit 0; }
[[ -f "$KERNEL" ]] || { printf 'SKIP: kernel missing: %s\n' "$KERNEL"; exit 0; }
[[ -f "$IMAGE" ]] || { printf 'SKIP: image missing: %s\n' "$IMAGE"; exit 0; }
qemu_test_lock

rm -f "$FIFO" "$LOG" "$CLEAN"
mkfifo "$FIFO"
cleanup() {
  exec 9>&- 2>/dev/null || true
  [[ -n "${QPID:-}" ]] && kill "$QPID" 2>/dev/null || true
  rm -f "$FIFO"
}
trap cleanup EXIT

case "$TARGET_KERNEL_ARCH" in
  linx)
    QEMU_ARCH_ARGS=(-machine virt -bios none
      -device virtio-blk-device,drive=vd0
      -netdev user,id=n0 -device virtio-net-device,netdev=n0
      -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/sbin/init') ;;
  x86)
    QEMU_ARCH_ARGS=(-machine pc
      -device virtio-blk-pci,drive=vd0
      -netdev user,id=n0 -device virtio-net-pci,netdev=n0
      -append 'loglevel=2 console=ttyS0 panic=-1 root=/dev/vda rw init=/sbin/init') ;;
  arm64)
    QEMU_ARCH_ARGS=(-machine virt -cpu max
      -device virtio-blk-device,drive=vd0
      -netdev user,id=n0 -device virtio-net-device,netdev=n0
      -append 'loglevel=2 console=ttyAMA0 panic=-1 root=/dev/vda rw init=/sbin/init') ;;
  riscv)
    QEMU_ARCH_ARGS=(-machine virt -bios default
      -device virtio-blk-device,drive=vd0
      -netdev user,id=n0 -device virtio-net-device,netdev=n0
      -append 'loglevel=2 console=ttyS0 panic=-1 root=/dev/vda rw init=/sbin/init') ;;
  loongarch)
    QEMU_ARCH_ARGS=(-machine virt
      -device virtio-blk-pci,drive=vd0
      -netdev user,id=n0 -device virtio-net-pci,netdev=n0
      -append 'loglevel=2 console=ttyS0 panic=-1 root=/dev/vda rw init=/sbin/init') ;;
  *) printf 'SKIP: unsupported kernel arch: %s\n' "$TARGET_KERNEL_ARCH"; exit 0 ;;
esac
PROMPT="login:"
SHORT_HOST="${TARGET_OS_ID%-lfs}"
SHORT_HOST="${SHORT_HOST//_/-}"
HAS_RCRT1=0
[[ -f "$LFS$TARGET_LIBDIR/rcrt1.o" ]] && HAS_RCRT1=1

set +e
timeout --signal=TERM --kill-after=5s "$TIMEOUT" \
  "$QEMU_BIN" -display none -serial stdio -monitor none -m 512M -smp 1 -no-reboot \
    -kernel "$KERNEL" \
    -drive if=none,id=vd0,file="$IMAGE",format=raw,snapshot=on \
    "${QEMU_ARCH_ARGS[@]}" <"$FIFO" >"$LOG" 2>&1 &
QPID=$!
set -e
exec 9>"$FIFO"

# 等待 serial-getty 的 /bin/login 提示（最多 180s），再以 root/linx 登录
prompt_seen=0
for _ in $(seq 1 180); do
  if grep -aq "$PROMPT" "$LOG"; then
    prompt_seen=1
    break
  fi
  kill -0 "$QPID" 2>/dev/null || break
  sleep 1
done

if (( prompt_seen )); then
  ok "serial-getty login prompt reached"
  sleep 2
  printf 'root\n' >&9
  pwd_seen=0
  for _ in $(seq 1 30); do
    if grep -aq 'Password:' "$LOG"; then
      pwd_seen=1
      break
    fi
    sleep 1
  done
  if (( pwd_seen )); then
    sleep 2
    printf 'linx\n' >&9
  else
    bad "login password prompt not reached"
  fi
else
  bad "serial-getty login prompt not reached"
fi

# 等待登录后进入 bash（最多 60s）
bash_seen=0
for _ in $(seq 1 60); do
  if grep -aq 'bash-5\.3#' "$LOG"; then
    bash_seen=1
    break
  fi
  kill -0 "$QPID" 2>/dev/null || break
  sleep 1
done
if (( bash_seen )); then
  ok "root login reached bash prompt"
else
  bad "root login did not reach bash prompt"
fi

sleep 2
# Send guest commands with a small gap so the Linx UART RX path is not
# overrun by a single large write to the serial FIFO.
send_guest() { printf '%s\n' "$1" >&9; sleep 0.15; }
send_guest_block() {
  local line
  while IFS= read -r line; do
    printf '%s\n' "$line" >&9
    sleep 0.05
  done
}
if (( bash_seen )); then
  # Extended ecosystem installs `less`; avoid systemd pager consuming following serial
  # input while resolvectl status is displayed in the test session.
  send_guest 'export SYSTEMD_PAGER=cat PAGER=cat'
  send_guest '/usr/bin/systemctl status systemd-logind --no-pager'
  send_guest 'echo DBUS_STATE=$(/usr/bin/systemctl is-active dbus)'
  send_guest '/usr/bin/systemctl is-system-running'
  send_guest 'echo RESOLVED_STATE=$(/usr/bin/systemctl is-active systemd-resolved)'
  send_guest 'echo RESOLV_CONF=$(readlink /etc/resolv.conf)'
  send_guest '/usr/bin/resolvectl status'
  send_guest "/usr/bin/resolvectl query $SHORT_HOST"
  send_guest 'echo RESOLVE_LINX_RC=$?'
  send_guest "/usr/bin/getent hosts $SHORT_HOST"
  send_guest 'echo NSS_HOST_RC=$?'
  if [[ "${ALLOW_NETWORK:-0}" == "1" ]]; then
    send_guest 'timeout 8 /usr/bin/resolvectl query example.com && timeout 8 /usr/bin/getent hosts example.com'
    send_guest 'echo DNS_STUB_RC=$?'
  else
    send_guest '/usr/sbin/ss -H -uln sport = :53 | grep -q 127.0.0.53 && /usr/bin/getent ahosts localhost >/dev/null'
    send_guest 'echo DNS_STUB_RC=$?'
  fi
  send_guest '/usr/sbin/ip -4 addr show'
  send_guest '/usr/sbin/ip -4 addr show dev lo'
  if (( HAS_RCRT1 )); then
    send_guest_block <<'GUEST_SP_EOF'
cat > /tmp/sp.c << "EOF"
#include <stdio.h>
int main(void){puts("guest static-pie ok");return 0;}
EOF
gcc -O2 -static-pie /tmp/sp.c -o /tmp/sp && /tmp/sp; echo GUEST_STATIC_PIE_RC=$?
GUEST_SP_EOF
  fi
  send_guest_block <<'GUEST_VIM_EOF'
/usr/bin/vim --clean -es -u NONE -c "call setline(1, 'hello vim')" -c "w! /tmp/vim-out.txt" -c "q!"
echo VIM_EDIT_RC=$?
cat /tmp/vim-out.txt
echo VIM_VERSION=$(/usr/bin/vim --version | head -1)
echo VI_TARGET=$(readlink -f /usr/bin/vi)
echo KILLALL_VERSION=$(/usr/bin/killall --version 2>&1 | head -1)
echo FUSER_VERSION=$(/usr/bin/fuser --version 2>&1 | head -1)
echo PSTREE_VERSION=$(/usr/bin/pstree --version 2>&1 | head -1)
sleep 60 &
sp=$!
echo PSTREE_SLEEP=$(/usr/bin/pstree -p "$sp" | grep -c sleep)
exec 3>/tmp/fuser-test
echo FUSER_PID=$(/usr/bin/fuser /tmp/fuser-test 2>/dev/null | wc -w)
exec 3>&-
/usr/bin/killall sleep >/dev/null 2>&1
echo KILLALL_RC=$?
wait "$sp" 2>/dev/null
echo WAIT_RC=$?
GUEST_VIM_EOF
  send_guest 'echo CHECK_DONE'
  for _ in $(seq 1 90); do
    grep -aq 'CHECK_DONE' "$LOG" && break
    kill -0 "$QPID" 2>/dev/null || break
    sleep 1
  done
  printf '/usr/bin/systemctl poweroff\n' >&9 2>/dev/null || true
  sleep 1
fi
exec 9>&-
set +e
wait "$QPID" 2>/dev/null
qemu_rc=$?
set -e
QPID=""

# 去除 ANSI 颜色控制序列与 CR，便于稳定断言
sed -E $'s/\x1B\\[[0-9;]*[A-Za-z]//g' "$LOG" | tr -d '\r' >"$CLEAN"

# 基础断言
if grep -aEq 'Oops|LINX_DIE|Unable to handle kernel|Kernel panic' "$CLEAN"; then
  bad "kernel error in boot log"
else
  ok "no Oops/LINX_DIE/Kernel panic"
fi

grep -aq 'Reached target Login Prompts' "$CLEAN" && ok "reached Login Prompts" || bad "did not reach Login Prompts"
grep -aEq 'Started Serial Getty on tty(S0|AMA0)' "$CLEAN" && ok "serial getty started" || bad "serial getty not started"
if grep -aq 'DBUS_STATE=active' "$CLEAN"; then
  ok "D-Bus system bus active"
else
  bad "D-Bus system bus not active"
fi
if grep -aq 'RESOLVED_STATE=active' "$CLEAN"; then
  ok "systemd-resolved active"
else
  bad "systemd-resolved not active"
fi
if grep -aq 'RESOLV_CONF=../run/systemd/resolve/stub-resolv.conf' "$CLEAN"; then
  ok "/etc/resolv.conf -> systemd-resolved stub"
else
  bad "/etc/resolv.conf is not the systemd-resolved stub symlink"
fi
if grep -aq '10\.0\.2\.15/24' "$CLEAN"; then
  ok "systemd-networkd configured eth0 10.0.2.15/24"
else
  bad "systemd-networkd did not configure eth0"
fi
if grep -aq '127\.0\.0\.1/8' "$CLEAN"; then
  ok "systemd-networkd configured lo 127.0.0.1/8"
else
  bad "systemd-networkd did not configure lo"
fi
if grep -aq 'DNS Servers: 10\.0\.2\.3' "$CLEAN"; then
  ok "systemd-resolved learned DNS 10.0.2.3 from networkd"
else
  bad "systemd-resolved did not learn DNS 10.0.2.3 from networkd"
fi
if grep -aq 'RESOLVE_LINX_RC=0' "$CLEAN" && grep -aq '127\.0\.0\.1' "$CLEAN"; then
  ok "resolvectl query through systemd-resolved"
else
  bad "resolvectl query through systemd-resolved failed"
fi
if grep -aq 'NSS_HOST_RC=0' "$CLEAN" && grep -aq 'DNS_STUB_RC=0' "$CLEAN"; then
  ok "DNS stub listener (127.0.0.53:53) and glibc NSS resolution via systemd-resolved"
else
  bad "DNS stub listener or glibc NSS resolution via systemd-resolved failed"
fi

if grep -aq 'systemd-logind.service - User Login Management' "$CLEAN" &&
   grep -aq 'Active: active (running)' "$CLEAN"; then
  ok "systemd-logind active (running)"
else
  bad "systemd-logind not active"
fi
if grep -aq 'New seat seat0' "$CLEAN"; then
  ok "systemd-logind created seat0"
else
  bad "systemd-logind did not create seat0"
fi
if grep -aq '^running$' "$CLEAN"; then
  ok "systemctl is-system-running = running"
else
  bad "systemctl is-system-running != running"
fi
if grep -aq 'CHECK_DONE' "$CLEAN"; then
  ok "login shell command execution works"
else
  bad "login shell command execution failed"
fi
if (( HAS_RCRT1 )); then
  if grep -aq 'guest static-pie ok' "$CLEAN" &&
     grep -aq 'GUEST_STATIC_PIE_RC=0' "$CLEAN"; then
    ok "guest native gcc -static-pie compile/run"
  else
    bad "guest native gcc -static-pie compile/run"
  fi
else
  printf '  SKIP guest native gcc -static-pie (no rcrt1.o on this target)\n'
fi
if grep -aq 'VIM_VERSION=VIM - Vi IMproved 9.2' "$CLEAN" &&
   grep -aq 'VI_TARGET=/usr/bin/vim' "$CLEAN" &&
   grep -aq 'VIM_EDIT_RC=0' "$CLEAN" &&
   grep -aq '^hello vim$' "$CLEAN"; then
  ok "guest vim/vi version, symlink and ex edit"
else
  bad "guest vim/vi version, symlink or ex edit"
fi
if grep -aq 'KILLALL_VERSION=killall (PSmisc) 23.7' "$CLEAN" &&
   grep -aq 'FUSER_VERSION=fuser (PSmisc) 23.7' "$CLEAN" &&
   grep -aq 'PSTREE_VERSION=pstree (PSmisc) 23.7' "$CLEAN" &&
   grep -aq 'PSTREE_SLEEP=[1-9]' "$CLEAN" &&
   grep -aq 'FUSER_PID=[1-9]' "$CLEAN" &&
   grep -aq 'KILLALL_RC=0' "$CLEAN"; then
  ok "guest psmisc killall/fuser/pstree"
else
  bad "guest psmisc killall/fuser/pstree"
fi

printf '\nRESULT: %d passed, %d failed (qemu exit %s; log: %s)\n' \
  "$PASS" "$FAIL" "$qemu_rc" "$LOG"
(( FAIL == 0 ))
