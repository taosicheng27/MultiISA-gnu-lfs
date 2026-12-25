#!/usr/bin/env bash
# shellcheck shell=bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# QEMU system-test serialization and host-load isolation.
#
# All QEMU system tests and QEMU boot-smoke stages acquire one workspace-wide
# flock ($TMP_ROOT/qemu-system-test.lock) so parallel CI jobs / manual test
# invocations never race on QEMU hostfwd ports, FIFOs, or guest I/O timing.
# The lock is reentrant inside one process tree via QEMU_TEST_LOCK_HELD=1.

qemu_test_lock() {
  if [[ "${QEMU_TEST_LOCK_HELD:-0}" == 1 ]]; then
    return 0
  fi
  if ! command -v flock >/dev/null 2>&1; then
    echo "WARN: flock not found; QEMU system tests are not serialized" >&2
    export QEMU_TEST_LOCK_HELD=1
    return 0
  fi

  local lock_file="${QEMU_TEST_LOCK_FILE:-$TMP_ROOT/qemu-system-test.lock}"
  local lock_wait="${QEMU_TEST_LOCK_WAIT:-600}"
  local max_load="${QEMU_TEST_MAX_LOAD:-0}"
  local load_wait="${QEMU_TEST_LOAD_WAIT:-300}"
  mkdir -p "$(dirname "$lock_file")"

  # fd 8 is kept open for the lifetime of the test/stage script.
  exec 8>>"$lock_file"
  if ! flock -w "$lock_wait" 8; then
    echo "ERROR: timed out after ${lock_wait}s waiting for QEMU test lock: $lock_file" >&2
    return 1
  fi
  export QEMU_TEST_LOCK_HELD=1
  export QEMU_TEST_LOCK_FILE="$lock_file"

  if [[ "$max_load" =~ ^[0-9]+([.][0-9]+)?$ ]] && [[ "$max_load" != "0" ]]; then
    local waited=0 load
    while :; do
      read -r load _ < /proc/loadavg || load=0
      if awk -v l="$load" -v m="$max_load" 'BEGIN { exit !(l <= m) }'; then
        break
      fi
      if (( waited >= load_wait )); then
        echo "WARN: QEMU test lock held but load ${load} > ${max_load} after ${waited}s; continuing" >&2
        break
      fi
      sleep 2
      waited=$((waited + 2))
    done
  fi
  return 0
}
