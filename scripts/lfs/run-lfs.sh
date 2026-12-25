#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 阶段调度器。阶段脚本放在 scripts/lfs/stages/<stage>.sh
# （目标专属覆盖可放 scripts/lfs/stages/<target>/<stage>.sh）。
# 阶段脚本约定：
#   - 必须幂等（已安装/已打补丁时跳过）；
#   - 只用 00-env.sh 提供的变量；
#   - 失败时返回非零，调度器记录 fail 并停止；
#   - 产物/日志写入 $LFS/$LFS_BUILD/$LFS_STAMPS/$LFS_LOGS_DIR。
#
# 多目标：--target <linx64|x86_64|aarch64>（默认 linx64）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# 先扫描 --target，再 source 环境（目标决定 build/log/stamp/patch 布局）。
_args=("$@")
for ((_i = 0; _i < ${#_args[@]}; _i++)); do
  if [[ "${_args[_i]}" == "--target" ]]; then
    _t="${_args[_i + 1]:-}"
    [[ -n "$_t" ]] || { echo "--target requires a value" >&2; exit 2; }
    export LFS_TARGET_NAME="$_t"
  fi
done
unset _args _i _t

# shellcheck source=./00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAGES_FILE="$TARGET_STAGES_FILE"
RESULTS="$LFS_LOGS_DIR/results.tsv"
START_AT=""
STOP_AFTER=""
LIST=0
PLAN=0
ONLY=""

usage() {
  cat <<'EOF'
usage: run-lfs.sh [--target TARGET] [options]
  --target TARGET       目标（默认 linx64；见 config/targets/）
  --list                列出阶段
  --plan                打印阶段与状态，不执行
  --start-at STAGE      从 STAGE 开始
  --stop-after STAGE    执行完 STAGE 后停止
  --only STAGE          只执行一个阶段
  -h, --help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target) shift 2 ;;
    --list) LIST=1; shift ;;
    --plan) PLAN=1; shift ;;
    --start-at) START_AT="$2"; shift 2 ;;
    --stop-after) STOP_AFTER="$2"; shift 2 ;;
    --only) ONLY="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

require_file "$STAGES_FILE"

if ((LIST || PLAN)); then
  printf 'target: %s (triplet=%s, lfs=%s)\n' "$LFS_TARGET_NAME" "$LFS_TGT" "$LFS"
  printf '%-32s %-8s %-10s %s\n' "stage" "chapter" "status" "notes"
  while IFS=$'\t' read -r stage chapter packages status notes; do
    [[ "$stage" == "stage" || "$stage" == \#* || -z "$stage" ]] && continue
    printf '%-32s %-8s %-10s %s\n' "$stage" "$chapter" "$status" "$notes"
  done <"$STAGES_FILE"
  exit 0
fi

mkdir -p "$(dirname "$RESULTS")"
[[ -f "$RESULTS" ]] || printf 'stage\tresult\tseconds\n' >"$RESULTS"

started=0
[[ -z "$START_AT" ]] && started=1

while IFS=$'\t' read -r stage chapter packages status notes; do
  [[ "$stage" == "stage" || "$stage" == \#* ]] && continue
  [[ -z "$stage" ]] && continue

  if [[ -n "$ONLY" && "$stage" != "$ONLY" ]]; then
    continue
  fi
  if ((started == 0)); then
    if [[ "$stage" == "$START_AT" ]]; then
      started=1
    else
      continue
    fi
  fi

  # 目标专属阶段脚本优先（scripts/lfs/stages/<target>/<stage>.sh）。
  script="$ROOT/scripts/lfs/stages/$LFS_TARGET_NAME/$stage.sh"
  if [[ ! -x "$script" ]]; then
    script="$ROOT/scripts/lfs/stages/$stage.sh"
  fi
  log "===== [$LFS_TARGET_NAME] $stage ====="
  if [[ ! -x "$script" ]]; then
    log "BLOCKED: no stage script: $script"
    printf '%s\tblocked\t0s\n' "$stage" >>"$RESULTS"
    if [[ -n "$STOP_AFTER" && "$stage" == "$STOP_AFTER" ]]; then break; fi
    continue
  fi

  t0=$SECONDS
  # Stage scripts (and QEMU -nographic) must not consume the remaining
  # lines of STAGES_FILE from stdin.
  if "$script" </dev/null >>"$LFS_LOGS_DIR/$stage.log" 2>&1; then
    printf '%s\tpass\t%ss\n' "$stage" "$((SECONDS - t0))" >>"$RESULTS"
    log "PASS: $stage ($((SECONDS - t0))s)"
  else
    rc=$?
    printf '%s\tfail\t%ss\n' "$stage" "$((SECONDS - t0))" >>"$RESULTS"
    log "FAIL: $stage (exit $rc); log: $LFS_LOGS_DIR/$stage.log"
    exit 1
  fi

  if [[ -n "$STOP_AFTER" && "$stage" == "$STOP_AFTER" ]]; then
    break
  fi
done <"$STAGES_FILE"

log "done; results: $RESULTS"
