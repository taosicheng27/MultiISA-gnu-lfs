#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 五指令集多目标目录隔离与策略校验。
#
# 校验内容：
#   - config/targets/<name>/target.env 可加载且关键变量非空；
#   - 各目标的 build/src/build-stamps/logs/patch 路径互不重叠（隔离）；
#   - 目标三元组互不相同；
#   - stages 清单存在，每个阶段有共享或目标专属脚本；
#   - 目标锁 config/targets/<name>/components.lock 与 target.env 一致；
#   - 所有目标使用统一目录模型（build/targets/<t>/、logs/targets/<t>/、
#     patches/targets/<t>/、config/targets/<t>/lfs-stages.tsv）；
#   - 所有路径位于 $WORKSPACE 内。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

FAIL=0
WARN=0
ok()   { printf '  OK   %s\n' "$*"; }
warn() { printf '  WARN %s\n' "$*"; WARN=$((WARN + 1)); }
bad()  { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

inside_workspace() {
  [[ "$1" == "$WORKSPACE" ]] && return 0
  case "$1" in
    "$WORKSPACE"/*) return 0 ;;
    *) return 1 ;;
  esac
}

mapfile -t TARGETS < <(ls -d "$ROOT"/config/targets/*/ 2>/dev/null | xargs -r -n1 basename | sort)
if (( ${#TARGETS[@]} == 0 )); then
  bad "no targets under config/targets/"
  exit 1
fi

printf '%-10s %-26s %-9s %-6s %s\n' "target" "triplet" "karch" "conf" "layout"
declare -A seen_triplet=() seen_path=()

for t in "${TARGETS[@]}"; do
  tdir="$ROOT/config/targets/$t"
  if [[ ! -f "$tdir/target.env" ]]; then
    bad "$t: missing $tdir/target.env"
    continue
  fi
  # 在子 shell 中加载目标环境（不污染当前 shell）。
  info="$(LFS_TARGET_NAME="$t" bash -c '
    set -euo pipefail
    source "$1/scripts/lfs/00-env.sh" >/dev/null
    printf "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n" \
      "$TARGET_NAME" "$TARGET_TRIPLET" "$LFS" "$LFS_SRC" "$LFS_BUILD" "$LFS_STAMPS" \
      "$LFS_LOGS_DIR" "$TEST_LOGS_DIR" "$TARGET_PATCH_DIR" "$TARGET_STAGES_FILE" \
      "$TARGET_KERNEL_ARCH" "$TARGET_CONFORMANCE" "$TARGET_LEGACY_LAYOUT" \
      "$TARGET_DYNAMIC_LOADER_PATH" "$TARGET_GCC_PATCH_MARKER" "$TARGET_HAS_LINX_OVERLAY"
  ' _ "$ROOT" 2>&1)" || { bad "$t: failed to load target.env: $info"; continue; }

  IFS='|' read -r name triplet lfs lfs_src lfs_build lfs_stamps lfs_logs test_logs \
    patch_dir stages_file karch conf legacy loader_path gcc_marker overlay <<<"$info"

  if [[ "$name" != "$t" ]]; then
    bad "$t: TARGET_NAME=$name 与目录名不一致"
  fi

  printf '%-10s %-26s %-9s %-6s %s\n' "$name" "$triplet" "$karch" "$conf" \
    "$([[ "$legacy" == 1 ]] && echo legacy || echo unified)"

  for pair in "LFS=$lfs" "LFS_SRC=$lfs_src" "LFS_BUILD=$lfs_build" \
              "LFS_STAMPS=$lfs_stamps" "LFS_LOGS_DIR=$lfs_logs" \
              "TEST_LOGS_DIR=$test_logs" "TARGET_PATCH_DIR=$patch_dir"; do
    k="${pair%%=*}"; v="${pair#*=}"
    if [[ -z "$v" ]]; then bad "$t: $k empty"; continue; fi
    if ! inside_workspace "$v"; then bad "$t: $k=$v outside workspace"; fi
    if [[ -n "${seen_path[$v]:-}" && "${seen_path[$v]}" != "$t" ]]; then
      bad "$t: $k=$v 与目标 ${seen_path[$v]} 重叠（隔离失败）"
    fi
    seen_path[$v]="$t"
  done
  if [[ -n "${seen_triplet[$triplet]:-}" && "${seen_triplet[$triplet]}" != "$t" ]]; then
    bad "$t: triplet $triplet 与目标 ${seen_triplet[$triplet]} 重复"
  fi
  seen_triplet[$triplet]="$t"

  # 统一对称目录模型：所有目标使用同一隔离布局。
  [[ "$legacy" == 0 ]] || bad "$t: TARGET_LEGACY_LAYOUT 应为 0（统一布局）"
  [[ "$patch_dir" == "$ROOT/patches/targets/$t" ]] ||
    bad "$t: TARGET_PATCH_DIR 应为 patches/targets/$t（实际 $patch_dir）"
  case "$lfs" in
    "$ROOT/build/targets/$t/lfs") ;;
    *) bad "$t: LFS 应在 build/targets/$t/lfs（实际 $lfs）" ;;
  esac
  case "$lfs_src" in
    "$ROOT/build/targets/$t/src") ;;
    *) bad "$t: LFS_SRC 应在 build/targets/$t/src（实际 $lfs_src）" ;;
  esac
  case "$lfs_build" in
    "$ROOT/build/targets/$t/lfs-build") ;;
    *) bad "$t: LFS_BUILD 应在 build/targets/$t/lfs-build（实际 $lfs_build）" ;;
  esac
  case "$lfs_stamps" in
    "$ROOT/build/targets/$t/lfs-stamps") ;;
    *) bad "$t: LFS_STAMPS 应在 build/targets/$t/lfs-stamps（实际 $lfs_stamps）" ;;
  esac
  case "$lfs_logs" in
    "$LOGS_ROOT/targets/$t/lfs") ;;
    *) bad "$t: LFS_LOGS_DIR 应在 logs/targets/$t/lfs（实际 $lfs_logs）" ;;
  esac
  case "$test_logs" in
    "$LOGS_ROOT/targets/$t/tests") ;;
    *) bad "$t: TEST_LOGS_DIR 应在 logs/targets/$t/tests（实际 $test_logs）" ;;
  esac
  case "$stages_file" in
    "$ROOT/config/targets/$t/lfs-stages.tsv") ;;
    *) bad "$t: TARGET_STAGES_FILE 应为 config/targets/$t/lfs-stages.tsv（实际 $stages_file）" ;;
  esac

  # stages 清单与阶段脚本。
  if [[ ! -f "$stages_file" ]]; then
    bad "$t: missing stages file: $stages_file"
  else
    while IFS=$'\t' read -r stage _rest; do
      [[ "$stage" == stage || "$stage" == \#* || -z "$stage" ]] && continue
      if [[ ! -x "$ROOT/scripts/lfs/stages/$t/$stage.sh" && ! -x "$ROOT/scripts/lfs/stages/$stage.sh" ]]; then
        bad "$t: no stage script for $stage"
      fi
    done <"$stages_file"
    n_stages=$(grep -vE '^(stage|#|$)' "$stages_file" | wc -l | tr -d ' ')
    ok "$t: stages=$n_stages ($(basename "$stages_file"))"
  fi

  # 目标锁与 target.env 一致。
  tlock="$tdir/components.lock"
  if [[ ! -f "$tlock" ]]; then
    bad "$t: missing target lock $tlock"
  else
    grep -qE "^[[:space:]]*name:[[:space:]]*\"$t\"" "$tlock" ||
      bad "$t: components.lock name mismatch"
    grep -qE "^[[:space:]]*triplet:[[:space:]]*\"$triplet\"" "$tlock" ||
      bad "$t: components.lock triplet mismatch (expect $triplet)"
    grep -qE "^[[:space:]]*kernel_arch:[[:space:]]*\"$karch\"" "$tlock" ||
      bad "$t: components.lock kernel_arch mismatch (expect $karch)"
    grep -qE "^[[:space:]]*dynamic_loader:[[:space:]]*\"$loader_path\"" "$tlock" ||
      bad "$t: components.lock dynamic_loader mismatch (expect $loader_path)"
  fi
done

echo "== target matrix =="
for t in "${TARGETS[@]}"; do
  lock="$ROOT/config/targets/$t/components.lock"
  [[ -f "$lock" ]] || continue
  conf="$(sed -n 's/^[[:space:]]*conformance:[[:space:]]*"\(.*\)"/\1/p' "$lock" | head -1)"
  scope="$(sed -n 's/^[[:space:]]*scope:[[:space:]]*"\(.*\)"/\1/p' "$lock" | head -1)"
  ok "$t: conformance=${conf:-?} scope=${scope:-?}"
done

echo
if (( FAIL > 0 )); then
  printf 'RESULT: FAIL (%d failures, %d warnings)\n' "$FAIL" "$WARN"
  exit 1
fi
printf 'RESULT: PASS (%d targets, warnings: %d)\n' "${#TARGETS[@]}" "$WARN"
