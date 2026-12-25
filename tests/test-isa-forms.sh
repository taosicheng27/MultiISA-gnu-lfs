#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# v0.58 全 773 指令形式差分回归（A1）：
#   从 ISA JSON 合成合法编码，对比 GNU as/objdump 与 vendor LLVM，
#   输出覆盖矩阵与根因分类；默认按回归阈值检查，不要求 100% 通过。
#   STRICT=1 时要求所有形式 PASS（用于未来完全对齐后的门禁）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

OUT_DIR="${ISA_FORMS_OUT:-$LOGS_ROOT/isa-forms-diff}"
MIN_DISASM_MATCH="${MIN_DISASM_MATCH:-769}"
MIN_ASM_MATCH="${MIN_ASM_MATCH:-751}"
MIN_PASS="${MIN_PASS:-751}"
MAX_GAS_REJECT="${MAX_GAS_REJECT:-0}"
JOBS="${JOBS:-4}"

require_exec "$TARGET_OUT_ROOT/binutils/bin/linx64-unknown-linux-gnu-as"
require_exec "$TARGET_OUT_ROOT/binutils/bin/linx64-unknown-linux-gnu-objdump"
require_file "$ISA_JSON"
require_exec "$LLVM_BIN/clang"
require_exec "$LLVM_BIN/llvm-objdump"

ARGS=(--isa "$ISA_JSON" --out-dir "$OUT_DIR" --jobs "$JOBS"
      --as "$TARGET_OUT_ROOT/binutils/bin/linx64-unknown-linux-gnu-as"
      --objdump "$TARGET_OUT_ROOT/binutils/bin/linx64-unknown-linux-gnu-objdump"
      --clang "$LLVM_BIN/clang" --llvm-objdump "$LLVM_BIN/llvm-objdump")
if [[ "${STRICT:-0}" == 1 ]]; then
  ARGS+=(--strict)
fi

python3 "$ROOT/tools/isa_form_diff.py" "${ARGS[@]}"

python3 - "$OUT_DIR" "$MIN_DISASM_MATCH" "$MIN_ASM_MATCH" "$MIN_PASS" "$MAX_GAS_REJECT" <<'PY'
import csv
import json
import sys
from collections import Counter
from pathlib import Path

out_dir = Path(sys.argv[1])
min_disasm, min_asm, min_pass, max_reject = map(int, sys.argv[2:6])
summary = json.loads((out_dir / "summary.json").read_text(encoding="utf-8"))
report = out_dir / "isa-forms-report.tsv"

errors = []
if summary.get("total_forms") != 773:
    errors.append(f"total_forms={summary.get('total_forms')} (want 773)")
rows = list(csv.DictReader(report.open(encoding="utf-8"), delimiter="\t"))
if len(rows) != 773:
    errors.append(f"report rows={len(rows)} (want 773)")
overall = summary.get("overall", {})
if sum(overall.values()) != 773:
    errors.append(f"overall counts sum={sum(overall.values())} (want 773)")
if summary.get("disasm", {}).get("match", 0) < min_disasm:
    errors.append(f"disasm match {summary.get('disasm', {}).get('match', 0)} < {min_disasm}")
if summary.get("asm", {}).get("match", 0) < min_asm:
    errors.append(f"asm match {summary.get('asm', {}).get('match', 0)} < {min_asm}")
if overall.get("PASS", 0) < min_pass:
    errors.append(f"overall PASS {overall.get('PASS', 0)} < {min_pass}")
reject = summary.get("asm_roots", {}).get("gas_reject", 0)
if reject > max_reject:
    errors.append(f"gas_reject={reject} > {max_reject}")

print("== v0.58 ISA form matrix ==")
print(f"  total forms       : {summary.get('total_forms')}")
print(f"  overall           : {dict(sorted(overall.items()))}")
print(f"  disasm            : {dict(sorted(summary.get('disasm', {}).items()))}")
print(f"  asm               : {dict(sorted(summary.get('asm', {}).items()))}")
print(f"  disasm roots      : {dict(sorted(summary.get('disasm_roots', {}).items()))}")
print(f"  asm roots         : {dict(sorted(summary.get('asm_roots', {}).items()))}")
print(f"  report            : {report}")
if errors:
    for e in errors:
        print(f"  FAIL {e}", file=sys.stderr)
    sys.exit(1)
print("RESULT: PASS (regression thresholds)")
PY
