#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 构建静态 qemu-<target>（<target>-linux-user），用于 binfmt_misc/chroot（100% 零预编译二进制）。
# 用法：
#   build-qemu-static.sh [--target <t> | --all] [--force]
#   （不指定 --target 时默认依次确保五指令集全部静态 qemu-<t> 就绪）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

EXPLICIT_TARGET=""
BUILD_ALL=0
FORCE=0
_args=("$@")
for ((_i = 0; _i < ${#_args[@]}; _i++)); do
  case "${_args[_i]}" in
    --target)
      EXPLICIT_TARGET="${_args[_i + 1]:-}"
      [[ -n "$EXPLICIT_TARGET" ]] || { echo "--target requires a value" >&2; exit 2; }
      export LFS_TARGET_NAME="$EXPLICIT_TARGET"
      _i=$((_i + 1))
      ;;
    --all) BUILD_ALL=1 ;;
    --force) FORCE=1 ;;
    -h|--help)
      echo "usage: build-qemu-static.sh [--target <t> | --all] [--force]"
      exit 0
      ;;
    *) echo "unknown argument: ${_args[_i]}" >&2; exit 2 ;;
  esac
done
unset _args _i

if [[ -z "$EXPLICIT_TARGET" ]]; then
  # shellcheck source=./00-env.sh
  source "$ROOT/scripts/00-env.sh"
  QEMU_WORK_SRC="${QEMU_WORK_SRC:-$QEMU_SRC}"
  ALL_TARGETS=(x86_64 aarch64 riscv64 loongarch64 linx64)
  need_any=0
  for t in "${ALL_TARGETS[@]}"; do
    b="$ROOT/build/targets/$t/host/qemu-static/qemu-$t"
    if (( FORCE )) || [[ ! -x "$b" ]] || ! "$b" --version 2>/dev/null | grep -q "version 11\.2\.0"; then
      need_any=1
      break
    fi
  done
  if (( need_any )); then
    ensure_qemu_11_2_0_source "$QEMU_WORK_SRC"
    BUILD_TMP="$TMP_ROOT/qemu-static-build-all"
    LOG="$LOGS_ROOT/qemu-static.log"
    rm -rf "$BUILD_TMP"
    mkdir -p "$BUILD_TMP" "$LOGS_ROOT"
    trap 'clean_qemu_temp_vdsos "$QEMU_WORK_SRC"' EXIT
    : >"$LOG"
    compile_pure_source_qemu_vdsos "$QEMU_WORK_SRC" "$LOG"
    QEMU_CFG_ENV=()
    if [[ -d "$BASELINE/qemu/model/linx" ]]; then
      QEMU_CFG_ENV+=("LINX_MODEL_INCLUDE=$BASELINE/qemu/model")
    fi
    log "configuring 5-ISA static linux-user QEMU 11.2.0 in $BUILD_TMP (JOBS=$JOBS)"
    (
      cd "$BUILD_TMP"
      env "${QEMU_CFG_ENV[@]}" \
        "$QEMU_WORK_SRC/configure" \
          --target-list="x86_64-linux-user,aarch64-linux-user,riscv64-linux-user,loongarch64-linux-user,linx64-linux-user" \
          --static \
          --extra-cflags="-ffile-prefix-map=$WORKSPACE=. -ffile-prefix-map=$BUILD_TMP=." \
          --disable-download \
          --disable-install-blobs \
          --disable-docs \
          --disable-werror \
          --disable-system \
          --disable-tools \
          --disable-guest-agent \
          --disable-plugins \
          --disable-capstone \
          --disable-debug-info
    ) >>"$LOG" 2>&1 || { tail -n 40 "$LOG" >&2; die "5-ISA static QEMU configure failed; see $LOG"; }
    if grep -q '^werror = true$' "$BUILD_TMP/config-meson.cross" 2>/dev/null; then
      sed -i 's/^werror = true$/werror = false/' "$BUILD_TMP/config-meson.cross"
      (cd "$BUILD_TMP" && pyvenv/bin/meson --internal regenerate "$QEMU_WORK_SRC" .) \
        >>"$LOG" 2>&1 || die "meson regenerate failed; see $LOG"
    fi
    log "building 5-ISA static linux-user QEMU 11.2.0 (-j$JOBS)"
    ninja -C "$BUILD_TMP" -j "$JOBS" qemu-x86_64 qemu-aarch64 qemu-riscv64 qemu-loongarch64 qemu-linx64 \
      >>"$LOG" 2>&1 || { tail -n 60 "$LOG" >&2; die "5-ISA static QEMU ninja failed; see $LOG"; }
    clean_qemu_temp_vdsos "$QEMU_WORK_SRC"
    trap - EXIT
    for t in "${ALL_TARGETS[@]}"; do
      dest_dir="$ROOT/build/targets/$t/host/qemu-static"
      rm -rf "$dest_dir"
      mkdir -p "$dest_dir"
      require_exec "$BUILD_TMP/qemu-$t"
      cp -f "$BUILD_TMP/qemu-$t" "$dest_dir/qemu-$t"
      strip --strip-debug "$dest_dir/qemu-$t" 2>/dev/null || true
    done
    rm -rf "$BUILD_TMP"
  fi
  for t in "${ALL_TARGETS[@]}"; do
    bash "$0" --target "$t"
  done
  exit 0
