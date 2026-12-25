#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Chapter 5 交叉工具链冒烟：用目标交叉工具链（chapter05）编译静态 hello 并运行。
#   - x86_64：直接原生运行；
#   - 其它目标：qemu-<arch> -L "$LFS"。
# 结果同时写入 logs/targets/<target>/ch05-smoke.log（符合性矩阵 L0 证据）。
# 用法：scripts/lfs/target-ch05-smoke.sh [TARGET]（默认 linx64）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if [[ -n "${1:-}" ]]; then
  export LFS_TARGET_NAME="$1"
fi
# shellcheck source=./00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

LOG_DIR="$LOGS_ROOT/targets/$LFS_TARGET_NAME"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/ch05-smoke.log"
: >"$LOG"

main() {
  local gcc="$LFS_TOOLS/bin/$LFS_TGT-gcc"
  require_exec "$gcc"
  require_file "$LFS_STAMPS/chapter05-libstdcxx.done"

  local work
  work="$(mktemp -d --tmpdir="$TMP_ROOT" "ch05-smoke-$LFS_TARGET_NAME.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  cat >"$work/hello.c" <<'EOF'
#include <stdio.h>
int main(void)
{
  printf("hello %s %s\n", TARGET_NAME_MACRO, "ch05");
  return 42;
}
EOF

  "$gcc" -static -DTARGET_NAME_MACRO="\"$LFS_TARGET_NAME\"" \
    "$work/hello.c" -o "$work/hello"
  file "$work/hello" | sed 's/^/  /'

  set +e
  local out rc
  if [[ "$TARGET_NAME" == x86_64 ]]; then
    out="$("$work/hello")"
  else
    out="$("$QEMU_USER" -L "$LFS" "$work/hello")"
  fi
  rc=$?
  set -e
  printf '  output: %s (rc=%d)\n' "$out" "$rc"
  [[ "$rc" == 42 && "$out" == "hello $LFS_TARGET_NAME ch05" ]] ||
    { echo "FAIL: unexpected smoke result" >&2; exit 1; }
  echo "PASS: $LFS_TARGET_NAME chapter05 static hello"
}

log "ch05 smoke target=$LFS_TARGET_NAME gcc=$LFS_TOOLS/bin/$LFS_TGT-gcc"
set +e
main 2>&1 | tee -a "$LOG"
rc=${PIPESTATUS[0]}
set -e
printf '[%s] finish: rc=%d\n' "$(date '+%F %T')" "$rc" >>"$LOG"
exit "$rc"
