#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从剔除全部异构预编译二进制后的锁定 LinxISA/qemu 源码树 + patches/targets/linx64/qemu/0000..0009
#          出发，使用 LLVM-Toolchain 5-ISA Clang/LLD 从汇编源码 vdso.S 构建主流四架构 vdso.so，并一次性编译生成
#          五指令集全部 10 个模拟器（vendor/qemu/bin/qemu-{linx64,x86_64,aarch64,riscv64,loongarch64} 与
#          qemu-system-{linx64,x86_64,aarch64,riscv64,loongarch64}）及 x86 引导 optionrom。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "usage: 60-build-qemu.sh [--force]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

QEMU_BASE="$BOOT_REPO/emulator/qemu"
QEMU_WORK="$BOOT_WORK/src/qemu-multiisa"
QEMU_BUILD="$BOOT_WORK/build/qemu-multiisa"
LOG="$BOOT_LOG_DIR/60-qemu.log"

QEMU_BINS=(
  qemu-linx64 qemu-x86_64 qemu-aarch64 qemu-riscv64 qemu-loongarch64
  qemu-system-linx64 qemu-system-x86_64 qemu-system-aarch64 qemu-system-riscv64 qemu-system-loongarch64
)

require_file "$QEMU_BASE/configure"
require_exec "$LLVM_BIN/clang"
require_exec "$LLVM_BIN/ld.lld"

all_present=1
for qb in "${QEMU_BINS[@]}"; do
  [[ -x "$BASELINE/qemu/bin/$qb" ]] || { all_present=0; break; }
done

if (( FORCE == 0 && all_present == 1 )); then
  log "[60] reusing existing 10x MultiISA MultiISA-QEMU QEMU binaries in $BASELINE/qemu/bin (use --force to rebuild)"
