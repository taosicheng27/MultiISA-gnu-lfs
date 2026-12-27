# shellcheck shell=bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 通用构建与测试环境（五指令集多目标感知）；source 本文件后使用。
#
# 默认目标 linx64；可用 LFS_TARGET_NAME 选择目标
# （linx64 / x86_64 / aarch64 / riscv64 / loongarch64），从
# config/targets/<target>/target.env 读取目标变量并导出统一规范路径。
set -euo pipefail

GNU_LFS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../config/versions.env
source "$GNU_LFS_ROOT/config/versions.env"

LFS_TARGET_NAME="${LFS_TARGET_NAME:-linx64}"
export LFS_TARGET_NAME
_TARGET_ENV="$GNU_LFS_ROOT/config/targets/$LFS_TARGET_NAME/target.env"
if [[ ! -f "$_TARGET_ENV" ]]; then
  echo "ERROR: unknown LFS target '$LFS_TARGET_NAME' (missing $_TARGET_ENV)" >&2
  echo "       available: $(cd "$GNU_LFS_ROOT/config/targets" 2>/dev/null && ls -d -- */ | tr -d '/' | tr '\n' ' ')" >&2
  exit 1
fi
# shellcheck source=../config/targets/linx64/target.env
source "$_TARGET_ENV"
unset _TARGET_ENV

export TARGET_NAME TARGET_ARCH_LABEL TARGET_TRIPLET TARGET_BUILD_TRIPLET
export TARGET_KERNEL_ARCH TARGET_KERNEL_ROOT TARGET_MIN_KERNEL
export TARGET_KERNEL_VERSION TARGET_KERNEL_CONFIG TARGET_KERNEL_ARTIFACT
export TARGET_KERNEL_BASE_VERSION="${TARGET_KERNEL_BASE_VERSION:-$TARGET_KERNEL_VERSION}"
export TARGET_KERNEL_PATCHSET="${TARGET_KERNEL_PATCHSET:-}"
export TARGET_KERNEL_PATCH_DIR="${TARGET_KERNEL_PATCH_DIR:-}"
export TARGET_KERNEL_BOOT_IMAGE TARGET_IMAGE_FILE TARGET_MESON_CPU_FAMILY
export TARGET_DYNAMIC_LOADER TARGET_DYNAMIC_LOADER_PATH TARGET_ELF_MACHINE
export TARGET_LIBDIR TARGET_SLIBDIR TARGET_RTLDDIR TARGET_LIBC_SO_PATH
export TARGET_QEMU_USER TARGET_QEMU_SYSTEM TARGET_QEMU_USER_STATIC
export TARGET_HAS_LINX_OVERLAY TARGET_CONFIG_SUB_REF TARGET_GCC_PATCH_MARKER
export TARGET_PATCH_DIR TARGET_LEGACY_LAYOUT TARGET_CONFORMANCE
export TARGET_OS_NAME TARGET_OS_ID
export TARGET_ROOT TARGET_HOST_BUILD_ROOT TARGET_OUT_ROOT TARGET_SRC_ROOT TARGET_IMAGES_ROOT

