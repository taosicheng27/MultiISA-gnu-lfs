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

# 若已通过 ./bootstrap.sh 具备 vendor/qemu/bin/ 下的 10 个模拟器，而 build/host/qemu-11.2.0
# 尚未初始化，则自动建立规范目录链接与纯源码固件 bundle，保证双模式引导开箱即用。
sync_qemu_unified_bundle_from_vendor() {
  if [[ ! -x "$QEMU_BIN_DIR/qemu-linx64" && -x "$BASELINE/qemu/bin/qemu-linx64" ]]; then
    mkdir -p "$QEMU_BIN_DIR/qemu-bundle/usr/local/share"
    local qb rel_bin rel_share
    for qb in qemu-x86_64 qemu-aarch64 qemu-riscv64 qemu-loongarch64 qemu-linx64 \
              qemu-system-x86_64 qemu-system-aarch64 qemu-system-riscv64 \
              qemu-system-loongarch64 qemu-system-linx64; do
      if [[ -x "$BASELINE/qemu/bin/$qb" && ! -x "$QEMU_BIN_DIR/$qb" ]]; then
        rel_bin="$(realpath --relative-to="$QEMU_BIN_DIR" "$BASELINE/qemu/bin/$qb")"
        ln -sfn "$rel_bin" "$QEMU_BIN_DIR/$qb"
      fi
    done
    if [[ -d "$BASELINE/qemu/share/qemu" ]]; then
      rel_share="$(realpath --relative-to="$QEMU_BIN_DIR/qemu-bundle/usr/local/share" "$BASELINE/qemu/share/qemu")"
      ln -sfn "$rel_share" "$QEMU_BIN_DIR/qemu-bundle/usr/local/share/qemu"
      ln -sfn "$rel_share" "$QEMU_BIN_DIR/qemu-bundle/usr/local/share/qemu-firmware"
    fi
  fi
}
sync_qemu_unified_bundle_from_vendor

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

QEMU_USER="$(resolve_cmd "$TARGET_QEMU_USER")"
QEMU_SYSTEM="$(resolve_cmd "$TARGET_QEMU_SYSTEM")"
QEMU_USER_STATIC="$(resolve_cmd "$TARGET_QEMU_USER_STATIC")"
export QEMU_BIN_DIR QEMU_USER QEMU_SYSTEM QEMU_USER_STATIC
export TARGET_QEMU_USER="$QEMU_USER" TARGET_QEMU_SYSTEM="$QEMU_SYSTEM"
export TARGET_QEMU_USER_STATIC="$QEMU_USER_STATIC"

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

