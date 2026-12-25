#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 单元测试：fixture 上的 glibc note 修复 + 三方一致性检查。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

KEEP=0
for arg in "$@"; do
  case "$arg" in
    --keep) KEEP=1 ;;
    -h|--help) echo "usage: test-note-tools.sh [--keep]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

TMP="$(mktemp -d --tmpdir="$TMP_ROOT" linx-note-test.XXXXXX)"
cleanup() { ((KEEP)) || rm -rf "$TMP"; }
trap cleanup EXIT

cp -a "$ROOT/tests/fixtures/glibc-root" "$TMP/glibc-root"
PROP="$TMP/glibc-root/sysdeps/linx/dl-prop.h"

log "dry-run"
python3 "$ROOT/scripts/fix-glibc-note.py" --glibc-root "$TMP/glibc-root" --dry-run >"$TMP/dryrun.txt"
grep -q 'pto-isa-0.58.6-mode-function-v1' "$TMP/dryrun.txt"
grep -q 'a757f2e50ec8050d2131b6b9ad38657511df80cf3f9424d5f009ea6e0cc35839' "$TMP/dryrun.txt"

log "apply"
python3 "$ROOT/scripts/fix-glibc-note.py" --glibc-root "$TMP/glibc-root" >"$TMP/apply.txt"
grep -q 'pto-isa-0.58.6-mode-function-v1' "$PROP"
grep -q 'a757f2e50ec8050d2131b6b9ad38657511df80cf3f9424d5f009ea6e0cc35839' "$PROP"
grep -q '\\"release\\":\\"0.58.6\\"' "$PROP"
[[ -f "$PROP.bak" ]]
grep -q '0.58.3' "$PROP.bak"

log "idempotent"
python3 "$ROOT/scripts/fix-glibc-note.py" --glibc-root "$TMP/glibc-root" >"$TMP/again.txt"
grep -q 'already 0.58.6' "$TMP/again.txt"

log "three-way note check"
python3 "$ROOT/scripts/check-note-identity.py" --glibc "$PROP" --require-glibc

log "PASS: note tools"
