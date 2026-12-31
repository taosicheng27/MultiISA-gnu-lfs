#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Unified QEMU 11.2.0 canonical path contract check.
#
# Canonical layout:
#   dynamic system/user : $QEMU_BIN_DIR/qemu-system-<arch>, qemu-<arch>
#                         (build/host/qemu-11.2.0, built by build-qemu-unified.sh)
#   static user (chroot): build/targets/<target>/host/qemu-static/qemu-<arch>
# Legacy build/targets/linx64/host/qemu-system-gtk/ may exist only as a
# compatibility symlink directory pointing at the canonical unified binaries.
#
# usage: check-qemu-paths.sh [--require] [--quiet]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../config/versions.env
source "$ROOT/config/versions.env"

REQUIRE=0
QUIET=0
for arg in "$@"; do
  case "$arg" in
    --require) REQUIRE=1 ;;
    --quiet) QUIET=1 ;;
    -h|--help) echo "usage: check-qemu-paths.sh [--require] [--quiet]"; exit 0 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

FAIL=0
WARN=0
ok()   { (( QUIET )) || printf '  OK   %s\n' "$*"; }
warn() { printf '  WARN %s\n' "$*" >&2; WARN=$((WARN + 1)); }
bad()  { printf '  FAIL %s\n' "$*" >&2; FAIL=$((FAIL + 1)); }

EXPECTED_BIN_DIR="$WORKSPACE/build/host/qemu-11.2.0"
if [[ "$QEMU_BIN_DIR" != "$EXPECTED_BIN_DIR" ]]; then
  bad "QEMU_BIN_DIR=$QEMU_BIN_DIR (want $EXPECTED_BIN_DIR)"
else
  ok "canonical QEMU_BIN_DIR=$QEMU_BIN_DIR"
fi

BINARIES=(
  qemu-x86_64 qemu-aarch64 qemu-riscv64 qemu-loongarch64 qemu-linx64
  qemu-system-x86_64 qemu-system-aarch64 qemu-system-riscv64
  qemu-system-loongarch64 qemu-system-linx64
)
for b in "${BINARIES[@]}"; do
  p="$QEMU_BIN_DIR/$b"
  if [[ -x "$p" ]]; then
    ok "unified binary: $p"
  elif (( REQUIRE )); then
    bad "missing unified binary: $p"
  else
    warn "unified binary not built: $p"
  fi
done

for env_file in "$ROOT"/config/targets/*/target.env; do
  t="$(basename "$(dirname "$env_file")")"
  vals="$(GNU_LFS_ROOT="$ROOT" bash -c '
    source "$1/config/versions.env"
    QEMU_USER="$QEMU_BIN_DIR/qemu-linx64"
    QEMU_SYSTEM="$QEMU_BIN_DIR/qemu-system-linx64"
    source "$2"
    printf "%s\t%s\t%s\n" "$TARGET_QEMU_USER" "$TARGET_QEMU_SYSTEM" "$TARGET_QEMU_USER_STATIC"
  ' _ "$ROOT" "$env_file")"
  IFS=$'\t' read -r q_user q_system q_static <<<"$vals"
  exp_user="$QEMU_BIN_DIR/qemu-$t"
  exp_system="$QEMU_BIN_DIR/qemu-system-$t"
  exp_static="$ROOT/build/targets/$t/host/qemu-static/qemu-$t"
  if [[ "$q_user" != "$exp_user" ]]; then
    bad "$t TARGET_QEMU_USER=$q_user (want $exp_user)"
  else
    ok "$t QEMU_USER -> $q_user"
  fi
  if [[ "$q_system" != "$exp_system" ]]; then
    bad "$t TARGET_QEMU_SYSTEM=$q_system (want $exp_system)"
  else
    ok "$t QEMU_SYSTEM -> $q_system"
  fi
  if [[ "$q_static" != "$exp_static" ]]; then
    bad "$t TARGET_QEMU_USER_STATIC=$q_static (want $exp_static)"
  else
    ok "$t QEMU_USER_STATIC -> $q_static"
  fi
  if [[ -x "$exp_static" ]]; then
    if file -L "$exp_static" | grep -Eq 'statically linked|static-pie linked'; then
      ok "$t static user binary: $exp_static"
    else
      bad "$t static user binary is not static: $exp_static"
    fi
  elif (( REQUIRE )); then
    bad "$t missing static user binary: $exp_static"
  else
    warn "$t static user binary not built: $exp_static"
  fi
done

LEGACY="$ROOT/build/targets/linx64/host/qemu-system-gtk/qemu-system-linx64"
if [[ -e "$LEGACY" || -L "$LEGACY" ]]; then
  if [[ "$(readlink -f "$LEGACY")" == "$(readlink -f "$QEMU_BIN_DIR/qemu-system-linx64")" ]]; then
    ok "legacy qemu-system-gtk path resolves to unified binary"
  else
    bad "legacy qemu-system-gtk path is not a symlink to unified binary: $LEGACY"
  fi
fi

legacy_hits="$(grep -rnE 'qemu-system-gtk|TARGET_HOST_BUILD_ROOT/qemu-static' \
  "$ROOT/scripts" "$ROOT/tests" 2>/dev/null \
  | grep -vE 'scripts/check-qemu-paths\.sh:|scripts/build-qemu-system-gtk\.sh:|scripts/build-qemu-static\.sh:|scripts/clean-target\.sh:|scripts/make-release' \
  | grep -vE 'scripts/README\.md:' || true)"
if [[ -n "$legacy_hits" ]]; then
  bad "runtime scripts/tests still reference legacy QEMU paths:"
  printf '%s\n' "$legacy_hits" >&2
else
  ok "runtime scripts/tests use canonical QEMU variables"
fi

for p in 0001-linx-target-core.patch 0002-linx-hw-virt.patch \
         0003-linx-linux-user.patch 0004-linx-generic-hooks.patch \
         0005-linx-tests-and-scripts.patch 0006-linx-uart-vte-input-race.patch \
         0007-linx-clz-field-width.patch 0008-linx-irq-ipending-atomic.patch; do
  if [[ -f "$ROOT/patches/bootstrap/qemu-11.2.0/$p" ]]; then
    ok "QEMU patch present: $p"
  else
    bad "missing QEMU patch: $p"
  fi
done

printf 'QEMU path check: %s (failures=%d, warnings=%d)\n' \
  "$([[ $FAIL -eq 0 ]] && echo PASS || echo FAIL)" "$FAIL" "$WARN"
(( FAIL == 0 ))
