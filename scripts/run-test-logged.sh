#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 统一日志目录：logs/targets/<target>/tests/（TEST_LOGS_DIR 由 00-env.sh 按
# LFS_TARGET_NAME 计算，默认 linx64）。
# 用法：run-test-logged.sh <name> <command> [args...]
#
# 重试/稳定性：TEST_RETRIES（或 RETRIES/CI_RETRY）指定失败后的重试次数，
# 默认 1（即最多执行 2 次）；设为 0 关闭重试。RETRY_DELAY 为两次尝试间隔秒数
# （默认 5）。每次尝试都追加到同一日志文件，便于区分瞬态失败与确定性失败。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

test_logs_dir="$TEST_LOGS_DIR"
name="${1:-}"
shift || true
if [[ -z "$name" || $# -eq 0 ]]; then
  echo "usage: $0 <name> <command> [args...]" >&2
  exit 2
fi
name="${name//[^A-Za-z0-9_.-]/_}"
mkdir -p "$test_logs_dir"
log="$test_logs_dir/$name.log"
retries="${RETRIES:-${TEST_RETRIES:-${CI_RETRY:-1}}}"
if ! [[ "$retries" =~ ^[0-9]+$ ]]; then
  retries=1
fi
retry_delay="${RETRY_DELAY:-${CI_RETRY_DELAY:-5}}"
if ! [[ "$retry_delay" =~ ^[0-9]+$ ]]; then
  retry_delay=5
fi
attempts=$((retries + 1))
{
  printf '[%s] start: %s\n' "$(date '+%F %T')" "$*"
  printf '[%s] retries=%d attempts=%d delay=%ss\n' \
    "$(date '+%F %T')" "$retries" "$attempts" "$retry_delay"
} >"$log"

attempt=1
while :; do
  printf '[%s] attempt %d/%d\n' "$(date '+%F %T')" "$attempt" "$attempts" >>"$log"
  set +e
  "$@" 2>&1 | tee -a "$log"
  rc=${PIPESTATUS[0]}
  set -e
  printf '[%s] finish attempt %d/%d: rc=%d (log: %s)\n' \
    "$(date '+%F %T')" "$attempt" "$attempts" "$rc" "$log" >>"$log"
  if (( rc == 0 || attempt >= attempts )); then
    break
  fi
  printf '[%s] retrying in %ss after rc=%d\n' \
    "$(date '+%F %T')" "$retry_delay" "$rc" >>"$log"
  echo "RETRY: attempt $attempt/$attempts failed (rc=$rc), retrying in ${retry_delay}s..." >&2
  sleep "$retry_delay"
  attempt=$((attempt + 1))
done
printf '[%s] finish: rc=%d (log: %s)\n' "$(date '+%F %T')" "$rc" "$log" >>"$log"
exit "$rc"