fi

# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

QEMU_WORK_SRC="${QEMU_WORK_SRC:-$QEMU_SRC}"
QEMU_USER_TARGET="${TARGET_NAME}-linux-user"
QEMU_BIN_NAME="qemu-${TARGET_NAME}"
BUILD="$TARGET_HOST_BUILD_ROOT/qemu-static"
if [[ "$TARGET_NAME" == linx64 ]]; then
  LOG="$LOGS_ROOT/qemu-static.log"
else
  LOG="$LOGS_ROOT/qemu-static-${TARGET_NAME}.log"
fi
mkdir -p "$BUILD" "$LOGS_ROOT"

if [[ -x "$BUILD/$QEMU_BIN_NAME" ]] && (( FORCE == 0 )) && \
   "$BUILD/$QEMU_BIN_NAME" --version 2>/dev/null | grep -q "version 11\.2\.0"; then
  log "reusing existing static 11.2.0 $BUILD/$QEMU_BIN_NAME (use --force to rebuild)"
else
  ensure_qemu_11_2_0_source "$QEMU_WORK_SRC"
  BUILD_TMP="$TMP_ROOT/qemu-static-build-${TARGET_NAME}"
  rm -rf "$BUILD_TMP" "$BUILD"
  mkdir -p "$BUILD_TMP" "$BUILD"

  trap 'clean_qemu_temp_vdsos "$QEMU_WORK_SRC"' EXIT
  : >"$LOG"
  if [[ "$TARGET_NAME" != linx64 ]]; then
    compile_pure_source_qemu_vdsos "$QEMU_WORK_SRC" "$LOG"
  fi

  QEMU_CFG_ENV=()
  if [[ -d "$BASELINE/qemu/model/linx" ]]; then
    QEMU_CFG_ENV+=("LINX_MODEL_INCLUDE=$BASELINE/qemu/model")
  fi

  log "configuring static $QEMU_BIN_NAME in $BUILD_TMP (source $QEMU_WORK_SRC)"
  (
    cd "$BUILD_TMP"
    env "${QEMU_CFG_ENV[@]}" \
      "$QEMU_WORK_SRC/configure" \
        --target-list="$QEMU_USER_TARGET" \
        --static \
        --extra-cflags="-ffile-prefix-map=$WORKSPACE=. -ffile-prefix-map=$BUILD_TMP=." \
        --disable-download \
        --disable-install-blobs \
        --disable-docs \
        --disable-werror \
        --disable-system \
        --disable-tools \
        --disable-guest-agent \
        --disable-plugins \
        --disable-capstone \
        --disable-debug-info
  ) >>"$LOG" 2>&1 || {
    tail -n 40 "$LOG" >&2
    die "QEMU static configure ($TARGET_NAME) failed; see $LOG"
  }

  if grep -q '^werror = true$' "$BUILD_TMP/config-meson.cross" 2>/dev/null; then
    sed -i 's/^werror = true$/werror = false/' "$BUILD_TMP/config-meson.cross"
    (cd "$BUILD_TMP" && pyvenv/bin/meson --internal regenerate "$QEMU_WORK_SRC" .) \
      >>"$LOG" 2>&1 || die "meson regenerate failed; see $LOG"
  fi

  log "building $QEMU_BIN_NAME (static, -j$JOBS)"
  if ! ninja -C "$BUILD_TMP" -j "$JOBS" "$QEMU_BIN_NAME" >>"$LOG" 2>&1; then
    tail -n 60 "$LOG" >&2
    die "ninja ($QEMU_BIN_NAME) failed; see $LOG"
  fi

  clean_qemu_temp_vdsos "$QEMU_WORK_SRC"
  trap - EXIT

  require_exec "$BUILD_TMP/$QEMU_BIN_NAME"
  cp -f "$BUILD_TMP/$QEMU_BIN_NAME" "$BUILD/$QEMU_BIN_NAME"
  strip --strip-debug "$BUILD/$QEMU_BIN_NAME" 2>/dev/null || true
  rm -rf "$BUILD_TMP"
fi

require_exec "$BUILD/$QEMU_BIN_NAME"
file_out="$(file "$BUILD/$QEMU_BIN_NAME")"
printf '%s\n' "$file_out"
if [[ "$file_out" != *"statically linked"* && "$file_out" != *"static-pie linked"* ]]; then
  warn "$QEMU_BIN_NAME does not look static; binfmt 'F' registration may fail"
fi

if [[ "$TARGET_NAME" == linx64 ]]; then
  HELLO="$BASELINE/hello/hello-linx64.elf"
  if [[ -f "$HELLO" ]]; then
    out="$("$BUILD/$QEMU_BIN_NAME" "$HELLO" 2>&1)" || {
      printf '%s\n' "$out" >&2
      die "static qemu failed to run $HELLO"
    }
    printf '%s\n' "$out"
    [[ "$out" == *"Hello, Linx!"* ]] || die "unexpected hello output"
    log "static $QEMU_BIN_NAME OK: $BUILD/$QEMU_BIN_NAME"
  else
    warn "hello ELF missing; skipped runtime check: $HELLO"
  fi
else
  log "static $QEMU_BIN_NAME OK: $BUILD/$QEMU_BIN_NAME"
fi
