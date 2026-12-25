#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 清空工作区临时目录 $TMP_ROOT。
# 用法：clean-tmp.sh [--all]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

for arg in "$@"; do
  case "$arg" in
    --all) ;;
    -h|--help) echo "usage: clean-tmp.sh [--all]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

[[ -d "$TMP_ROOT" ]] || { log "tmp dir missing: $TMP_ROOT"; exit 0; }
before="$(du -sh "$TMP_ROOT" 2>/dev/null | awk '{print $1}')"
log "cleaning $TMP_ROOT (before: $before)"
find "$TMP_ROOT" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
after="$(du -sh "$TMP_ROOT" 2>/dev/null | awk '{print $1}')"
log "clean-tmp done (after: $after)"