else
  rm -rf "$QEMU_WORK" "$QEMU_BUILD"
  mkdir -p "$QEMU_WORK" "$QEMU_BUILD" "$BASELINE/qemu/bin" "$BASELINE/qemu/share/qemu"
  tar -C "$QEMU_BASE" --exclude='.git' -cf - . | tar -C "$QEMU_WORK" -xf -
  purge_qemu_foreign_blobs "$QEMU_WORK"

  leftover_blobs="$(find "$QEMU_WORK/linux-user" -name 'vdso*.so' | wc -l)"
  (( leftover_blobs == 0 )) || die "found $leftover_blobs foreign prebuilt vdso blobs remaining in $QEMU_WORK"

  qemu_patches=()
  for qp in "$ROOT"/patches/targets/linx64/qemu/*.patch; do
    [[ -f "$qp" ]] && qemu_patches+=("$qp")
  done
  apply_patch_series "qemu-multiisa" "$QEMU_WORK" "${qemu_patches[@]}"

  log "[60] exporting 4-ISA Linux UAPI headers for self-contained vdso.S assembly"
  LINUX_UAPI_SRC="$BOOT_REPO/kernel/linux"
  require_file "$LINUX_UAPI_SRC/Makefile"
  VDSO_UAPI="$BOOT_WORK/build/vdso-uapi"
  rm -rf "$VDSO_UAPI"
  for karch in x86 arm64 riscv loongarch; do
    mkdir -p "$VDSO_UAPI/$karch"
    make -C "$LINUX_UAPI_SRC" O="$VDSO_UAPI/$karch" ARCH="$karch" \
      HOSTCC=cc HOSTCXX=c++ -j"$BOOTSTRAP_JOBS" headers \
      >>"$LOG" 2>&1 || { tail -n 50 "$LOG" >&2; die "UAPI headers ($karch) for vdso failed; see $LOG"; }
  done

  log "[60] compiling 4-ISA linux-user vdso*.so purely from vdso.S assembly via LLVM-Toolchain Clang/LLD"
  CLANG="$LLVM_BIN/clang"
  LLD="$LLVM_BIN/ld.lld"
  COMMON_VDSO_LDFLAGS=(-nostdlib -shared -Wl,-h,linux-vdso.so.1 -Wl,--build-id=sha1 -Wl,--hash-style=both)

  "$CLANG" --target=x86_64-unknown-linux-gnu -nostdinc -isystem "$VDSO_UAPI/x86/usr/include" \
    -fuse-ld="$LLD" "${COMMON_VDSO_LDFLAGS[@]}" \
    -Wl,-T,"$QEMU_WORK/linux-user/x86_64/vdso.ld" \
    "$QEMU_WORK/linux-user/x86_64/vdso.S" -o "$QEMU_WORK/linux-user/x86_64/vdso.so"

  "$CLANG" --target=aarch64-unknown-linux-gnu -nostdinc -isystem "$VDSO_UAPI/arm64/usr/include" \
    -fuse-ld="$LLD" "${COMMON_VDSO_LDFLAGS[@]}" \
    -Wl,-z,max-page-size=4096 -Wl,-T,"$QEMU_WORK/linux-user/aarch64/vdso.ld" \
    "$QEMU_WORK/linux-user/aarch64/vdso.S" -o "$QEMU_WORK/linux-user/aarch64/vdso-le.so"
  "$CLANG" --target=aarch64_be-unknown-linux-gnu -nostdinc -isystem "$VDSO_UAPI/arm64/usr/include" \
    -fuse-ld="$LLD" "${COMMON_VDSO_LDFLAGS[@]}" \
    -Wl,-z,max-page-size=4096 -Wl,-T,"$QEMU_WORK/linux-user/aarch64/vdso.ld" \
    "$QEMU_WORK/linux-user/aarch64/vdso.S" -o "$QEMU_WORK/linux-user/aarch64/vdso-be.so"

  "$CLANG" --target=riscv32-unknown-linux-gnu -march=rv32g -mabi=ilp32d -fuse-ld="$LLD" -fpic \
    -nostdinc -isystem "$VDSO_UAPI/riscv/usr/include" \
    -I"$QEMU_WORK/linux-user/riscv" "${COMMON_VDSO_LDFLAGS[@]}" \
    -Wl,-T,"$QEMU_WORK/linux-user/riscv/vdso.ld" \
    "$QEMU_WORK/linux-user/riscv/vdso.S" -o "$QEMU_WORK/linux-user/riscv/vdso-32.so"
  "$CLANG" --target=riscv64-unknown-linux-gnu -march=rv64g -mabi=lp64d -fuse-ld="$LLD" -fpic \
    -nostdinc -isystem "$VDSO_UAPI/riscv/usr/include" \
    -I"$QEMU_WORK/linux-user/riscv" "${COMMON_VDSO_LDFLAGS[@]}" \
    -Wl,-T,"$QEMU_WORK/linux-user/riscv/vdso.ld" \
    "$QEMU_WORK/linux-user/riscv/vdso.S" -o "$QEMU_WORK/linux-user/riscv/vdso-64.so"

  "$CLANG" --target=loongarch64-unknown-linux-gnu -fuse-ld="$LLD" -fpic \
    -nostdinc -isystem "$VDSO_UAPI/loongarch/usr/include" \
    -I"$QEMU_WORK/linux-user/loongarch64" "${COMMON_VDSO_LDFLAGS[@]}" \
    -Wl,-z,max-page-size=4096 \
    -Wl,-T,"$QEMU_WORK/linux-user/loongarch64/vdso.ld" \
    "$QEMU_WORK/linux-user/loongarch64/vdso.S" -o "$QEMU_WORK/linux-user/loongarch64/vdso.so"

  QEMU_CFG_ENV=()
  if [[ -d "$BASELINE/qemu/model/linx" ]]; then
    QEMU_CFG_ENV+=("LINX_MODEL_INCLUDE=$BASELINE/qemu/model")
  fi

  TARGET_LIST="linx64-softmmu,x86_64-softmmu,aarch64-softmmu,riscv64-softmmu,loongarch64-softmmu,linx64-linux-user,x86_64-linux-user,aarch64-linux-user,riscv64-linux-user,loongarch64-linux-user"
  log "[60] configuring MultiISA-QEMU MultiISA QEMU 10.2.50 ($TARGET_LIST, --disable-install-blobs)"
  (
    cd "$QEMU_BUILD"
    env "${QEMU_CFG_ENV[@]}" \
      "$QEMU_WORK/configure" \
        --prefix=/usr/local \
        "--target-list=$TARGET_LIST" \
        --extra-cflags="-ffile-prefix-map=$WORKSPACE=. -ffile-prefix-map=$BOOT_WORK=." \
        --extra-cxxflags="-ffile-prefix-map=$WORKSPACE=. -ffile-prefix-map=$BOOT_WORK=." \
        --enable-plugins \
        --disable-download \
        --disable-install-blobs \
        --disable-docs \
        --disable-werror \
        --disable-sdl \
        --disable-spice \
        --disable-brlapi \
        --disable-libusb \
        --disable-vde \
        --disable-blkio \
        --disable-capstone
  ) >"$LOG" 2>&1 || { tail -n 60 "$LOG" >&2; die "QEMU configure failed; see $LOG"; }

  log "[60] building 10x QEMU emulators & pure-source optionroms (-j$BOOTSTRAP_JOBS)"
  ninja -C "$QEMU_BUILD" -j "$BOOTSTRAP_JOBS" "${QEMU_BINS[@]}" \
    >>"$LOG" 2>&1 || { tail -n 80 "$LOG" >&2; die "QEMU ninja build failed; see $LOG"; }

  if [[ -f "$QEMU_BUILD/pc-bios/optionrom/Makefile" ]]; then
    make -C "$QEMU_BUILD/pc-bios/optionrom" -j "$BOOTSTRAP_JOBS" \
      >>"$LOG" 2>&1 || { tail -n 60 "$LOG" >&2; die "QEMU x86 optionrom build failed; see $LOG"; }
  fi

  for bin in "${QEMU_BINS[@]}"; do
    require_exec "$QEMU_BUILD/$bin"
    cp -f "$QEMU_BUILD/$bin" "$BASELINE/qemu/bin/$bin"
    strip --strip-debug "$BASELINE/qemu/bin/$bin" 2>/dev/null || true
  done

  if [[ -d "$QEMU_BUILD/pc-bios/optionrom" ]]; then
    for rom in "$QEMU_BUILD"/pc-bios/optionrom/*.bin; do
      [[ -f "$rom" ]] && cp -f "$rom" "$BASELINE/qemu/share/qemu/$(basename "$rom")"
    done
  fi
  if [[ -d "$QEMU_WORK/pc-bios/keymaps" ]]; then
    rm -rf "$BASELINE/qemu/share/qemu/keymaps"
    cp -a "$QEMU_WORK/pc-bios/keymaps" "$BASELINE/qemu/share/qemu/keymaps"
  fi
  cp -f "$QEMU_BASE/COPYING" "$BASELINE/qemu/COPYING"
fi

HELLO_ELF="$BASELINE/hello/hello-linx64.elf"
if [[ -f "$HELLO_ELF" ]]; then
  hello_out="$(timeout --signal=TERM --kill-after=5s 30s "$BASELINE/qemu/bin/qemu-linx64" "$HELLO_ELF" 2>&1)" || {
    printf '%s\n' "$hello_out" >&2
    die "MultiISA-QEMU qemu-linx64 user-mode smoke test failed"
  }
  [[ "$hello_out" == *"Hello, Linx!"* ]] || die "unexpected hello output: $hello_out"
  log "[60] smoke test PASS: qemu-linx64 -> 'Hello, Linx!'"
fi

if [[ -f "$VMLINUX" && -f "$PROOF_INITRD" ]]; then
  SYS_LOG="$BOOT_LOG_DIR/60-qemu-system-smoke.log"
  : >"$SYS_LOG"
  set +e
  env \
    "LINX_DEBUG_PC_WATCH=0x10000,0x10002" \
    "LINX_DEBUG_PC_WATCH_HIT_LIMIT=1" \
    "LINX_DEBUG_PC_WATCH_PRINT=1" \
    timeout --signal=TERM --kill-after=5s 90s \
    "$BASELINE/qemu/bin/qemu-system-linx64" \
      -nographic -monitor none -machine virt -m 512M -smp 1 \
      -kernel "$VMLINUX" \
      -initrd "$PROOF_INITRD" \
      -append 'lpj=1000000 loglevel=1 console=ttyS0 panic=-1' \
      -bios none </dev/null >"$SYS_LOG" 2>&1
  set -e
  grep -Fq 'linx_pc_watch: pc=0x10000' "$SYS_LOG" || { tail -n 40 "$SYS_LOG" >&2; die "Baseline-Kernel+MultiISA-QEMU system smoke missed pc=0x10000"; }
  grep -Fq 'linx_pc_watch: pc=0x10002' "$SYS_LOG" || { tail -n 40 "$SYS_LOG" >&2; die "Baseline-Kernel+MultiISA-QEMU system smoke missed pc=0x10002"; }
  log "[60] smoke test PASS: qemu-system-linx64 booted Baseline-Kernel vmlinux to userspace pc=0x10000/0x10002"
fi

log "[60] MultiISA-QEMU ready (10x MultiISA emulators, zero foreign prebuilt blobs): $BASELINE/qemu/bin"
