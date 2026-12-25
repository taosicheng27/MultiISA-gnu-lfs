#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# v0.59.2 profile 治理回归（A3）：
#   - 默认 v0.58 仍接受 v0.58 中的旧形式（V.* / MSEQ / MPAR / VSEQ / VPAR / B.TEXT）
#   - --profile=0.59.2 拒绝全部 193 个 obsolete 形式
#   - 未知 profile 选项报错
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

AS="$TARGET_OUT_ROOT/binutils/bin/linx64-unknown-linux-gnu-as"
require_exec "$AS"
require_file "$ISA_JSON"

WORK="${WORK:-$(mktemp -d --tmpdir="$TMP_ROOT" linx-isa-profile.XXXXXX)}"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

# Representative v0.58 forms: default accepts, 0.59.2 rejects.
for asm in \
  'B.TEXT 0' \
  'V.ADD a0, a0, ->a0' \
  'BSTART.MSEQ VS8' \
  'C.BSTART.MPAR'
do
  printf '.text\n%s\n' "$asm" >"$WORK/rep.s"
  if "$AS" -o "$WORK/rep.o" "$WORK/rep.s" 2>"$WORK/rep.err"; then
    ok "v0.58 default accepts: $asm"
  else
    bad "v0.58 default rejected: $asm ($(head -1 "$WORK/rep.err"))"
  fi
  if "$AS" --profile=0.59.2 -o "$WORK/rep.o" "$WORK/rep.s" 2>"$WORK/rep.err"; then
    bad "v0.59.2 accepted obsolete: $asm"
  elif grep -q "obsolete in LinxISA profile 0.59.2" "$WORK/rep.err"; then
    ok "v0.59.2 rejects obsolete: $asm"
  else
    bad "v0.59.2 rejected but without obsolete diagnostic: $asm"
  fi
done

# Unknown profile must fail with a diagnostic.
printf '.text\nnop\n' >"$WORK/nop.s"
if "$AS" --profile=9.9 -o "$WORK/nop.o" "$WORK/nop.s" 2>"$WORK/nop.err"; then
  bad "unknown profile accepted"
elif grep -q "unknown LinxISA profile" "$WORK/nop.err"; then
  ok "unknown profile rejected"
else
  bad "unknown profile diagnostic missing"
fi

# All 193 obsolete mnemonics in the v0.58 catalog must be rejected under 0.59.2.
python3 - "$AS" "$ISA_JSON" "$WORK" <<'PY'
import json
import subprocess
import sys
from pathlib import Path

as_bin, isa_json, work = sys.argv[1], sys.argv[2], Path(sys.argv[3])
data = json.loads(Path(isa_json).read_text(encoding="utf-8"))
headers = {
    "BSTART.MPAR", "BSTART.MSEQ", "BSTART.VPAR", "BSTART.VSEQ",
    "C.BSTART.MPAR", "C.BSTART.MSEQ", "C.BSTART.VPAR", "C.BSTART.VSEQ",
}
obsolete = []
for item in data["instructions"]:
    mn = item["mnemonic"]
    if mn.upper().startswith("V.") or mn.upper() in headers or mn.upper() == "B.TEXT":
        if mn not in obsolete:
            obsolete.append(mn)

if len(obsolete) != 193:
    print(f"FAIL obsolete mnemonic count {len(obsolete)} (want 193)", file=sys.stderr)
    sys.exit(1)

src = work / "obsolete.s"
err = work / "obsolete.err"
rejected = 0
for mn in obsolete:
    src.write_text(f".text\n{mn}\n", encoding="utf-8")
    r = subprocess.run(
        [as_bin, "--profile=0.59.2", "-o", str(work / "obsolete.o"), str(src)],
        text=True, capture_output=True,
    )
    if r.returncode != 0 and "obsolete in LinxISA profile 0.59.2" in r.stderr:
        rejected += 1
    else:
        print(f"FAIL not rejected: {mn} rc={r.returncode} err={r.stderr.strip()[:120]}",
              file=sys.stderr)

print(f"  PASS v0.59.2 rejects all {rejected}/193 obsolete mnemonics"
      if rejected == 193 else
      f"  FAIL rejected {rejected}/193 obsolete mnemonics")
sys.exit(0 if rejected == 193 else 1)
PY

if [[ "$FAIL" -gt 0 ]]; then
  printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
  exit 1
fi
printf 'RESULT: %d passed, 0 failed\n' "$PASS"
