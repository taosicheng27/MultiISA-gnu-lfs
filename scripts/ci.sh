#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Project CI entry: policy/target isolation, per-target matrix checks,
# linx64 user-space regressions, release shard checks, five-target QEMU
# boot/gdb/L4 matrix, evidence verification and the 5xL0-L4 matrix.
#
# Env switches:
#   TARGETS="linx64"   space-separated targets to run (e.g.
#                      "x86_64 aarch64 riscv64 loongarch64 linx64")
#   CI_BOOT=0          skip per-target QEMU systemd boot/selftests (default 1)
#   CI_GDB=0           skip per-target gdbserver tests (default 1)
#   CI_L4=0            invoke chapter11-diskboot for each target (default 0;
#                      existing stamps skip; CI_L4_FORCE=1 forces re-run and
#                      overwrites L4 evidence/disk images)
#   CI_CHROOT=0        skip linx64 binfmt/chroot test (default 1)
#   CI_REBOOT_LOOPS=N  linx64 cold-boot loops (default 0; 2 recommended nightly)
#   CI_WRITE_MATRIX=1  write docs/conformance-matrix.md (default 1)
#   CI_RETRY=1         retries for failed tests (default 1; 0 disables;
#                      each retry appends to the same test log)
#   CI_RETRY_DELAY=5   seconds between retries (default 5)
#   CI_SUMMARY_TSV/JSON  machine-readable CI summary paths
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

TARGETS="${TARGETS:-linx64}"
CI_BOOT="${CI_BOOT:-1}"
CI_GDB="${CI_GDB:-1}"
CI_L4="${CI_L4:-0}"
CI_L4_FORCE="${CI_L4_FORCE:-0}"
CI_CHROOT="${CI_CHROOT:-1}"
CI_REBOOT_LOOPS="${CI_REBOOT_LOOPS:-0}"
CI_WRITE_MATRIX="${CI_WRITE_MATRIX:-1}"
CI_RETRY="${CI_RETRY:-1}"
CI_RETRY_DELAY="${CI_RETRY_DELAY:-5}"
export CI_RETRY CI_RETRY_DELAY
CI_SUMMARY_TSV="${CI_SUMMARY_TSV:-$LOGS_ROOT/ci-summary.tsv}"
CI_SUMMARY_JSON="${CI_SUMMARY_JSON:-$LOGS_ROOT/ci-summary.json}"

