#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从 LinxISA/llvm-project 锁定源码 + patches/bootstrap/llvm/0001..0002-*.patch
#          编译生成支持五指令集（X86;AArch64;RISCV;LoongArch + LinxISA）且原生开启 Linx DWARF4
#          调试段输出的 LLVM-Toolchain（vendor/llvm/：Clang/LLD/LLVM-MC 23 工具链与内置头文件）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "usage: 20-build-llvm.sh [--force]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

LLVM_SRC="$BOOT_REPO/compiler/llvm"
LLVM_BUILD="$BOOT_WORK/build/llvm-23"
LLVM_DEST="$BASELINE/llvm"
LOG="$BOOT_LOG_DIR/20-llvm.log"

REQUIRED_EXECS=(
  clang clang-23 clang++ clang-cpp clang-cl
  lld ld.lld ld64.lld lld-link wasm-ld
  llvm-ar llvm-ranlib llvm-mc llvm-nm
  llvm-objcopy llvm-strip llvm-objdump
  llvm-readobj llvm-readelf
  clang-tblgen llvm-tblgen llvm-min-tblgen
)

check_llvm_capabilities() {
  [[ -x "$LLVM_DEST/bin/clang" && -d "$LLVM_DEST/lib/clang/23/include" ]] || return 1
  local probe_dir
  probe_dir="$(mktemp -d "$TMP_ROOT/llvm-cap-probe.XXXXXX")"
  printf 'int f(int x){return x+1;}\n' >"$probe_dir/p.c"
  local ok=0
  if "$LLVM_DEST/bin/clang" --target=linx64-unknown-linux-gnu -fintegrated-as -g -gdwarf-4 -c "$probe_dir/p.c" -o "$probe_dir/linx.o" >/dev/null 2>&1 && \
     "$LLVM_DEST/bin/llvm-readelf" -SW "$probe_dir/linx.o" 2>/dev/null | grep -q '\.debug_info' && \
     "$LLVM_DEST/bin/clang" --target=riscv64-unknown-linux-gnu -c "$probe_dir/p.c" -o "$probe_dir/rv.o" >/dev/null 2>&1 && \
     "$LLVM_DEST/bin/clang" --target=loongarch64-unknown-linux-gnu -c "$probe_dir/p.c" -o "$probe_dir/la.o" >/dev/null 2>&1; then
    ok=1
  fi
  rm -rf "$probe_dir"
  (( ok == 1 ))
}

if (( FORCE == 0 )); then
  all_ok=1
  for t in "${REQUIRED_EXECS[@]}"; do
    [[ -x "$LLVM_DEST/bin/$t" ]] || { all_ok=0; break; }
  done
  if (( all_ok )) && check_llvm_capabilities; then
    log "[20] reusing existing 5-ISA DWARF4-capable LLVM-Toolchain LLVM toolchain in $LLVM_DEST (use --force to rebuild)"
    exit 0
  fi
fi

