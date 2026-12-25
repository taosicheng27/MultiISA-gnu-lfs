#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 构建静态 qemu-linx64（linx64-linux-user），用于 binfmt_misc/chroot。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "usage: build-qemu-static.sh [--force]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

QEMU_BASE_SRC="${QEMU_BASE_SRC:-$GNU_LFS/src/targets/linx64/qemu-linx}"
QEMU_WORK_SRC="${QEMU_WORK_SRC:-$GNU_LFS/src/targets/linx64/qemu-linx}"
BUILD="$GNU_LFS/build/targets/linx64/host/qemu-static"
STATIC_SRC="$TMP_ROOT/qemu-static-src"
LOG="$LOGS_ROOT/qemu-static.log"
mkdir -p "$BUILD" "$LOGS_ROOT"

STATIC_ALL_READY=0
if [[ -x "$BUILD/qemu-linx64" && -x "$BUILD/qemu-aarch64-static" && \
      -x "$BUILD/qemu-riscv64-static" && -x "$BUILD/qemu-loongarch64-static" ]]; then
  STATIC_ALL_READY=1
fi

if (( STATIC_ALL_READY == 1 && FORCE == 0 )); then
  log "reusing existing static user QEMUs in $BUILD (use --force to rebuild)"
else
  # 基线只读：复制到工作树后再打 patches/targets/linx64/qemu/*.patch（幂等）。
  if [[ ! -d "$QEMU_WORK_SRC" ]]; then
    [[ "$QEMU_BASE_SRC" != "$QEMU_WORK_SRC" ]] || die "QEMU source missing: $QEMU_WORK_SRC"
    log "copying QEMU source to $QEMU_WORK_SRC"
    mkdir -p "$(dirname "$QEMU_WORK_SRC")"
    cp -a "$QEMU_BASE_SRC" "$QEMU_WORK_SRC"
  fi
  # Patch 0003 and 0004 overlap in target/linx/cpu.c; use a series marker
  # for idempotence rather than per-patch reverse detection.
  if [[ "${MANUAL_DEV:-0}" == "1" ]]; then
    log "MANUAL_DEV=1: skip QEMU patch series, build hand-maintained $QEMU_WORK_SRC"
  else
  QEMU_PATCH_MARKER="$QEMU_WORK_SRC/.linx-qemu-patches-applied"
  if [[ ! -f "$QEMU_PATCH_MARKER" ]]; then
    for qemu_patch in "$TARGET_PATCH_DIR"/qemu/*.patch; do
      [[ -e "$qemu_patch" ]] || continue
      if patch -Np1 --dry-run -d "$QEMU_WORK_SRC" <"$qemu_patch" >/dev/null 2>&1; then
        log "applying $(basename "$qemu_patch")"
        patch -Np1 -d "$QEMU_WORK_SRC" <"$qemu_patch"
      elif patch -R -Np1 --dry-run -d "$QEMU_WORK_SRC" <"$qemu_patch" >/dev/null 2>&1; then
        log "already applied: $(basename "$qemu_patch")"
      else
        die "qemu patch does not apply: $qemu_patch"
      fi
    done
    touch "$QEMU_PATCH_MARKER"
  else
    log "qemu patch series already applied: $QEMU_PATCH_MARKER"
    # Newer Linx patches added after the marker was created (e.g. 0006 gdbstub).
    if [[ ! -f "$QEMU_WORK_SRC/target/linx/gdbstub.c" &&
          -f "$TARGET_PATCH_DIR/qemu/0006-linx-gdbstub.patch" ]]; then
      log "applying 0006-linx-gdbstub.patch"
      patch -Np1 -d "$QEMU_WORK_SRC" <"$TARGET_PATCH_DIR/qemu/0006-linx-gdbstub.patch"
    fi
    # Newer Linx patches added after the marker was created (e.g. 0007
    # gdbstub breakpoint over block headers).
    if ! grep -q 'len == 2 && hw == 0xc02c' "$QEMU_WORK_SRC/target/linx/helper.c" &&
       [[ -f "$TARGET_PATCH_DIR/qemu/0007-linx-gdbstub-breakpoint-bstart.patch" ]]; then
      log "applying 0007-linx-gdbstub-breakpoint-bstart.patch"
      patch -Np1 -d "$QEMU_WORK_SRC" <"$TARGET_PATCH_DIR/qemu/0007-linx-gdbstub-breakpoint-bstart.patch"
    fi
    # Newer Linx patch: resume breakpoint traps at EBARG_TPC and recover ICALL
    # targets lost across context switches for debugger software single-step.
    if ! grep -q 'linx_recover_icall_target' "$QEMU_WORK_SRC/target/linx/helper.c" &&
       [[ -f "$TARGET_PATCH_DIR/qemu/0008-linx-debugger-resume-pc-and-icall-target.patch" ]]; then
      log "applying 0008-linx-debugger-resume-pc-and-icall-target.patch"
      patch -Np1 -d "$QEMU_WORK_SRC" <"$TARGET_PATCH_DIR/qemu/0008-linx-debugger-resume-pc-and-icall-target.patch"
    fi
    # Linx L4: boot the ELF kernel from MBR partition 1 of vd0 when -kernel is
    # omitted (virt disk boot ROM), and allow -append for that boot path.
    if ! grep -q 'linx_load_elf_disk' "$QEMU_WORK_SRC/hw/linx/virt.c" &&
       [[ -f "$TARGET_PATCH_DIR/qemu/0009-linx-disk-boot.patch" ]]; then
      log "applying 0009-linx-disk-boot.patch"
      patch -Np1 -d "$QEMU_WORK_SRC" <"$TARGET_PATCH_DIR/qemu/0009-linx-disk-boot.patch"
    fi
  fi
  fi

  # Stage an isolated source copy in $TMP_ROOT so src/targets/linx64/qemu-linx
  # remains 100% blob-free while assembling pure-source vdso*.so for non-x86 user targets.
  rm -rf "$STATIC_SRC"
  mkdir -p "$STATIC_SRC"
  tar -C "$QEMU_WORK_SRC" --exclude='.git' -cf - . | tar -C "$STATIC_SRC" -xf -

  CLANG="$LLVM_BIN/clang"
  LLD="$LLVM_BIN/ld.lld"
  require_exec "$CLANG"
  require_exec "$LLD"
  VDSO_UAPI="$TMP_ROOT/qemu-static-vdso-uapi"
  rm -rf "$VDSO_UAPI"
  UAPI_KERNEL_SRC="$KERNEL_SRC"
  if [[ ! -f "$UAPI_KERNEL_SRC/arch/arm64/Makefile" && -f "$TMP_ROOT/linx-bootstrap/linx-isa/kernel/linux/Makefile" ]]; then
    UAPI_KERNEL_SRC="$TMP_ROOT/linx-bootstrap/linx-isa/kernel/linux"
  elif [[ ! -f "$UAPI_KERNEL_SRC/arch/arm64/Makefile" ]]; then
    mkdir -p "$TMP_ROOT/qemu-static-kheaders"
    tar -xf "$LFS_PACKAGES/linux-${MAINSTREAM_KERNEL_VERSION}.tar.xz" -C "$TMP_ROOT/qemu-static-kheaders"
    UAPI_KERNEL_SRC="$TMP_ROOT/qemu-static-kheaders/linux-${MAINSTREAM_KERNEL_VERSION}"
  fi
  for karch in arm64 riscv loongarch; do
    mkdir -p "$VDSO_UAPI/$karch"
    make -C "$UAPI_KERNEL_SRC" O="$VDSO_UAPI/$karch" ARCH="$karch" \
      HOSTCC=cc HOSTCXX=c++ -j"$JOBS" headers >/dev/null 2>&1
  done
  COMMON_VDSO_LDFLAGS=(-nostdlib -shared -Wl,-h,linux-vdso.so.1 -Wl,--build-id=sha1 -Wl,--hash-style=both)
  "$CLANG" --target=aarch64-unknown-linux-gnu -nostdinc -isystem "$VDSO_UAPI/arm64/usr/include" \
    -fuse-ld="$LLD" "${COMMON_VDSO_LDFLAGS[@]}" -Wl,-z,max-page-size=4096 \
    -Wl,-T,"$STATIC_SRC/linux-user/aarch64/vdso.ld" \
    "$STATIC_SRC/linux-user/aarch64/vdso.S" -o "$STATIC_SRC/linux-user/aarch64/vdso-le.so"
  "$CLANG" --target=aarch64_be-unknown-linux-gnu -nostdinc -isystem "$VDSO_UAPI/arm64/usr/include" \
    -fuse-ld="$LLD" "${COMMON_VDSO_LDFLAGS[@]}" -Wl,-z,max-page-size=4096 \
    -Wl,-T,"$STATIC_SRC/linux-user/aarch64/vdso.ld" \
    "$STATIC_SRC/linux-user/aarch64/vdso.S" -o "$STATIC_SRC/linux-user/aarch64/vdso-be.so"
  "$CLANG" --target=riscv32-unknown-linux-gnu -march=rv32g -mabi=ilp32d -fuse-ld="$LLD" -fpic \
    -nostdinc -isystem "$VDSO_UAPI/riscv/usr/include" -I"$STATIC_SRC/linux-user/riscv" \
    "${COMMON_VDSO_LDFLAGS[@]}" -Wl,-T,"$STATIC_SRC/linux-user/riscv/vdso.ld" \
    "$STATIC_SRC/linux-user/riscv/vdso.S" -o "$STATIC_SRC/linux-user/riscv/vdso-32.so"
  "$CLANG" --target=riscv64-unknown-linux-gnu -march=rv64g -mabi=lp64d -fuse-ld="$LLD" -fpic \
    -nostdinc -isystem "$VDSO_UAPI/riscv/usr/include" -I"$STATIC_SRC/linux-user/riscv" \
    "${COMMON_VDSO_LDFLAGS[@]}" -Wl,-T,"$STATIC_SRC/linux-user/riscv/vdso.ld" \
    "$STATIC_SRC/linux-user/riscv/vdso.S" -o "$STATIC_SRC/linux-user/riscv/vdso-64.so"
  "$CLANG" --target=loongarch64-unknown-linux-gnu -fuse-ld="$LLD" -fpic \
    -nostdinc -isystem "$VDSO_UAPI/loongarch/usr/include" -I"$STATIC_SRC/linux-user/loongarch64" \
    "${COMMON_VDSO_LDFLAGS[@]}" -Wl,-z,max-page-size=4096 \
    -Wl,-T,"$STATIC_SRC/linux-user/loongarch64/vdso.ld" \
    "$STATIC_SRC/linux-user/loongarch64/vdso.S" -o "$STATIC_SRC/linux-user/loongarch64/vdso.so"

  STATIC_TARGETS="linx64-linux-user,aarch64-linux-user,riscv64-linux-user,loongarch64-linux-user"
  log "configuring static user QEMUs ($STATIC_TARGETS) in $BUILD"
  rm -rf "$BUILD"
  mkdir -p "$BUILD"
  (
    cd "$BUILD"
    "$STATIC_SRC/configure" \
        "--target-list=$STATIC_TARGETS" \
        --static \
        --disable-download \
        --disable-install-blobs \
        --disable-docs \
        --disable-werror \
        --disable-gtk \
        --disable-sdl \
        --disable-vnc \
        --disable-spice \
        --disable-opengl \
        --disable-curses \
        --disable-brlapi \
        --disable-libudev \
        --disable-libusb \
        --disable-seccomp
  ) >"$LOG" 2>&1 || {
    tail -n 40 "$LOG" >&2
    die "configure failed; see $LOG"
  }
  # QEMU configure writes werror=true into config-meson.cross when a .git
  # entry exists, which overrides --disable-werror for the regenerated
  # meson rules.  Keep -Werror off for this bring-up tree.
  if grep -q '^werror = true$' "$BUILD/config-meson.cross" 2>/dev/null; then
    sed -i 's/^werror = true$/werror = false/' "$BUILD/config-meson.cross"
    (cd "$BUILD" && pyvenv/bin/meson --internal regenerate "$STATIC_SRC" .)       >>"$LOG" 2>&1 || die "meson regenerate failed; see $LOG"
  fi

  log "building static qemu-{linx64,aarch64,riscv64,loongarch64}"
  if ! ninja -C "$BUILD" -j "$JOBS" qemu-linx64 qemu-aarch64 qemu-riscv64 qemu-loongarch64 >>"$LOG" 2>&1; then
    tail -n 60 "$LOG" >&2
    die "ninja failed; see $LOG"
  fi
  for arch in aarch64 riscv64 loongarch64; do
    require_exec "$BUILD/qemu-$arch"
    ln -sfn "qemu-$arch" "$BUILD/qemu-$arch-static"
  done
  ln -sfn "qemu-linx64" "$BUILD/qemu-linx64-static"
  rm -rf "$STATIC_SRC" "$VDSO_UAPI" "$TMP_ROOT/qemu-static-kheaders"
fi

require_exec "$BUILD/qemu-linx64"
file_out="$(file "$BUILD/qemu-linx64")"
printf '%s\n' "$file_out"
if [[ "$file_out" != *"statically linked"* && "$file_out" != *"static-pie linked"* ]]; then
  warn "qemu-linx64 does not look static; binfmt 'F' registration may fail"
fi

# 构建产物：host/qemu-static/qemu-linx64（不创建额外链接；如需路径使用该文件本身）。

HELLO="$BASELINE/hello/hello-linx64.elf"
if [[ -f "$HELLO" ]]; then
  out="$("$BUILD/qemu-linx64" "$HELLO" 2>&1)" || {
    printf '%s\n' "$out" >&2
    die "static qemu failed to run $HELLO"
  }
  printf '%s\n' "$out"
  [[ "$out" == *"Hello, Linx!"* ]] || die "unexpected hello output"
  log "static qemu-linx64 OK: $BUILD/qemu-linx64"
else
  warn "hello ELF missing; skipped runtime check: $HELLO"
fi
