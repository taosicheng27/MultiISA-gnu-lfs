# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# shellcheck shell=bash
# 上游源码引导构建公共函数库（仅供 scripts/bootstrap/*.sh source 使用）。
set -euo pipefail

BOOTSTRAP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$BOOTSTRAP_DIR/../.." && pwd)"
# shellcheck source=../00-env.sh
source "$ROOT/scripts/00-env.sh"

BOOT_WORK="$TMP_ROOT/linx-bootstrap"
BOOT_REPO="$BOOT_WORK/linx-isa"
BOOT_LOG_DIR="$LOGS_ROOT/bootstrap"
mkdir -p "$BOOT_WORK" "$BOOT_LOG_DIR"

# 从 config/upstream-repos.tsv 按组件 id 读取字段：
# col: role | repo_url | commit_sha | rel_path | license | produces
upstream_lock_get() {
  local target_id="$1" field="$2"
  local col=0
  case "$field" in
    role) col=2 ;;
    repo_url) col=3 ;;
    commit_sha) col=4 ;;
    rel_path) col=5 ;;
    license) col=6 ;;
    produces) col=7 ;;
    *) die "unknown upstream_lock_get field: $field" ;;
  esac
  local val
  val="$(awk -F '\t' -v id="$target_id" -v c="$col" '
    /^#/ || NF < 7 || $1 == "id" { next }
    $1 == id { print $c; exit }
  ' "$UPSTREAM_REPOS_LOCK")"
  [[ -n "$val" ]] || die "missing [$target_id.$field] in $UPSTREAM_REPOS_LOCK"
  printf '%s\n' "$val"
}

git_retry() {
  local max_attempts="$1"
  local desc="$2"
  shift 2
  [[ "${1:-}" == "--" ]] && shift

  local attempt=1 rc=0
  while true; do
    log "git ($attempt/$max_attempts): $desc"
    rc=0
    "$@" || rc=$?
    if (( rc == 0 )); then
      return 0
    fi
    if (( attempt >= max_attempts )); then
      die "git failed after $max_attempts attempts (exit $rc): $desc"
    fi
    warn "git command failed (exit $rc), retrying in 5s: $desc"
    sleep 5
    attempt=$((attempt + 1))
  done
}
# purge_qemu_foreign_blobs 由 scripts/00-env.sh 统一提供。