read -r -a TARGET_LIST <<<"$TARGETS"
if (( ${#TARGET_LIST[@]} == 0 )); then
  echo "ERROR: TARGETS is empty" >&2; exit 2
fi
for t in "${TARGET_LIST[@]}"; do
  [[ -f "$ROOT/config/targets/$t/target.env" ]] ||
    { echo "ERROR: unknown target '$t' (see config/targets/)" >&2; exit 2; }
done

mkdir -p "$(dirname "$CI_SUMMARY_TSV")" "$(dirname "$CI_SUMMARY_JSON")"
: >"$CI_SUMMARY_TSV"
printf 'time\tstep\ttarget\tstatus\tseconds\tlog\n' >"$CI_SUMMARY_TSV"
CI_START=$SECONDS

record_step() {
  local step="$1" target="$2" status="$3" seconds="$4" log="$5"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$(date -u '+%F %T UTC')" "$step" "$target" "$status" "$seconds" "$log" >>"$CI_SUMMARY_TSV"
}

finalize_summary() {
  local result="$1"
  python3 - "$CI_SUMMARY_TSV" "$CI_SUMMARY_JSON" "$result" "${TARGET_LIST[*]}" "$((SECONDS - CI_START))" <<'PY'
import json, sys
from datetime import datetime, timezone
tsv, out, result, targets, elapsed = sys.argv[1:6]
steps = []
with open(tsv, encoding='utf-8') as f:
    next(f, None)
    for line in f:
        cols = line.rstrip('\n').split('\t')
        if len(cols) < 6:
            continue
        steps.append({
            'time': cols[0], 'step': cols[1], 'target': cols[2],
            'status': cols[3], 'seconds': int(cols[4]) if cols[4].isdigit() else cols[4],
            'log': cols[5],
        })
payload = {
    'generated': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
    'result': result,
    'targets': targets.split(),
    'elapsed_seconds': int(elapsed),
    'steps': steps,
}
with open(out, 'w', encoding='utf-8') as f:
    json.dump(payload, f, ensure_ascii=False, indent=2)
    f.write('\n')
PY
}

run_named() {
  local label="$1"; shift
  echo "===== $* ====="
  local t0 t1 rc log
  log="$LOGS_ROOT/targets/${LFS_TARGET_NAME:-linx64}/tests/$label.log"
  t0=$SECONDS
  if bash "$ROOT/scripts/run-test-logged.sh" "$label" "$@"; then
    rc=0
  else
    rc=$?
  fi
  t1=$((SECONDS - t0))
  if (( rc == 0 )); then
    record_step "$label" "host" "pass" "$t1" "$log"
  else
    record_step "$label" "host" "fail" "$t1" "$log"
    finalize_summary FAIL
    exit "$rc"
  fi
}

run() {
  local last="${!#}"
  local label
  label="$(basename "$last")"
  label="${label%.sh}"
  run_named "$label" "$@"
}

# 目标专属检查：日志落 logs/targets/<target>/tests/。
run_target() {
  local t="$1" label="$2"
  shift 2
  echo "===== [$t] $label ====="
  local t0 t1 rc log
  log="$LOGS_ROOT/targets/$t/tests/$label.log"
  t0=$SECONDS
  if LFS_TARGET_NAME="$t" bash "$ROOT/scripts/run-test-logged.sh" "$label" "$@"; then
    rc=0
  else
    rc=$?
  fi
  t1=$((SECONDS - t0))
  if (( rc == 0 )); then
    record_step "$label" "$t" "pass" "$t1" "$log"
  else
    record_step "$label" "$t" "fail" "$t1" "$log"
    finalize_summary FAIL
    exit "$rc"
  fi
}

echo "===== targets: ${TARGET_LIST[*]} ====="
run make -C "$ROOT" env-check

# Per-target smoke/probe checks.
for t in "${TARGET_LIST[@]}"; do
  run_target "$t" test-ch05-smoke bash "$ROOT/scripts/lfs/target-ch05-smoke.sh" "$t"
  case "$t" in
    riscv64)
      run_target riscv64 opensbi-probe bash "$ROOT/scripts/lfs/target-riscv64-opensbi-probe.sh" ;;
    loongarch64)
      run_target loongarch64 firmware-probe bash "$ROOT/scripts/lfs/target-loongarch64-firmware-probe.sh" ;;
  esac
done

# linx64 full regression suite (V1.0.0 baseline; five-target matrix via TARGETS).
if [[ " ${TARGET_LIST[*]} " == *" linx64 "* ]]; then
  run bash "$ROOT/tests/test-binutils.sh"
  run bash "$ROOT/tests/test-isa-forms.sh"
  run bash "$ROOT/tests/test-isa-profile.sh"
  run bash "$ROOT/tests/test-gcc-cc1.sh"
  run bash "$ROOT/tests/test-cxx-eh.sh"
  run bash "$ROOT/tests/test-dynamic-hello.sh"
  run bash "$ROOT/tests/test-static-pie.sh"
  run bash "$ROOT/tests/test-tls.sh"
  run bash "$ROOT/tests/test-gdb.sh"
  run bash "$ROOT/tests/test-qemu-gdbstub.sh"
  if [[ "$CI_GDB" == 1 ]]; then
    run bash "$ROOT/scripts/build-gdbserver.sh"
    run bash "$ROOT/tests/test-gdbserver.sh"
  fi
  run bash "$ROOT/tests/test-pto-note-normalize.sh"
  if [[ "$CI_CHROOT" == 1 ]]; then
    run bash "$ROOT/tests/test-chroot-dynamic.sh"
  fi
fi

# Five-target boot / gdbserver / L4 matrix (opt-in switches keep ci-quick fast).
for t in "${TARGET_LIST[@]}"; do
  if [[ "$CI_BOOT" == 1 ]]; then
    run_target "$t" test-systemd-boot bash "$ROOT/tests/test-systemd-boot.sh"
    if [[ "$t" == linx64 ]]; then
      run bash "$ROOT/tests/test-kernel-selftests.sh"
      run bash "$ROOT/tests/test-attempt-merge.sh"
      run bash "$ROOT/tests/test-lfs-ecosystem.sh"
    fi
  fi
  if [[ "$CI_GDB" == 1 && "$t" != linx64 ]]; then
    run_target "$t" test-gdbserver bash "$ROOT/tests/test-gdbserver.sh"
  fi
done

if [[ "$CI_L4" == 1 ]]; then
  if [[ "$CI_L4_FORCE" == 1 ]]; then
    export CI_FORCE_STAGE=1
  fi
  for t in "${TARGET_LIST[@]}"; do
    run_target "$t" chapter11-diskboot \
      bash "$ROOT/scripts/lfs/run-lfs.sh" --target "$t" --only chapter11-diskboot
  done
  unset CI_FORCE_STAGE 2>/dev/null || true
fi

if [[ " ${TARGET_LIST[*]} " == *" linx64 "* ]] && [[ "$CI_REBOOT_LOOPS" -gt 0 ]]; then
  REBOOT_LOOPS="$CI_REBOOT_LOOPS" run bash "$ROOT/tests/test-reboot-loop.sh"
fi

# Verify any downloaded/generated release shards.
verified=0
for sums in "$WORKSPACE"/release/${RELEASE_PKG_PREFIX:-multiisa-gnu-lfs}-*SHA256SUMS; do
  [[ -f "$sums" ]] || continue
  echo "===== release shard checksum: $(basename "$sums") ====="
  if (cd "$WORKSPACE/release" && sha256sum -c "$(basename "$sums")"); then
    record_step "release-verify:$(basename "$sums")" "host" "pass" 0 "$sums"
  else
    rc=$?
    record_step "release-verify:$(basename "$sums")" "host" "fail" 0 "$sums"
    finalize_summary FAIL
    exit "$rc"
  fi
  verified=1
done
if [[ "$verified" == 0 ]]; then
  echo "WARN: no release/multiisa-gnu-lfs-*SHA256SUMS found; skipping release verify"
fi

# Evidence verification (L4 SHA256/stamps/logs + machine-readable summary).
run_named verify-evidence python3 "$ROOT/scripts/verify-evidence.py" --targets "${TARGET_LIST[*]}"

# LFS 13.1-systemd package completeness audit.
run_named lfs-completeness python3 "$ROOT/scripts/lfs-completeness.py" --write --check

# Conformance matrix: write docs table and verify claimed levels <= achieved.
matrix_args=(--check)
[[ "$CI_WRITE_MATRIX" == 1 ]] && matrix_args+=(--write)
echo "===== conformance matrix ====="
run_named conformance-matrix bash "$ROOT/scripts/conformance-matrix.sh" "${matrix_args[@]}"

finalize_summary PASS
echo "CI RESULT: PASS (targets: ${TARGET_LIST[*]}; summary: $CI_SUMMARY_JSON)"
