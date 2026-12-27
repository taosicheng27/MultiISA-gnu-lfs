#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Diagnose the linx64 attempt_merge codegen pattern without booting QEMU.
#
# Checks the vmlinux disassembly of attempt_merge for the historical
# miscompile signature:
#   ldi [s0, 96], ->a0        ; next->start_time_ns -> a0
#   ...
#   lbui [a0, 24], ->t        ; should be req->cmd_flags via s1
# If present, the kernel is vulnerable to the writeback Oops at
# attempt_merge+0x216 (fault address = next->start_time_ns + 24).
#
# Usage: diagnose-attempt-merge.sh [--require-fixed]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

REQUIRE_FIXED=0
[[ "${1:-}" == "--require-fixed" ]] && REQUIRE_FIXED=1

KERNEL="${KERNEL:-$LFS/$TARGET_KERNEL_BOOT_IMAGE}"
if [[ -z "${OBJDUMP:-}" ]]; then
  if [[ -x "$TARGET_OUT_ROOT/binutils/bin/$LFS_TGT-objdump" ]]; then
    OBJDUMP="$TARGET_OUT_ROOT/binutils/bin/$LFS_TGT-objdump"
  elif [[ -x "$GNU_LFS_ROOT/vendor/llvm/bin/llvm-objdump" ]]; then
    OBJDUMP="$GNU_LFS_ROOT/vendor/llvm/bin/llvm-objdump"
  else
    OBJDUMP="objdump"
  fi
fi
OUT="${ATTEMPT_MERGE_DIAG:-$LFS_LOGS_DIR/attempt-merge-diagnosis.txt}"
mkdir -p "$(dirname "$OUT")" "$TMP_ROOT"
require_file "$KERNEL"
require_exec "$OBJDUMP"

WORK="$(mktemp -d --tmpdir="$TMP_ROOT" attempt-merge-diag.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
"$OBJDUMP" -d --disassemble=attempt_merge "$KERNEL" >"$WORK/attempt_merge.dis" 2>&1 ||
  { cat "$WORK/attempt_merge.dis" >&2; die "failed to disassemble attempt_merge from $KERNEL"; }

start_line="$(grep -n '<attempt_merge>:' "$WORK/attempt_merge.dis" | head -1 | cut -d: -f1 || true)"
[[ -n "$start_line" ]] || die "attempt_merge symbol not found in $KERNEL"
tail -n "+$start_line" "$WORK/attempt_merge.dis" >"$WORK/fn.dis"

# Stop at the next top-level symbol (ignore local .LBB* labels) if objdump
# emitted one after attempt_merge.
awk 'NR>1 && /^[0-9a-f]+ <[^>]+>:/ && $0 !~ /<\./ { exit } { print }' "$WORK/fn.dis" >"$WORK/fn-only.dis"

has_load_a0=0
has_lbui_a0=0
grep -Eq 'ldi[[:space:]]+\[s0, 96\],.*->a0' "$WORK/fn-only.dis" && has_load_a0=1
grep -Eq 'lbui[[:space:]]+\[a0, 24\]' "$WORK/fn-only.dis" && has_lbui_a0=1
patch_present=0
if [[ -f "${TARGET_KERNEL_PATCH_DIR:-$GNU_LFS_ROOT/patches/targets/linx64/kernel-7.1.8}/0004-linx-core-workarounds.patch" ]]; then
  patch_present=1
fi

if (( has_load_a0 && has_lbui_a0 )); then
  status="VULNERABLE"
else
  status="OK"
fi

{
  printf 'kernel: %s\n' "$KERNEL"
  printf 'kernel_sha256: %s\n' "$(sha256sum "$KERNEL" | awk '{print $1}')"
  printf 'objdump: %s\n' "$OBJDUMP"
  printf 'source_patch_present: %s\n' "$patch_present"
  printf 'pattern_next_start_time_to_a0: %s\n' "$has_load_a0"
  printf 'pattern_lbui_a0_24: %s\n' "$has_lbui_a0"
  printf 'status: %s\n' "$status"
  if [[ "$status" == VULNERABLE ]]; then
    printf 'diagnosis: a0 holds next->start_time_ns when inlined blk_discard_mergable(req) reads req->cmd_flags; writeback merge faults at next->start_time_ns + 24 (attempt_merge+0x216)\n'
  else
    printf 'diagnosis: vulnerable a0/req pattern not present; attempt_merge request-merge path is expected safe\n'
  fi
  printf 'matched_instructions:\n'
  grep -En 'ldi[[:space:]]+\[s0, 96\],.*->a0|lbui[[:space:]]+\[a0, 24\]' "$WORK/fn-only.dis" || true
} >"$OUT"

cat "$OUT"
if (( REQUIRE_FIXED )) && [[ "$status" != OK ]]; then
  printf 'ERROR: vulnerable attempt_merge codegen detected in %s\n' "$KERNEL" >&2
  exit 1
fi
