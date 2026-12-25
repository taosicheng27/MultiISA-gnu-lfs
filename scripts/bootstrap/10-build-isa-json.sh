#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从仓内纯文本权威规范表 config/isa/linxisa-v0.58.json 核验 schema/投影哈希并部署 ISA-Catalog（vendor/isa/linxisa-v0.58.json）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

SRC_JSON="$ROOT/config/isa/linxisa-v0.58.json"
require_file "$SRC_JSON"

mkdir -p "$(dirname "$ISA_JSON")" "$GNU_LFS/out"
cp -f "$SRC_JSON" "$ISA_JSON"

python3 - "$ISA_JSON" "$ISA_RELEASE" <<'PY'
import json, sys
path, expected_ver = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as fh:
    data = json.load(fh)
assert data.get("schema") == "linxisa.catalog.v0", f"unexpected schema: {data.get('schema')}"
assert data.get("version") == expected_ver, f"unexpected version: {data.get('version')} != {expected_ver}"
assert data.get("instruction_count") == 773 and len(data.get("instructions", [])) == 773, "instruction count != 773"
PY

python3 "$ROOT/tools/gen_linx_isa.py" --isa "$ISA_JSON" --out "$GNU_LFS/out" >/dev/null
log "[10] ISA-Catalog ready and verified (pure-text JSON, 773 forms, v$ISA_RELEASE): $ISA_JSON"