resolve_cmd() {
  local c="$1"
  if [[ "$c" == */* ]]; then
    printf '%s\n' "$c"
  elif [[ -x "$BASELINE/qemu/bin/$c" ]]; then
    printf '%s\n' "$BASELINE/qemu/bin/$c"
  elif [[ -x "$GNU_LFS_ROOT/build/targets/linx64/host/qemu-static/$c" ]]; then
    printf '%s\n' "$GNU_LFS_ROOT/build/targets/linx64/host/qemu-static/$c"
  elif command -v "$c" >/dev/null 2>&1; then
    command -v "$c"
  else
    printf '%s\n' "$c"
  fi
}

QEMU_USER="$(resolve_cmd "$TARGET_QEMU_USER")"
QEMU_SYSTEM="$(resolve_cmd "$TARGET_QEMU_SYSTEM")"
TARGET_QEMU_USER_STATIC="$(resolve_cmd "$TARGET_QEMU_USER_STATIC")"
export QEMU_USER QEMU_SYSTEM TARGET_QEMU_USER_STATIC
export TARGET_QEMU_USER="$QEMU_USER" TARGET_QEMU_SYSTEM="$QEMU_SYSTEM"

export LFS="$TARGET_ROOT/lfs"
export LFS_SRC="$TARGET_ROOT/src"
export LFS_BUILD="$TARGET_ROOT/lfs-build"
export LFS_STAMPS="$TARGET_ROOT/lfs-stamps"
export LFS_TGT="$TARGET_TRIPLET"
export LFS_LOGS_DIR="$LOGS_ROOT/targets/$LFS_TARGET_NAME/lfs"
export TEST_LOGS_DIR="$LOGS_ROOT/targets/$LFS_TARGET_NAME/tests"
export TARGET_STAGES_FILE="$GNU_LFS_ROOT/config/targets/$LFS_TARGET_NAME/lfs-stages.tsv"

export LC_ALL=C
export LANG=C
export PYTHONDONTWRITEBYTECODE=1
unset CROSS_COMPILE ARCH PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR \
  CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LIBRARY_PATH
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1767225600}" # 2026-01-01
export PATH="$LLVM_BIN:$PATH"
export MAKEFLAGS="-j$JOBS"
export TMPDIR="$TMP_ROOT"
export TMP="$TMP_ROOT"
export TEMP="$TMP_ROOT"

export LOGS_ROOT
mkdir -p "$GNU_LFS_ROOT/build" "$GNU_LFS_ROOT/out" \
  "$LOGS_ROOT" "$TEST_LOGS_DIR" "$LFS_LOGS_DIR" "$TMP_ROOT"

if [[ -d "$GNU_LFS_ROOT/build/targets" && -f "$GNU_LFS_ROOT/scripts/relocate-workspace.sh" ]] && \
   [[ "$(cat "$GNU_LFS_ROOT/build/.relocated-workspace" 2>/dev/null || true)" != "$WORKSPACE" ]]; then
  RELOCATE_QUIET=1 bash "$GNU_LFS_ROOT/scripts/relocate-workspace.sh" --quiet
fi

if [[ "$TMP_ROOT" != "$WORKSPACE/tmp" ]]; then
  echo "ERROR: TMP_ROOT=$TMP_ROOT，必须是 \$WORKSPACE/tmp" >&2
  exit 1
fi
for _v in TMPDIR TMP TEMP; do
  case "${!_v}" in
    "$TMP_ROOT"|"$TMP_ROOT"/*) ;;
    *) echo "ERROR: $_v=${!_v} 不在 $TMP_ROOT 下" >&2; exit 1 ;;
  esac
done
if [[ -n "${MAX_JOBS:-}" ]] && (( JOBS > MAX_JOBS )); then
  echo "ERROR: JOBS=$JOBS 超过上限 MAX_JOBS=$MAX_JOBS" >&2
  exit 1
fi

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
warn() { printf '[%s] WARN: %s\n' "$(date '+%F %T')" "$*" >&2; }
die() { log "ERROR: $*" >&2; exit 1; }

require_file() { [[ -f "$1" ]] || die "missing file: $1"; }
require_dir()  { [[ -d "$1" ]] || die "missing dir: $1"; }
require_exec() { [[ -x "$1" ]] || die "missing executable: $1"; }

patch_series_applied_count() {
  local dir="$1"
  shift
  local -a patches=("$@")
  local stamp="$dir/.linx-patches-applied"
  local count=0 i base sha
  if [[ -f "$stamp" ]]; then
    for ((i = 0; i < ${#patches[@]}; i++)); do
      base="$(basename "${patches[$i]}")"
      sha="$(sha256sum "${patches[$i]}" | awk '{print $1}')"
      if grep -Fxq "${sha}  ${base}" "$stamp" 2>/dev/null; then
        count=$((i + 1))
      else
        break
      fi
    done
    printf '%s\n' "$count"
    return 0
  fi
  for ((i = ${#patches[@]} - 1; i >= 0; i--)); do
    if patch -d "$dir" -p1 -F0 --dry-run --reverse --force --silent <"${patches[$i]}" >/dev/null 2>&1; then
      printf '%s\n' "$((i + 1))"
      return 0
    fi
  done
  printf '0\n'
}

apply_patch_series() {
  local label="$1" dir="$2"
  shift 2
  local -a patches=("$@")
  local stamp="$dir/.linx-patches-applied"
  local applied i p base sha
  if ((${#patches[@]} == 0)); then
    log "$label: no patches to apply"
    return 0
  fi
  require_dir "$dir"
  applied="$(patch_series_applied_count "$dir" "${patches[@]}")"
  for ((i = 0; i < ${#patches[@]}; i++)); do
    p="${patches[$i]}"
    base="$(basename "$p")"
    sha="$(sha256sum "$p" | awk '{print $1}')"
    if ((i < applied)); then
      log "$label: already applied $base"
    else
      log "$label: applying $base"
      patch -d "$dir" -p1 --forward --batch --silent <"$p" \
        || die "$label: patch failed: $p"
    fi
    if [[ ! -f "$stamp" ]] || ! grep -Fxq "${sha}  ${base}" "$stamp" 2>/dev/null; then
      printf '%s  %s\n' "$sha" "$base" >>"$stamp"
    fi
  done
}

# shellcheck source=./qemu-test-lock.sh
source "$GNU_LFS_ROOT/scripts/qemu-test-lock.sh"
