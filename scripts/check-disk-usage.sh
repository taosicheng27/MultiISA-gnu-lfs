#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 工作区磁盘预算检查（只读）。
# 环境变量：WORKSPACE_WARN_GB（默认 55）、WORKSPACE_FAIL_GB（默认 0 不失败；>0 时超限返回 1）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

WARN_GB="${WORKSPACE_WARN_GB:-55}"
FAIL_GB="${WORKSPACE_FAIL_GB:-0}"

kb_of() { du -sk "$1" 2>/dev/null | awk '{print $1}' || true; }
human_kb() { awk -v k="$1" 'BEGIN { printf "%.1f GB", k/1024/1024 }'; }

total_kb="$(kb_of "$WORKSPACE")"
total_kb="${total_kb:-0}"

echo "== 磁盘预算检查（阈值 warn=${WARN_GB} GB, fail=${FAIL_GB} GB）=="
printf '  %-18s %s\n' "workspace" "$(human_kb "$total_kb")"
for rel in build src out vendor logs tmp release; do
  p="$WORKSPACE/$rel"
  if [[ -e "$p" ]]; then
    printf '  %-18s %s\n' "$rel" "$(human_kb "$(kb_of "$p")")"
  fi
done

limit_kb=$(( WARN_GB * 1024 * 1024 ))
fail_kb=$(( FAIL_GB * 1024 * 1024 ))
if (( total_kb > limit_kb )); then
  warn "工作区 $(human_kb "$total_kb") 超过警告阈值 ${WARN_GB} GB（可运行 make clean-target TARGET=all / make clean-tmp）"
  if (( FAIL_GB > 0 && total_kb > fail_kb )); then
    echo "RESULT: FAIL (workspace exceeds hard limit ${FAIL_GB} GB)" >&2
    exit 1
  fi
  echo "RESULT: PASS (warnings: 1)"
else
  echo "RESULT: PASS (workspace $(human_kb "$total_kb") <= ${WARN_GB} GB)"
fi