# 彻底剔除 QEMU 源码树中的异构预编译固件、ROM 与异构 linux-user vDSO 二进制。
purge_qemu_foreign_blobs() {
  local qdir="$1"
  require_dir "$qdir"
  local removed=0 f
  while IFS= read -r -d '' f; do
    rm -f "$f"
    removed=$((removed + 1))
  done < <(
    find "$qdir/linux-user" -type f -name 'vdso*.so' -print0 2>/dev/null || true
    find "$qdir/pc-bios" -maxdepth 2 -type f \( \
      -name '*.bin' -o -name '*.rom' -o -name '*.img' -o -name '*.lid' \
      -o -name '*.ndrv' -o -name '*.bz2' -o -name '*.dtb' -o -name '*.ico' \
      -o -name '*.bmp' -o -name '*.rsrc' -o -name 'openbios-*' \
      -o -name 'palcode-*' -o -name 'u-boot*' \
    \) -print0 2>/dev/null || true
  )
  (( removed == 0 )) || log "purged $removed foreign prebuilt blob files from $qdir"

  python3 - "$qdir" <<'PY'
import pathlib, sys

qdir = pathlib.Path(sys.argv[1])

m_root = qdir / "meson.build"
if m_root.is_file():
    txt = m_root.read_text(encoding="utf-8")
    old = "    unpack_edk2_blobs = bzip2.found()"
    new = "    unpack_edk2_blobs = get_option('install_blobs') and bzip2.found()"
    if old in txt and new not in txt:
        m_root.write_text(txt.replace(old, new, 1), encoding="utf-8")

m_dtb = qdir / "pc-bios/dtb/meson.build"
if m_dtb.is_file():
    txt = m_dtb.read_text(encoding="utf-8")
    old = "else\n    install_data(dtbs, install_dir: qemu_datadir / 'dtb')"
    new = "elif get_option('install_blobs')\n    install_data(dtbs, install_dir: qemu_datadir / 'dtb')"
    if old in txt and new not in txt:
        m_dtb.write_text(txt.replace(old, new, 1), encoding="utf-8")

pci_c = qdir / "hw/pci/pci.c"
if pci_c.is_file():
    txt = pci_c.read_text(encoding="utf-8")
    old = "    if (!pdev->romfile || !strlen(pdev->romfile)) {\n        return;\n    }"
    new = (
        "    if (!pdev->romfile || !strlen(pdev->romfile)) {\n"
        "        return;\n"
        "    }\n"
        "    if (is_default_rom) {\n"
        "        g_autofree char *default_rom_path =\n"
        "            qemu_find_file(QEMU_FILE_TYPE_BIOS, pdev->romfile);\n"
        "        if (!default_rom_path && get_image_size(pdev->romfile, NULL) < 0) {\n"
        "            g_clear_pointer(&pdev->romfile, g_free);\n"
        "            return;\n"
        "        }\n"
        "    }"
    )
    if old in txt and "default_rom_path" not in txt:
        pci_c.write_text(txt.replace(old, new, 1), encoding="utf-8")

gen_vdso = qdir / "linux-user/gen-vdso-elfn.c.inc"
if gen_vdso.is_file():
    txt = gen_vdso.read_text(encoding="utf-8")
    old = (
        "            case PT_LOPROC + 3:\n"
        "                if (ehdr->e_machine == EM_PPC64) {\n"
        "                    break;  /* DT_PPC64_OPT: integer bitmask */\n"
        "                }\n"
        "                goto do_default;"
    )
    new = (
        "            case PT_LOPROC + 1:\n"
        "                if (ehdr->e_machine == EM_AARCH64) {\n"
        "                    break;  /* DT_AARCH64_BTI_PLT: flag */\n"
        "                }\n"
        "                goto do_default;\n\n"
        "            case PT_LOPROC + 3:\n"
        "                if (ehdr->e_machine == EM_PPC64 || ehdr->e_machine == EM_AARCH64) {\n"
        "                    break;  /* DT_PPC64_OPT / DT_AARCH64_PAC_PLT */\n"
        "                }\n"
        "                goto do_default;"
    )
    if old in txt and "DT_AARCH64_BTI_PLT" not in txt:
        gen_vdso.write_text(txt.replace(old, new, 1), encoding="utf-8")

lu_meson = qdir / "linux-user/meson.build"
if lu_meson.is_file():
    txt = lu_meson.read_text(encoding="utf-8")
    old = """subdir('aarch64')
subdir('alpha')
subdir('arm')
subdir('hexagon')
subdir('hppa')
subdir('i386')
subdir('loongarch64')
subdir('m68k')
subdir('microblaze')
subdir('mips64')
subdir('mips')
subdir('or1k')
subdir('ppc')
subdir('riscv')
subdir('s390x')
subdir('sh4')
subdir('sparc')
subdir('x86_64')
subdir('xtensa')"""
    new = """foreach _lu_dir, _lu_targets : {
  'aarch64': ['aarch64-linux-user', 'aarch64_be-linux-user'],
  'alpha': ['alpha-linux-user'],
  'arm': ['arm-linux-user', 'armeb-linux-user'],
  'hexagon': ['hexagon-linux-user'],
  'hppa': ['hppa-linux-user'],
  'i386': ['i386-linux-user'],
  'loongarch64': ['loongarch64-linux-user'],
  'm68k': ['m68k-linux-user'],
  'microblaze': ['microblaze-linux-user', 'microblazeel-linux-user'],
  'mips64': ['mips64-linux-user', 'mips64el-linux-user', 'mipsn32-linux-user', 'mipsn32el-linux-user'],
  'mips': ['mips-linux-user', 'mipsel-linux-user'],
  'or1k': ['or1k-linux-user'],
  'ppc': ['ppc-linux-user', 'ppc64-linux-user', 'ppc64le-linux-user'],
  'riscv': ['riscv32-linux-user', 'riscv64-linux-user'],
  's390x': ['s390x-linux-user'],
  'sh4': ['sh4-linux-user', 'sh4eb-linux-user'],
  'sparc': ['sparc-linux-user', 'sparc32plus-linux-user', 'sparc64-linux-user'],
  'x86_64': ['x86_64-linux-user'],
  'xtensa': ['xtensa-linux-user', 'xtensaeb-linux-user'],
}
  foreach _t : _lu_targets
    if _t in target_dirs
      subdir(_lu_dir)
      break
    endif
  endforeach
endforeach"""
    if old in txt and "_lu_targets" not in txt:
        lu_meson.write_text(txt.replace(old, new, 1), encoding="utf-8")
PY
}

