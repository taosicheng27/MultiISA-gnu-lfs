#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
"""fix-glibc-note.py

把 Linx glibc fork 的 sysdeps/linx/dl-prop.h 中的 PTO ISA identity
从 0.58.3 更新到 0.58.6（与当前 LLVM/kernel 对齐）。

用法：
  python3 scripts/fix-glibc-note.py --glibc-root /path/to/glibc
  python3 scripts/fix-glibc-note.py --glibc-root /path/to/glibc --dry-run

说明：
  - 官方源码+补丁模式（默认）的构建输入为 vendor/lfs13.1sd/glibc-2.44.tar.xz +
    patches/targets/linx64/glibc/；其中 0001-linx-overlay.patch 已包含 0.58.6 identity，无需本脚本；
  - 本脚本仅用于修复旧 Linx glibc fork / 手工 dl-prop.h（例如历史参考树）到 0.58.6；
  - 只改 identity 字符串/注释，不改逻辑；
  - 写入前备份 dl-prop.h.bak；
  - 若目标已经是 0.58.6，则 no-op；
  - 若发现 0.59.x 或未知 hash，则报错，避免误降级。
"""

from __future__ import annotations

import argparse
import difflib
import sys
from pathlib import Path

FROM_RELEASE = "0.58.3"
FROM_HASH = "8a48b80e04484c70870f155bf9efc79d2a805cf99e809f4e4e8a7e6a7eb34172"
TO_RELEASE = "0.58.6"
TO_HASH = "a757f2e50ec8050d2131b6b9ad38657511df80cf3f9424d5f009ea6e0cc35839"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--glibc-root", required=True, type=Path)
    ap.add_argument("--from-release", default=FROM_RELEASE)
    ap.add_argument("--from-hash", default=FROM_HASH)
    ap.add_argument("--to-release", default=TO_RELEASE)
    ap.add_argument("--to-hash", default=TO_HASH)
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    path = args.glibc_root / "sysdeps" / "linx" / "dl-prop.h"
    if not path.exists():
        print(f"ERROR: not found: {path}", file=sys.stderr)
        return 2

    text = path.read_text(encoding="utf-8")
    from_abi = f"pto-isa-{args.from_release}-mode-function-v1"
    to_abi = f"pto-isa-{args.to_release}-mode-function-v1"

    if f"pto-isa-{args.to_release}-mode-function-v1" in text and args.to_hash in text:
        print(f"OK: already {args.to_release} ({path})")
        return 0

    if "0.59." in text and f"{args.from_release}" not in text:
        print(
            "ERROR: file appears to be on 0.59.x; refusing to downgrade. "
            "Update the component lock and all tools instead.",
            file=sys.stderr,
        )
        return 2

    replacements = [
        (from_abi, to_abi),
        (args.from_hash, args.to_hash),
        (f'\\"release\\":\\"{args.from_release}\\"', f'\\"release\\":\\"{args.to_release}\\"'),
        (f"PTO ISA {args.from_release}", f"PTO ISA {args.to_release}"),
    ]

    missing = [old for old, _ in replacements if old not in text]
    if missing:
        print("ERROR: expected old identity strings not found; inspect manually:", file=sys.stderr)
        for item in missing:
            print(f"  missing: {item}", file=sys.stderr)
        return 2

    new_text = text
    for old, new in replacements:
        new_text = new_text.replace(old, new)

    if new_text == text:
        print(f"OK: no change needed ({path})")
        return 0

    if args.dry_run:
        diff = difflib.unified_diff(
            text.splitlines(keepends=True),
            new_text.splitlines(keepends=True),
            fromfile=str(path),
            tofile=str(path) + " (new)",
        )
        sys.stdout.writelines(diff)
        return 0

    backup = path.with_suffix(path.suffix + ".bak")
    if not backup.exists():
        backup.write_text(text, encoding="utf-8")
    path.write_text(new_text, encoding="utf-8")
    print(f"updated: {path}")
    print(f"backup : {backup}")
    print(f"identity: {to_abi} / {args.to_release} / {args.to_hash}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
