#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 注册/卸载 linx64 的 binfmt_misc 处理器（用于 LFS chroot）。
# 需要 sudo。只影响 Linx ELF 的执行，可用 --uninstall 撤销。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

QEMU="$TARGET_HOST_BUILD_ROOT/qemu-static/qemu-linx64"
if [[ ! -x "$QEMU" && -x "$QEMU_USER" ]]; then
  QEMU="$QEMU_USER"
fi
BINFMT_DIR=/proc/sys/fs/binfmt_misc
NAME=linx64

MAGIC='\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xe9\x00'
MASK='\xff\xff\xff\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\xfe\xff\xff\xff'
ENTRY=":${NAME}:M::${MAGIC}:${MASK}:${QEMU}:F"

usage() {
  cat <<'EOF'
usage: install-binfmt.sh [--install] [--uninstall] [--test]
  --install    注册 linx64 -> 静态 qemu-linx64（默认）
  --uninstall  取消注册
  --test       注册后做最小 chroot 测试
EOF
}

DO_INSTALL=1
DO_UNINSTALL=0
DO_TEST=0
for arg in "$@"; do
  case "$arg" in
    --install) DO_INSTALL=1 ;;
    --uninstall) DO_INSTALL=0; DO_UNINSTALL=1 ;;
    --test) DO_TEST=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

# 非 root 且不是交互终端（或在 INSTALL_BINFMT_USE_USERNS=1 时），如果系统
# 支持非特权 user namespace，就在私有 user+mount namespace 内注册
# （只影响该 namespace，无需 sudo；自动化验证走这条路径）。
# 交互终端下保持原语义：用 sudo 做系统级注册。
if (( EUID != 0 )) && [[ "${INSTALL_BINFMT_IN_NS:-0}" != 1 ]] && \
   { [[ "${INSTALL_BINFMT_USE_USERNS:-0}" == 1 ]] || [[ ! -t 0 ]]; } && \
   unshare -Ur -m true 2>/dev/null; then
  export INSTALL_BINFMT_IN_NS=1
  exec unshare -Ur -m "$0" "$@"
fi

if [[ "${INSTALL_BINFMT_IN_NS:-0}" == 1 ]]; then
  mount -t binfmt_misc binfmt_misc "$BINFMT_DIR" ||
    die "failed to mount private binfmt_misc in user namespace"
fi

require_dir "$BINFMT_DIR"
require_exec "$QEMU"

PRIV=()
if (( EUID != 0 )); then
  PRIV=(sudo)
fi

if ((DO_UNINSTALL)); then
  if [[ -e "$BINFMT_DIR/$NAME" ]]; then
    "${PRIV[@]}" sh -c "echo -1 > '$BINFMT_DIR/$NAME'"
    log "unregistered $NAME"
  else
    log "$NAME not registered"
  fi
  exit 0
fi

if [[ -e "$BINFMT_DIR/$NAME" ]]; then
  log "$NAME already registered; re-registering"
  "${PRIV[@]}" sh -c "echo -1 > '$BINFMT_DIR/$NAME'"
fi

log "registering $NAME -> $QEMU"
# binfmt_misc 内核端会自行解码 magic/mask 里的 \xNN 转义；这里必须用 %s 原样
# 写入（不能用 %b，也不要让 shell printf 把 \x00 截断成短 magic，否则所有
# 64-bit ELF 都会被误匹配）。
"${PRIV[@]}" sh -c 'printf "%s\n" "$1" > "$2"' _ "$ENTRY" "$BINFMT_DIR/register"
require_file "$BINFMT_DIR/$NAME"
log "registered:"
cat "$BINFMT_DIR/$NAME"

if ((DO_TEST)); then
  HELLO="$BASELINE/hello/hello-linx64.elf"
  require_file "$HELLO"
  TEST_ROOT="$TARGET_HOST_BUILD_ROOT/chroot-test"
  rm -rf "$TEST_ROOT"
  mkdir -p "$TEST_ROOT/bin"
  cp "$HELLO" "$TEST_ROOT/bin/hello"
  log "chroot test: $TEST_ROOT"
  out="$("${PRIV[@]}" chroot "$TEST_ROOT" /bin/hello 2>&1)" || {
    printf '%s\n' "$out" >&2
    die "chroot test failed; binfmt registration may need a non-PIE static qemu"
  }
  printf '%s\n' "$out"
  [[ "$out" == *"Hello, Linx!"* ]] || die "unexpected chroot output"
  log "PASS: binfmt + chroot + static qemu-linx64"
fi
