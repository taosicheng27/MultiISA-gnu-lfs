# shellcheck shell=bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Bounded QEMU cold-boot retry governance.
#
# Intermittent QEMU cold-boot stalls are handled by bounded retries with
# fresh snapshot boots and complete per-attempt logs.  Callers that need
# custom post-checks can use the same QEMU_BOOT_RETRIES /
# QEMU_BOOT_RETRY_DELAY variables directly.
#
#   QEMU_BOOT_RETRIES      retries after the first attempt (default 2 => 3 tries)
#   QEMU_BOOT_RETRY_DELAY  seconds between attempts (default 2)
#   QEMU_BOOT_ERROR_RE     optional override for fatal kernel marker regex
#
# usage: qemu_boot_retry <log_file> <timeout_seconds> <marker_regex> -- <cmd...>
qemu_boot_retry() {
  local log_file="$1"
  local timeout_s="$2"
  local marker_re="$3"
  shift 3
  if [[ "${1:-}" == "--" ]]; then
    shift
  fi
  local retries="${QEMU_BOOT_RETRIES:-2}"
  local delay="${QEMU_BOOT_RETRY_DELAY:-2}"
  local err_re="${QEMU_BOOT_ERROR_RE:-Oops|LINX_DIE|Unable to handle kernel|Kernel panic}"
  [[ "$retries" =~ ^[0-9]+$ ]] || retries=2
  [[ "$delay" =~ ^[0-9]+$ ]] || delay=2
  local max_attempts=$((retries + 1))
  local attempt=1 rc=0
  mkdir -p "$(dirname "$log_file")"
  while :; do
    : >"$log_file"
    set +e
    timeout --signal=TERM --kill-after=5s "$timeout_s" "$@" </dev/null >"$log_file" 2>&1
    rc=$?
    set -e
    if grep -aqE "$marker_re" "$log_file" &&
       ! grep -aEq "$err_re" "$log_file"; then
      if (( attempt > 1 )); then
        echo "INFO: QEMU boot recovered on attempt $attempt/$max_attempts (rc=$rc, log=$log_file)" >&2
      fi
      return 0
    fi
    if (( attempt >= max_attempts )); then
      echo "ERROR: QEMU boot failed after $attempt attempt(s) (rc=$rc, marker=$marker_re, log=$log_file)" >&2
      return 1
    fi
    echo "WARN: QEMU boot attempt $attempt/$max_attempts failed (rc=$rc, marker=$marker_re); retrying in ${delay}s..." >&2
    sleep "$delay"
    attempt=$((attempt + 1))
  done
}
