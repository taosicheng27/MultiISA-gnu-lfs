#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
"""gen_linx_isa.py

从 LinxISA 的机器可读目录生成：
  - out/linx-isa-summary.json  统计摘要
  - out/linx-opcodes.json      gas/bfd 可消费的简化 opcode 表

这是 binutils 端口的第一步：先保证 ISA JSON 完整、可解析、字段齐全，
再把它映射到 gas 的指令表。
"""

from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from pathlib import Path

DEFAULT_ISA = Path(__file__).resolve().parent.parent / "vendor/isa/linxisa-v0.58.json"


def load(path: Path) -> dict:
    with path.open(encoding="utf-8") as fh:
        return json.load(fh)


def validate(data: dict) -> list[str]:
    errors: list[str] = []
    ins = data.get("instructions")
    if not isinstance(ins, list):
        return ["instructions is not a list"]
    count = data.get("instruction_count")
    if count != len(ins):
        errors.append(f"instruction_count={count} but len(instructions)={len(ins)}")

    seen_id: set[str] = set()
    seen_uid: set[str] = set()
    for i, item in enumerate(ins):
        where = f"instructions[{i}]"
        for key in ("id", "uid", "mnemonic", "asm", "encoding", "length_bits"):
            if key not in item:
                errors.append(f"{where}: missing {key}")
        if item.get("id") in seen_id:
            errors.append(f"{where}: duplicate id {item.get('id')}")
        seen_id.add(item.get("id"))
        if item.get("uid") in seen_uid:
            errors.append(f"{where}: duplicate uid {item.get('uid')}")
        seen_uid.add(item.get("uid"))
        enc = item.get("encoding") or {}
        if not enc.get("parts"):
            errors.append(f"{where}: encoding.parts missing")
    return errors


def flatten_fields(item: dict) -> list[dict]:
    fields: list[dict] = []
    for part in (item.get("encoding") or {}).get("parts", []):
        for fld in part.get("fields", []):
            fields.append(
                {
                    "name": fld.get("name"),
                    "signed": fld.get("signed"),
                    "pieces": fld.get("pieces", []),
                }
            )
    return fields


def first_part(item: dict) -> dict:
    parts = (item.get("encoding") or {}).get("parts", [])
    return parts[0] if parts else {}


def summarize(data: dict) -> dict:
    ins = data["instructions"]
    groups = Counter(item.get("group", "?") for item in ins)
    lengths = Counter(str(item.get("length_bits", "?")) for item in ins)
    kinds = Counter(item.get("encoding_kind", "?") for item in ins)
    big = Counter(item.get("uop_big_kind", "?") for item in ins)
    return {
        "isa": data.get("isa"),
        "version": data.get("version"),
        "instruction_count": len(ins),
        "groups": dict(sorted(groups.items())),
        "lengths": dict(sorted(lengths.items(), key=lambda kv: int(kv[0]) if kv[0].isdigit() else 1 << 30)),
        "encoding_kinds": dict(sorted(kinds.items())),
        "uop_big_kinds": dict(sorted(big.items())),
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--isa", default=str(DEFAULT_ISA))
    ap.add_argument("--out", default="out")
    ap.add_argument("--check", action="store_true", help="只校验并打印摘要")
    args = ap.parse_args()

    isa_path = Path(args.isa)
    if not isa_path.exists():
        print(f"ERROR: ISA JSON not found: {isa_path}", file=sys.stderr)
        return 2

    data = load(isa_path)
    errors = validate(data)
    summary = summarize(data)

    print(json.dumps(summary, indent=2, ensure_ascii=False))
    if errors:
        print("\nVALIDATION ERRORS:", file=sys.stderr)
        for err in errors[:50]:
            print(f"  - {err}", file=sys.stderr)
        return 1
    if args.check:
        print("\nOK: ISA JSON valid")
        return 0

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    (out / "linx-isa-summary.json").write_text(
        json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )

    table = []
    for item in data["instructions"]:
        part = first_part(item)
        table.append(
            {
                "id": item["id"],
                "uid": item["uid"],
                "mnemonic": item["mnemonic"],
                "asm": item["asm"],
                "group": item.get("group"),
                "encoding_kind": item.get("encoding_kind"),
                "length_bits": item.get("length_bits"),
                "mask": part.get("mask"),
                "match": part.get("match"),
                "parts": [
                    {
                        "index": p.get("index"),
                        "width_bits": p.get("width_bits"),
                        "mask": p.get("mask"),
                        "match": p.get("match"),
                        "pattern": p.get("pattern"),
                        "fields": flatten_fields({"encoding": {"parts": [p]}}),
                    }
                    for p in (item.get("encoding") or {}).get("parts", [])
                ],
                "accepted_assembly_mnemonics": item.get("accepted_assembly_mnemonics", []),
                "exact_relocations": item.get("exact_relocations", []),
                "source": item.get("source", {}),
            }
        )

    (out / "linx-opcodes.json").write_text(
        json.dumps(
            {
                "isa": data.get("isa"),
                "version": data.get("version"),
                "count": len(table),
                "instructions": table,
            },
            indent=2,
            ensure_ascii=False,
        )
        + "\n",
        encoding="utf-8",
    )
    print(f"\nwrote {out / 'linx-isa-summary.json'}")
    print(f"wrote {out / 'linx-opcodes.json'} ({len(table)} forms)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
