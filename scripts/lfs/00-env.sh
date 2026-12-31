# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# shellcheck shell=bash
# LFS 构建环境。与宿主工具链环境分开，避免污染。
#
# 多目标对称构建布局：
#   LFS_TARGET_NAME=<linx64|x86_64|aarch64|riscv64|loongarch64> 选择目标（默认 linx64）。
#   每个目标由 config/targets/<name>/target.env 描述，统一目录模型：
#   build/targets/<name>/{lfs,src,lfs-build,lfs-stamps,host}、
#   logs/targets/<name>/{lfs,tests}、config/targets/<name>/lfs-stages.tsv、
#   patches/targets/<name>/（+ patches/common/）、out/src/images/targets/<name>/。
set -euo pipefail

LFS_SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GNU_LFS_ROOT="$(cd "$LFS_SCRIPTS_DIR/../.." && pwd)"
# shellcheck source=../../config/versions.env
source "$GNU_LFS_ROOT/config/versions.env"

LFS_TARGET_NAME="${LFS_TARGET_NAME:-linx64}"
export LFS_TARGET_NAME
TARGET_ENV="$GNU_LFS_ROOT/config/targets/$LFS_TARGET_NAME/target.env"
if [[ ! -f "$TARGET_ENV" ]]; then
  echo "ERROR: unknown LFS target '$LFS_TARGET_NAME' (missing $TARGET_ENV)" >&2
  echo "       available: $(cd "$GNU_LFS_ROOT/config/targets" 2>/dev/null && ls -d */ | tr -d '/' | tr '\n' ' ')" >&2
  exit 1
fi
# shellcheck source=../../config/targets/linx64/target.env
source "$TARGET_ENV"

export TARGET_NAME TARGET_ARCH_LABEL TARGET_TRIPLET TARGET_BUILD_TRIPLET
export TARGET_KERNEL_ARCH TARGET_KERNEL_ROOT TARGET_MIN_KERNEL
export TARGET_KERNEL_VERSION TARGET_KERNEL_CONFIG TARGET_KERNEL_ARTIFACT
export TARGET_KERNEL_BASE_VERSION="${TARGET_KERNEL_BASE_VERSION:-$TARGET_KERNEL_VERSION}"
export TARGET_KERNEL_PATCHSET="${TARGET_KERNEL_PATCHSET:-}"
export TARGET_KERNEL_PATCH_DIR="${TARGET_KERNEL_PATCH_DIR:-}"
export TARGET_KERNEL_BOOT_IMAGE TARGET_IMAGE_FILE TARGET_MESON_CPU_FAMILY
export TARGET_DYNAMIC_LOADER TARGET_DYNAMIC_LOADER_PATH TARGET_ELF_MACHINE
export TARGET_LIBDIR TARGET_SLIBDIR TARGET_RTLDDIR TARGET_LIBC_SO_PATH
export TARGET_MIN_KERNEL="${TARGET_MIN_KERNEL:-5.4}"
export TARGET_QEMU_USER TARGET_QEMU_SYSTEM TARGET_QEMU_USER_STATIC
export TARGET_HAS_LINX_OVERLAY TARGET_CONFIG_SUB_REF TARGET_GCC_PATCH_MARKER
export TARGET_PATCH_DIR TARGET_LEGACY_LAYOUT TARGET_CONFORMANCE
export TARGET_OS_NAME TARGET_OS_ID
export TARGET_ROOT TARGET_HOST_BUILD_ROOT TARGET_OUT_ROOT TARGET_SRC_ROOT TARGET_IMAGES_ROOT