require_file "$LLVM_SRC/llvm/CMakeLists.txt"
llvm_patches=()
for lp in "$ROOT"/patches/bootstrap/llvm/*.patch; do
  [[ -f "$lp" ]] && llvm_patches+=("$lp")
done
(( ${#llvm_patches[@]} >= 2 )) || die "missing bootstrap LLVM patches in patches/bootstrap/llvm/"
apply_patch_series "llvm-project" "$LLVM_SRC" "${llvm_patches[@]}"

LLVM_TARGETS="X86;AArch64;RISCV;LoongArch"

if (( FORCE )); then
  rm -rf "$LLVM_BUILD"
fi
mkdir -p "$LLVM_BUILD"

log "[20] configuring LLVM/Clang/LLD 23 (targets=${LLVM_TARGETS}+LinxISA, link_jobs=1, build_jobs=$BOOTSTRAP_JOBS)"
cmake -S "$LLVM_SRC/llvm" -B "$LLVM_BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  '-DLLVM_ENABLE_PROJECTS=clang;lld' \
  "-DLLVM_TARGETS_TO_BUILD=$LLVM_TARGETS" \
  -DLLVM_EXPERIMENTAL_TARGETS_TO_BUILD=LinxISA \
  -DLLVM_DEFAULT_TARGET_TRIPLE=linx64-unknown-linux-gnu \
  -DLLVM_PARALLEL_LINK_JOBS=1 \
  -DLLVM_APPEND_VC_REV=ON \
  -DLLVM_ENABLE_ZSTD=OFF \
  -DLLVM_INCLUDE_TESTS=OFF \
  -DLLVM_INCLUDE_BENCHMARKS=OFF \
  -DLLVM_INCLUDE_EXAMPLES=OFF \
  -DLLVM_INCLUDE_DOCS=OFF \
  >"$LOG" 2>&1 || { tail -n 60 "$LOG" >&2; die "LLVM cmake configure failed; see $LOG"; }

BUILD_TARGETS=(
  clang lld llvm-ar llvm-ranlib llvm-nm llvm-strip llvm-readobj llvm-readelf
  llvm-objdump llvm-mc llvm-objcopy clang-tblgen llvm-tblgen llvm-min-tblgen
  clang-resource-headers
)

log "[20] building LLVM/Clang/LLD 23 (--parallel $BOOTSTRAP_JOBS, see $LOG)"
cmake --build "$LLVM_BUILD" --parallel "$BOOTSTRAP_JOBS" --target "${BUILD_TARGETS[@]}" \
  >>"$LOG" 2>&1 || { tail -n 80 "$LOG" >&2; die "LLVM build failed; see $LOG"; }

log "[20] staging LLVM-Toolchain into $LLVM_DEST"
rm -rf "$LLVM_DEST"
mkdir -p "$LLVM_DEST/bin" "$LLVM_DEST/lib/clang/23"

REAL_BINS=(
  clang-23 lld llvm-ar llvm-mc llvm-nm llvm-objcopy llvm-objdump llvm-readobj
  clang-tblgen llvm-tblgen llvm-min-tblgen
)
for b in "${REAL_BINS[@]}"; do
  require_exec "$LLVM_BUILD/bin/$b"
  cp -f "$LLVM_BUILD/bin/$b" "$LLVM_DEST/bin/$b"
  strip --strip-debug "$LLVM_DEST/bin/$b" 2>/dev/null || true
done

if [[ -f "$LLVM_BUILD/bin/llvm-lit" ]]; then
  cp -f "$LLVM_BUILD/bin/llvm-lit" "$LLVM_DEST/bin/llvm-lit"
  sed -i "s|$WORKSPACE|@WORKSPACE@|g" "$LLVM_DEST/bin/llvm-lit" 2>/dev/null || true
fi

ln -sfn clang-23 "$LLVM_DEST/bin/clang"
ln -sfn clang-23 "$LLVM_DEST/bin/clang++"
ln -sfn clang-23 "$LLVM_DEST/bin/clang-cpp"
ln -sfn clang-23 "$LLVM_DEST/bin/clang-cl"
ln -sfn lld "$LLVM_DEST/bin/ld.lld"
ln -sfn lld "$LLVM_DEST/bin/ld64.lld"
ln -sfn lld "$LLVM_DEST/bin/lld-link"
ln -sfn lld "$LLVM_DEST/bin/wasm-ld"
ln -sfn llvm-ar "$LLVM_DEST/bin/llvm-ranlib"
ln -sfn llvm-readobj "$LLVM_DEST/bin/llvm-readelf"
ln -sfn llvm-objcopy "$LLVM_DEST/bin/llvm-strip"

require_dir "$LLVM_BUILD/lib/clang/23/include"
cp -a "$LLVM_BUILD/lib/clang/23/include" "$LLVM_DEST/lib/clang/23/include"
cp -f "$LLVM_SRC/llvm/LICENSE.TXT" "$LLVM_DEST/LICENSE"

for t in "${REQUIRED_EXECS[@]}"; do
  require_exec "$LLVM_DEST/bin/$t"
done
check_llvm_capabilities || die "built LLVM failed 5-ISA or Linx DWARF4 .debug_info capability check"

ver_line="$("$LLVM_DEST/bin/clang" --version | head -n 1)"
log "[20] LLVM-Toolchain ready (5-ISA + DWARF4 enabled): $ver_line"