# 使用 5-ISA LLVM Clang/LLD 从汇编源码 vdso.S 纯源码生成主流四架构 linux-user vdso*.so。
compile_pure_source_qemu_vdsos() {
  local qdir="$1"
  local log_file="${2:-$LOGS_ROOT/qemu-vdso-build.log}"
  require_dir "$qdir/linux-user"
  require_exec "$LLVM_BIN/clang"
  require_exec "$LLVM_BIN/ld.lld"

  local linux_uapi_src="$KERNEL_SRC"
  local temp_linux_dir=""
  if [[ ! -f "$linux_uapi_src/Makefile" || ! -d "$linux_uapi_src/arch/riscv/include" ]]; then
    if [[ -f "$TMP_ROOT/linx-bootstrap/linx-isa/kernel/linux/Makefile" ]]; then
      linux_uapi_src="$TMP_ROOT/linx-bootstrap/linx-isa/kernel/linux"
    else
      require_file "$LFS_PACKAGES/linux-${MAINSTREAM_KERNEL_VERSION}.tar.xz"
      temp_linux_dir="$(mktemp -d "$TMP_ROOT/qemu-vdso-linux.XXXXXX")"
      tar -xf "$LFS_PACKAGES/linux-${MAINSTREAM_KERNEL_VERSION}.tar.xz" -C "$temp_linux_dir"
      linux_uapi_src="$temp_linux_dir/linux-${MAINSTREAM_KERNEL_VERSION}"
    fi
  fi

  local vdso_uapi
  vdso_uapi="$(mktemp -d "$TMP_ROOT/qemu-vdso-uapi.XXXXXX")"
  local karch
  for karch in x86 arm64 riscv loongarch; do
    mkdir -p "$vdso_uapi/$karch"
    make -C "$linux_uapi_src" O="$vdso_uapi/$karch" ARCH="$karch" \
      HOSTCC=cc HOSTCXX=c++ -j"$BOOTSTRAP_JOBS" headers >>"$log_file" 2>&1 \
      || { rm -rf "$vdso_uapi" "$temp_linux_dir"; die "UAPI headers ($karch) for vdso failed; see $log_file"; }
  done
  [[ -z "$temp_linux_dir" ]] || rm -rf "$temp_linux_dir"

  local clang="$LLVM_BIN/clang"
  local lld="$LLVM_BIN/ld.lld"
  local -a common_ldflags=(-nostdlib -shared -Wl,-h,linux-vdso.so.1 -Wl,--build-id=sha1 -Wl,--hash-style=both)

  "$clang" --target=x86_64-unknown-linux-gnu -nostdinc -isystem "$vdso_uapi/x86/usr/include" \
    -fuse-ld="$lld" "${common_ldflags[@]}" \
    -Wl,-T,"$qdir/linux-user/x86_64/vdso.ld" \
    "$qdir/linux-user/x86_64/vdso.S" -o "$qdir/linux-user/x86_64/vdso.so"

  "$clang" --target=aarch64-unknown-linux-gnu -nostdinc -isystem "$vdso_uapi/arm64/usr/include" \
    -fuse-ld="$lld" "${common_ldflags[@]}" \
    -Wl,-z,max-page-size=4096 -Wl,-T,"$qdir/linux-user/aarch64/vdso.ld" \
    "$qdir/linux-user/aarch64/vdso.S" -o "$qdir/linux-user/aarch64/vdso-le.so"
  "$clang" --target=aarch64_be-unknown-linux-gnu -nostdinc -isystem "$vdso_uapi/arm64/usr/include" \
    -fuse-ld="$lld" "${common_ldflags[@]}" \
    -Wl,-z,max-page-size=4096 -Wl,-T,"$qdir/linux-user/aarch64/vdso.ld" \
    "$qdir/linux-user/aarch64/vdso.S" -o "$qdir/linux-user/aarch64/vdso-be.so"

  "$clang" --target=riscv32-unknown-linux-gnu -march=rv32g -mabi=ilp32d -fuse-ld="$lld" -fpic \
    -nostdinc -isystem "$vdso_uapi/riscv/usr/include" \
    -I"$qdir/linux-user/riscv" "${common_ldflags[@]}" \
    -Wl,-T,"$qdir/linux-user/riscv/vdso.ld" \
    "$qdir/linux-user/riscv/vdso.S" -o "$qdir/linux-user/riscv/vdso-32.so"
  "$clang" --target=riscv64-unknown-linux-gnu -march=rv64g -mabi=lp64d -fuse-ld="$lld" -fpic \
    -nostdinc -isystem "$vdso_uapi/riscv/usr/include" \
    -I"$qdir/linux-user/riscv" "${common_ldflags[@]}" \
    -Wl,-T,"$qdir/linux-user/riscv/vdso.ld" \
    "$qdir/linux-user/riscv/vdso.S" -o "$qdir/linux-user/riscv/vdso-64.so"

  "$clang" --target=loongarch64-unknown-linux-gnu -fuse-ld="$lld" -fpic \
    -nostdinc -isystem "$vdso_uapi/loongarch/usr/include" \
    -I"$qdir/linux-user/loongarch64" "${common_ldflags[@]}" \
    -Wl,-z,max-page-size=4096 \
    -Wl,-T,"$qdir/linux-user/loongarch64/vdso.ld" \
    "$qdir/linux-user/loongarch64/vdso.S" -o "$qdir/linux-user/loongarch64/vdso.so"

  rm -rf "$vdso_uapi"
}