resolve_cmd() {
  local c="$1"
  if [[ "$c" == */* ]]; then
    if [[ -x "$c" ]]; then
      printf '%s\n' "$c"
    elif [[ -x "$BASELINE/qemu/bin/$(basename "$c")" ]]; then
      printf '%s\n' "$BASELINE/qemu/bin/$(basename "$c")"
    else
      printf '%s\n' "$c"
    fi
  elif [[ -x "$QEMU_BIN_DIR/$c" ]]; then
    printf '%s\n' "$QEMU_BIN_DIR/$c"
  elif [[ -x "$BASELINE/qemu/bin/$c" ]]; then
    printf '%s\n' "$BASELINE/qemu/bin/$c"
  elif command -v "$c" >/dev/null 2>&1; then
    command -v "$c"
  else
    printf '%s\n' "$c"
  fi
}

# 目标布局：所有目标统一为 build/targets/<target>/ 对称隔离布局。
_target_root="$GNU_LFS_ROOT/build/targets/$LFS_TARGET_NAME"
export LFS="$_target_root/lfs"
export LFS_SRC="$_target_root/src"
export LFS_BUILD="$_target_root/lfs-build"
export LFS_STAMPS="$_target_root/lfs-stamps"
export LFS_LOGS_DIR="$LOGS_ROOT/targets/$LFS_TARGET_NAME/lfs"
export TEST_LOGS_DIR="$LOGS_ROOT/targets/$LFS_TARGET_NAME/tests"
export TARGET_STAGES_FILE="$GNU_LFS_ROOT/config/targets/$LFS_TARGET_NAME/lfs-stages.tsv"
unset _target_root

export LFS_TGT="$TARGET_TRIPLET"
export LFS_SOURCES="$LFS_PACKAGES"
export LFS_TOOLS="$LFS/tools"
export PATH="$LFS_TOOLS/bin:$PATH"
export LC_ALL=POSIX
export LANG=POSIX
export PYTHONDONTWRITEBYTECODE=1
unset CROSS_COMPILE ARCH PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR \
  CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LIBRARY_PATH
# 目标侧 QEMU 用户态/系统态（linx64 为 vendor 基线，其它目标为宿主 qemu-*）。
export QEMU_BIN_DIR
export QEMU_USER="$(resolve_cmd "$TARGET_QEMU_USER")"
export QEMU_SYSTEM="$(resolve_cmd "$TARGET_QEMU_SYSTEM")"
export QEMU_USER_STATIC="$(resolve_cmd "$TARGET_QEMU_USER_STATIC")"
export TARGET_QEMU_USER="$QEMU_USER"
export TARGET_QEMU_SYSTEM="$QEMU_SYSTEM"
export TARGET_QEMU_USER_STATIC="$QEMU_USER_STATIC"
# 编译并发自适应宿主 CPU 核心数（支持 JOBS / MAX_JOBS 覆盖）。
export MAKEFLAGS="-j$JOBS"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1767225600}" # 2026-01-01
export TMPDIR="$TMP_ROOT"
export TMP="$TMP_ROOT"
export TEMP="$TMP_ROOT"
umask 022

export LOGS_ROOT
mkdir -p "$LFS" "$LFS_SRC" "$LFS_BUILD" "$LFS_TOOLS" "$LFS_STAMPS" \
  "$LFS_LOGS_DIR" "$TEST_LOGS_DIR" "$TMP_ROOT"

if [[ -d "$GNU_LFS_ROOT/build/targets" && -f "$GNU_LFS_ROOT/scripts/relocate-workspace.sh" ]] && \
   [[ "$(cat "$GNU_LFS_ROOT/build/.relocated-workspace" 2>/dev/null || true)" != "$WORKSPACE" ]]; then
  RELOCATE_QUIET=1 bash "$GNU_LFS_ROOT/scripts/relocate-workspace.sh" --quiet
fi

# 策略护栏：临时目录必须在 $WORKSPACE/tmp 下。
if [[ "$TMP_ROOT" != "$WORKSPACE/tmp" ]]; then
  echo "ERROR: TMP_ROOT=$TMP_ROOT，必须是 \$WORKSPACE/tmp" >&2; exit 1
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
die() { log "ERROR: $*" >&2; exit 1; }
require_file() { [[ -f "$1" ]] || die "missing file: $1"; }
require_dir()  { [[ -d "$1" ]] || die "missing dir: $1"; }
require_exec() { [[ -x "$1" ]] || die "missing executable: $1"; }

# QEMU 系统测试/启动冒烟串行锁与可选负载门限（见 qemu-test-lock.sh）。
# shellcheck source=../qemu-test-lock.sh
source "$GNU_LFS_ROOT/scripts/qemu-test-lock.sh"
# shellcheck source=../qemu-boot-retry.sh
source "$GNU_LFS_ROOT/scripts/qemu-boot-retry.sh"

# 应用目标内核补丁集（官方源码 + 补丁模式）。首次应用后写 marker，
# 避免后续阶段对新增 arch/linx 文件重复判定。补丁集目录由 target.env
# 的 TARGET_KERNEL_PATCH_DIR 指定；未设置时不自动打补丁。
lfs_apply_kernel_patchset() {
  local root="$1"
  local patch_dir="${TARGET_KERNEL_PATCH_DIR:-}"
  [[ -n "$patch_dir" && -d "$patch_dir" ]] || return 0
  if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
    log "MANUAL_DEV=1: using hand-maintained kernel source (skip patchset)"
    return 0
  fi
  local marker="$root/.linx-kernel-patchset-${TARGET_KERNEL_VERSION}.applied"
  if [[ -f "$marker" ]] && grep -q '^config LINX_DEBUG$' "$root/arch/linx/Kconfig.debug" 2>/dev/null; then
    return 0
  fi
  local patch_file base
  for patch_file in "$patch_dir"/*.patch; do
    [[ -e "$patch_file" ]] || continue
    base="$(basename "$patch_file")"
    if patch -Np1 --dry-run -d "$root" <"$patch_file" >/dev/null 2>&1; then
      log "applying kernel patch $base"
      patch -Np1 -d "$root" <"$patch_file"
    elif patch -R -Np1 --dry-run -d "$root" <"$patch_file" >/dev/null 2>&1; then
      log "already applied: $base"
    elif [[ "$base" == 0001-linx-arch.patch && -f "$root/arch/linx/Kconfig" ]]; then
      log "already present: arch/linx"
    else
      die "kernel patch does not apply: $patch_file"
    fi
  done
  # patch(1) 不保留新文件的可执行位；恢复 vDSO/工具脚本权限。
  if [[ -d "$root/arch/linx" ]]; then
    find "$root/arch/linx" -type f \( -name '*.sh' -o -name '*.py' \) -exec chmod 0755 {} +
  fi
  if [[ -d "$root/tools/linxisa" ]]; then
    find "$root/tools/linxisa" -type f \( -name '*.sh' -o -name '*.py' \) -exec chmod 0755 {} +
  fi
  touch "$marker"
}

# 确保完整内核源码树可用：按 TARGET_KERNEL_BASE_VERSION（缺省为
# TARGET_KERNEL_VERSION）从只读 13.1 包池解包到 src/targets/<t>/...，
# 再按 TARGET_KERNEL_PATCH_DIR 应用目标补丁集。
lfs_ensure_kernel_source() {
  local root="$1"
  if [[ -f "$root/Makefile" && -f "$root/arch/Kconfig" && \
        -f "$root/arch/x86/ras/Kconfig" && -f "$root/Documentation/Kconfig" && \
        -f "$root/samples/Kconfig" && -f "$root/samples/rust/Kconfig" && \
        -f "$root/samples/damon/Kconfig" ]]; then
    lfs_apply_kernel_patchset "$root"
    return 0
  fi
  case "$root" in
    "$TARGET_SRC_ROOT"/*) ;;
    *) die "kernel root must be under $TARGET_SRC_ROOT (got $root)" ;;
  esac
  if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
    die "manual kernel source missing: $root"
  fi
  local base_version="${TARGET_KERNEL_BASE_VERSION:-$TARGET_KERNEL_VERSION}"
  local tarball="$LFS_SOURCES/linux-${base_version}.tar.xz"
  local parent_dir extracted
  require_file "$tarball"
  parent_dir="$(dirname "$root")"
  mkdir -p "$parent_dir"
  log "extracting $(basename "$tarball") -> $root"
  rm -rf "$root"
  tar -xf "$tarball" -C "$parent_dir"
  extracted="$parent_dir/linux-${base_version}"
  [[ -d "$extracted" ]] || die "unexpected tarball layout: $tarball"
  if [[ "$extracted" != "$root" ]]; then
    mv "$extracted" "$root"
  fi
  [[ -f "$root/Makefile" ]] || die "kernel source incomplete: $root"
  lfs_apply_kernel_patchset "$root"
}

# LFS 书中的包解压到 $LFS_SRC/<name>；只允许从 13.1 包池取源码。
extract_tarball() {
  local tarball="$1"
  local name
  name="$(basename "$tarball")"
  name="${name%.tar.xz}"; name="${name%.tar.gz}"; name="${name%.tar.bz2}"
  name="${name%.tar}"
  if [[ "${MANUAL_DEV:-0}" == "1" && -d "$GNU_LFS_ROOT/src/$name" ]]; then
    if [[ -L "$LFS_SRC/$name" || ! -e "$LFS_SRC/$name" ]]; then
      ln -sfn "$GNU_LFS_ROOT/src/$name" "$LFS_SRC/$name"
    fi
    log "MANUAL_DEV=1: using hand-maintained source $GNU_LFS_ROOT/src/$name"
    return 0
  fi
  if [[ -d "$LFS_SRC/$name" ]]; then
    log "reusing $LFS_SRC/$name"
    return 0
  fi
  require_file "$LFS_SOURCES/$tarball"
  log "extracting $tarball"
  tar -xf "$LFS_SOURCES/$tarball" -C "$LFS_SRC"
  [[ -d "$LFS_SRC/$name" ]] || die "unexpected tarball layout: $tarball"
}

# Resolve a target-aware config.sub (including linx64 support when
# TARGET_HAS_LINX_OVERLAY=1), falling back to extracting directly from the
# official binutils tarball if no extracted binutils tree exists (e.g. on
# mainstream targets or after clean-target).
lfs_resolve_config_sub() {
  local ref="$TARGET_CONFIG_SUB_REF"
  if [[ ! -f "$ref" ]]; then
    ref="$TARGET_SRC_ROOT/binutils-${BINUTILS_VERSION}/config.sub"
  fi
  if [[ ! -f "$ref" ]]; then
    ref="$LFS_SRC/binutils-${BINUTILS_VERSION}/config.sub"
  fi
  if [[ ! -f "$ref" && "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 && \
        -f "$GNU_LFS_ROOT/src/targets/linx64/binutils-${BINUTILS_VERSION}/config.sub" ]]; then
    ref="$GNU_LFS_ROOT/src/targets/linx64/binutils-${BINUTILS_VERSION}/config.sub"
  fi
  if [[ ! -f "$ref" ]]; then
    ref="$LFS_BUILD/.ref-config.sub"
    if [[ ! -f "$ref" ]]; then
      local tarball="$LFS_SOURCES/binutils-${BINUTILS_VERSION}.tar.xz"
      require_file "$tarball"
      mkdir -p "$LFS_BUILD"
      tar -xOf "$tarball" "binutils-${BINUTILS_VERSION}/config.sub" >"$ref"
    fi
    if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]] && ! grep -q '| linx64 ' "$ref"; then
      python3 - "$ref" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
txt = p.read_text(encoding="utf-8")
needle = "\t\t\t| lm32 \\\n"
add = "\t\t\t| linx32 \\\n\t\t\t| linx64 \\\n"
assert needle in txt, f"unexpected config.sub format in {p}"
p.write_text(txt.replace(needle, needle + add, 1), encoding="utf-8")
PY
    fi
    chmod +x "$ref"
  fi
  require_file "$ref"
  printf '%s\n' "$ref"
}

# Resolve config.guess using the same hierarchy and official tarball fallback.
lfs_resolve_config_guess() {
  local ref="" cand
  for cand in \
    "$(dirname "$TARGET_CONFIG_SUB_REF")/config.guess" \
    "$TARGET_SRC_ROOT/binutils-${BINUTILS_VERSION}/config.guess" \
    "$LFS_SRC/binutils-${BINUTILS_VERSION}/config.guess"; do
    if [[ -f "$cand" ]]; then
      ref="$cand"
      break
    fi
  done
  if [[ -z "$ref" ]]; then
    ref="$LFS_BUILD/.ref-config.guess"
    if [[ ! -f "$ref" ]]; then
      local tarball="$LFS_SOURCES/binutils-${BINUTILS_VERSION}.tar.xz"
      require_file "$tarball"
      mkdir -p "$LFS_BUILD"
      tar -xOf "$tarball" "binutils-${BINUTILS_VERSION}/config.guess" >"$ref"
    fi
    chmod +x "$ref"
  fi
  require_file "$ref"
  printf '%s\n' "$ref"
}

# Older autotools tarballs do not know linx64 (and some do not know the
# LFS cross triplets).  Reuse the patched config.sub from the binutils tree.
lfs_use_config_sub() {
  local dir="$1"
  local ref
  ref="$(lfs_resolve_config_sub)"
  cp "$ref" "$dir/config.sub"
  # Link-style config.sub files use a project-provided "config.sub" in
  # nested dirs such as build-aux/config.sub, build-aux/m4-autogen/config.sub,
  # conftools/config.sub, etc.
  if [[ -f "$ref" && -x "$ref" ]]; then
    while IFS= read -r -d '' sub; do
      cp "$ref" "$sub"
    done < <(find "$dir" -mindepth 2 -type f -name config.sub -print0 2>/dev/null)
  fi
  return 0
}
# Linx 阶段脚本便捷别名。
lfs_use_linx_config_sub() { lfs_use_config_sub "$@"; }

# 应用补丁序列：先应用 <TARGET_PATCH_DIR>/<component>，后应用 patches/common/<component>。
# 每个补丁：可正向 dry-run -> 应用；可反向 dry-run -> 已应用；否则失败。
# 可选第三个参数为要跳过的补丁文件名（供阶段脚本单独预处理特定补丁）。
lfs_apply_patches() {
  local comp="$1" srcdir="$2" exclude="${3:-}"
  if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
    log "MANUAL_DEV=1: using hand-maintained source (skip patches: $comp)"
    return 0
  fi
  local dir patch_file
  # 先应用目标专属补丁，再应用跨目标公共补丁（公共补丁若已被目标补丁覆盖，
  # 反向 dry-run 会判定“已应用”；例如 linx64 的 0001-linx-skeleton 已包含
  # common/gcc 的 libstdc++ 修复）。
  for dir in "$TARGET_PATCH_DIR/$comp" "$GNU_LFS_ROOT/patches/common/$comp"; do
    [[ -d "$dir" ]] || continue
    for patch_file in "$dir"/*.patch; do
      [[ -e "$patch_file" ]] || continue
      if [[ -n "$exclude" && "$(basename "$patch_file")" == "$exclude" ]]; then
        continue
      fi
      if patch -Np1 --dry-run -d "$srcdir" <"$patch_file" >/dev/null 2>&1; then
        log "applying $(basename "$patch_file")"
        patch -Np1 -d "$srcdir" <"$patch_file"
      elif patch -R -Np1 --dry-run -d "$srcdir" <"$patch_file" >/dev/null 2>&1; then
        log "already applied: $(basename "$patch_file")"
      else
        die "patch does not apply: $patch_file"
      fi
    done
  done
}

# 带“整序列已应用”标记的补丁应用（用于存在重叠补丁的组件，如 gcc）。
lfs_apply_patches_marked() {
  local comp="$1" srcdir="$2" marker="$3"
  if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
    log "MANUAL_DEV=1: using hand-maintained source (skip patches: $comp)"
    return 0
  fi
  if [[ -f "$marker" ]]; then
    log "$comp patch series already applied: $marker"
    return 0
  fi
  lfs_apply_patches "$comp" "$srcdir"
  touch "$marker"
}

# Build a simple chapter-6 autotools package with the pass1 cross compiler.
# usage: lfs_build_simple_pkg NAME TARBALL SRCDIR [configure args...]
# The package is installed into $LFS and marked with chapter06-NAME.done.
lfs_build_simple_pkg() {
  local name="$1" tarball="$2" srcdir="$3"
  shift 3
  local stamp="$LFS_STAMPS/chapter06-$name.done"
  if [[ -f "$stamp" ]]; then
    log "already done: $stamp"
    return 0
  fi

  extract_tarball "$tarball"
  local src="$LFS_SRC/$srcdir"
  require_dir "$src"
  lfs_use_config_sub "$src"

  local build="$LFS_BUILD/$name"
  rm -rf "$build"
  mkdir -p "$build"
  cd "$build"

  local triplet
  triplet="$TARGET_BUILD_TRIPLET"

  log "configure $name (host=$LFS_TGT)"
  CC="$LFS_TGT-gcc" CXX="$LFS_TGT-g++" \
  CFLAGS="${CFLAGS--O2 -fPIC}" \
  LDFLAGS="${LDFLAGS--pie}" \
  ac_cv_c_stack_direction=-1 \
  sv_cv_stack_direction=-1 \
  sv_cv_stack_direction_msg="grows down" \
  gl_cv_func_strcasecmp_works=yes \
  gl_cv_func_getopt_posix=yes \
  gl_cv_func_getopt_gnu=yes \
  "$src/configure" \
    --prefix=/usr \
    --host="$LFS_TGT" \
    --build="$triplet" \
    "$@"

  log "build $name"
  make -j"$JOBS"
  log "install $name into $LFS"
  make -j1 DESTDIR="$LFS" install

  touch "$stamp"
}
