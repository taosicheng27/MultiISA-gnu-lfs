#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Unified QEMU 11.2.0 path contract + boot-retry governance unit test.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

if bash "$ROOT/scripts/check-qemu-paths.sh" --require --quiet >/dev/null; then
  ok "QEMU canonical paths (5 targets dynamic + static)"
else
  bad "QEMU canonical paths"
fi

WORK="$(mktemp -d --tmpdir="$TMP_ROOT" qemu-paths-test.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
COUNTER="$WORK/count"
LOG="$WORK/boot.log"

# First attempt hangs/fails before marker; second attempt reaches marker.
fake_qemu="$WORK/fake-qemu.sh"
cat >"$fake_qemu" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
count_file="$1"
n=0
[[ -f "$count_file" ]] && n="$(cat "$count_file")"
n=$((n + 1))
printf '%s\n' "$n" >"$count_file"
echo "boot attempt $n"
if (( n >= 2 )); then
  echo "FAKE_BOOT_OK"
  exit 0
fi
exit 124
EOF
chmod +x "$fake_qemu"

if QEMU_BOOT_RETRIES=2 QEMU_BOOT_RETRY_DELAY=0 \
   qemu_boot_retry "$LOG" 5 "FAKE_BOOT_OK" -- "$fake_qemu" "$COUNTER" 2>/dev/null &&
   [[ "$(cat "$COUNTER")" == "2" ]] && grep -q "FAKE_BOOT_OK" "$LOG"; then
  ok "qemu_boot_retry recovers on attempt 2/3"
else
  bad "qemu_boot_retry retry recovery"
fi

# Fatal kernel marker prevents success even when marker is present.
rm -f "$COUNTER" "$LOG"
fake_bad="$WORK/fake-bad.sh"
cat >"$fake_bad" <<'EOF'
#!/usr/bin/env bash
echo "FAKE_BOOT_OK"
echo "Oops [#1]"
exit 0
EOF
chmod +x "$fake_bad"
if QEMU_BOOT_RETRIES=0 QEMU_BOOT_RETRY_DELAY=0 \
   qemu_boot_retry "$LOG" 5 "FAKE_BOOT_OK" -- "$fake_bad" 2>/dev/null; then
  bad "qemu_boot_retry should reject kernel Oops"
else
  ok "qemu_boot_retry rejects kernel Oops marker"
fi

# QEMU_BOOT_ERROR_RE override allows proof-initrd panic=-1 style logs.
fake_proof="$WORK/fake-proof.sh"
cat >"$fake_proof" <<'EOF'
#!/usr/bin/env bash
echo "FAKE_BOOT_OK"
echo "Kernel panic - not syncing: Attempted to kill init!"
exit 0
EOF
chmod +x "$fake_proof"
if QEMU_BOOT_RETRIES=0 QEMU_BOOT_RETRY_DELAY=0 \
   QEMU_BOOT_ERROR_RE='Unable to handle kernel|Oops' \
   qemu_boot_retry "$LOG" 5 "FAKE_BOOT_OK" -- "$fake_proof" 2>/dev/null; then
  ok "qemu_boot_retry error-regex override"
else
  bad "qemu_boot_retry error-regex override"
fi

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