clean_qemu_temp_vdsos() {
  local qdir="$1"
  [[ -d "$qdir/linux-user" ]] || return 0
  find "$qdir/linux-user" -type f -name 'vdso*.so' -delete 2>/dev/null || true
}

# 确保统一 QEMU 11.2.0 纯源码工作树已展开、剔除全部异构二进制并应用 0001..0008 补丁（幂等）。
ensure_qemu_11_2_0_source() {
  local src="${1:-${QEMU_WORK_SRC:-$QEMU_SRC}}"
  if [[ ! -d "$src" ]]; then
    require_file "$QEMU_SRC_TAR"
    log "extracting $QEMU_SRC_TAR -> $src"
    mkdir -p "$(dirname "$src")" "$TMP_ROOT"
    local extract_tmp top
    extract_tmp="$(mktemp -d "$TMP_ROOT/qemu-src.XXXXXX")"
    tar -xf "$QEMU_SRC_TAR" -C "$extract_tmp"
    top="$(find "$extract_tmp" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    [[ -n "$top" ]] || die "cannot find top-level directory in $QEMU_SRC_TAR"
    mv "$top" "$src"
    rm -rf "$extract_tmp"
  fi
  purge_qemu_foreign_blobs "$src"

  # 离线构建需要 libfdt 子项目源码（当宿主未装 libfdt-dev 时由锁定 dtc 树提供）。
  if [[ ! -f "$src/subprojects/dtc/meson.build" ]]; then
    local dtc_cand=""
    for cand in "$TMP_ROOT/linx-bootstrap/linx-isa/emulator/qemu/subprojects/dtc" \
                "$GNU_LFS_ROOT/src/targets/linx64/qemu-linx/subprojects/dtc"; do
      if [[ -f "$cand/meson.build" ]]; then
        dtc_cand="$cand"
        break
      fi
    done
    if [[ -n "$dtc_cand" ]]; then
      mkdir -p "$src/subprojects/dtc"
      tar -C "$dtc_cand" --exclude='.git' -cf - . | tar -C "$src/subprojects/dtc" -xf -
      log "staged pure-source dtc subproject into $src/subprojects/dtc"
    fi
  fi

  if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
    log "MANUAL_DEV=1: skip QEMU Linx patch series, build hand-maintained $src"
    return 0
  fi
  local marker="$src/.linx-qemu-11.2.0-patches-applied"
  local -a qpatches=()
  local qp
  for qp in "$QEMU_PATCH_DIR"/*.patch; do
    [[ -f "$qp" ]] && qpatches+=("$qp")
  done
  (( ${#qpatches[@]} > 0 )) || die "missing QEMU 11.2.0 patches in $QEMU_PATCH_DIR"
  apply_patch_series "qemu-11.2.0" "$src" "${qpatches[@]}"
  touch "$marker"
  [[ -f "$src/target/linx/cpu.c" ]] || die "QEMU Linx source incomplete: $src"
}

# shellcheck source=./qemu-test-lock.sh
source "$GNU_LFS_ROOT/scripts/qemu-test-lock.sh"
# shellcheck source=./qemu-boot-retry.sh
source "$GNU_LFS_ROOT/scripts/qemu-boot-retry.sh"
