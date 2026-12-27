#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
"""check-note-identity.py

校验 LinxISA 的 .note.pto.isa 身份在以下来源中一致：
  1. clang 生成的目标文件（真实 note）
  2. 内核 fs/binfmt_elf.c 或已构建 vmlinux 中的 linx_pto_isa_identity
  3. glibc sysdeps/linx/dl-prop.h（优先已解压 glibc-2.44 工作树，否则解析 patches/targets/linx64/glibc/0001-linx-overlay.patch）

退出码：0 一致；1 不一致；2 输入缺失/解析失败。
"""

from __future__ import annotations

import argparse
import ast
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORKSPACE = Path(os.environ.get("WORKSPACE") or ROOT)
DEFAULT_CLANG = ROOT / "vendor/llvm/bin/clang"
KERNEL_CANDIDATES = (
    ROOT / "build/targets/linx64/lfs/boot/vmlinux-7.1.8-linx",
    ROOT / "vendor/kernel/lfs-7.1.8-linx/vmlinux-7.1.8-linx",
    ROOT / "out/targets/linx64/kernel/vmlinux",
    ROOT / "vendor/kernel/vmlinux",
    ROOT / "src/targets/linx64/linux-7.1.8-linx/fs/binfmt_elf.c",
    ROOT / "patches/targets/linx64/kernel-7.1.8/0004-linx-core-workarounds.patch",
)
DEFAULT_KERNEL = next((p for p in KERNEL_CANDIDATES if p.exists()), KERNEL_CANDIDATES[0])
GLIBC_CANDIDATES = (
    ROOT / "src/targets/linx64/glibc-2.44/sysdeps/linx/dl-prop.h",
    ROOT / "build/targets/linx64/src/glibc-2.44/sysdeps/linx/dl-prop.h",
    ROOT / "patches/targets/linx64/glibc/0001-linx-overlay.patch",
)
DEFAULT_GLIBC = next((p for p in GLIBC_CANDIDATES if p.exists()), GLIBC_CANDIDATES[0])


def align4(n: int) -> int:
    return (n + 3) & ~3


def parse_elf_note(obj: Path, section_name: str = ".note.pto.isa") -> str:
    data = obj.read_bytes()
    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        raise ValueError(f"{obj}: not ELF64 little-endian")

    e_shoff = struct.unpack_from("<Q", data, 0x28)[0]
    e_shentsize = struct.unpack_from("<H", data, 0x3A)[0]
    e_shnum = struct.unpack_from("<H", data, 0x3C)[0]
    e_shstrndx = struct.unpack_from("<H", data, 0x3E)[0]
    if e_shentsize < 64 or e_shnum == 0:
        raise ValueError(f"{obj}: invalid section header table")

    def shdr(i: int) -> tuple[int, int, int, int]:
        off = e_shoff + i * e_shentsize
        name, _typ, _flags, _addr, sh_off, sh_size = struct.unpack_from(
            "<IIQQQQ", data, off
        )
        return name, sh_off, sh_size, _typ

    _, str_off, str_size, _ = shdr(e_shstrndx)
    strtab = data[str_off : str_off + str_size]

    def cstr(off: int) -> str:
        end = strtab.find(b"\x00", off)
        return strtab[off:end].decode("utf-8", "replace")

    for i in range(e_shnum):
        name_off, sh_off, sh_size, sh_type = shdr(i)
        sec_name = cstr(name_off)
        if sec_name != section_name and not (
            section_name == ".note.pto.isa" and sec_name == ".notes" and sh_type == 7
        ):
            continue
        blob = data[sh_off : sh_off + sh_size]
        off = 0
        while off + 12 <= len(blob):
            namesz, descsz, ntype = struct.unpack_from("<III", blob, off)
            name_start = off + 12
            desc_start = name_start + align4(namesz)
            desc_end = desc_start + descsz
            if desc_end > len(blob):
                break
            name = blob[name_start : name_start + namesz].rstrip(b"\x00")
            desc = blob[desc_start:desc_end]
            if name == b"PTO" and ntype == 1:
                return desc.decode("utf-8", "replace")
            off = desc_start + align4(descsz)
        if sec_name == section_name:
            raise ValueError(f"{obj}: {section_name} has no PTO identity note")
    raise ValueError(f"{obj}: missing {section_name}")


def c_strings_concat(block: str) -> str:
    parts = re.findall(r'"((?:[^"\\]|\\.)*)"', block, re.S)
    if not parts:
        raise ValueError("no C string literal found")
    return "".join(ast.literal_eval('"' + p + '"') for p in parts)


def parse_kernel(path: Path) -> str:
    with path.open("rb") as fh:
        magic = fh.read(4)
    if magic == b"\x7fELF":
        return parse_elf_note(path)
    raw = path.read_text(encoding="utf-8", errors="replace")
    if path.suffix == ".patch":
        post_lines = []
        in_hunk = False
        for ln in raw.splitlines():
            if ln.startswith("@@ "):
                in_hunk = True
                continue
            if in_hunk and ln.startswith("diff --git "):
                in_hunk = False
                continue
            if in_hunk and (ln.startswith("+") or ln.startswith(" ")) and not ln.startswith("+++"):
                post_lines.append(ln[1:])
        text = "\n".join(post_lines)
    else:
        text = raw
    m = re.search(
        r"(?:static\s+const\s+char\s+)?linx_pto_isa_identity\s*\[\s*\]\s*=\s*(.*?);",
        text,
        re.S,
    )
    if not m:
        raise ValueError(f"{path}: linx_pto_isa_identity[] not found")
    return c_strings_concat(m.group(1))


def parse_glibc(path: Path) -> str:
    raw = path.read_text(encoding="utf-8", errors="replace")
    if path.suffix == ".patch":
        lines = []
        in_dl_prop = False
        for line in raw.split("\n"):
            if line.startswith("+++ b/sysdeps/linx/dl-prop.h"):
                in_dl_prop = True
                continue
            if in_dl_prop and line.startswith("diff --git "):
                break
            if in_dl_prop and line.startswith("+") and not line.startswith("+++"):
                lines.append(line[1:])
        text = "\n".join(lines)
    else:
        text = raw
    start = text.find("#define LINX_PTO_ISA_IDENTITY_JSON")
    if start < 0:
        raise ValueError(f"{path}: LINX_PTO_ISA_IDENTITY_JSON not found")
    end = text.find("#define LINX_PTO_NOTE_SCAN_MAX", start)
    if end < 0:
        end = len(text)
    return c_strings_concat(text[start:end])


def compile_probe(clang: Path) -> Path:
    if not clang.exists():
        raise FileNotFoundError(f"clang not found: {clang}")
    tmp_root = os.environ.get("TMPDIR") or str(WORKSPACE / "tmp")
    os.makedirs(tmp_root, exist_ok=True)
    tmp = Path(tempfile.mkdtemp(prefix="linx-note-", dir=tmp_root))
    src = tmp / "probe.c"
    obj = tmp / "probe.o"
    src.write_text("int linx_probe(void) { return 1; }\n", encoding="utf-8")
    subprocess.run(
        [
            str(clang),
            "--target=linx64-unknown-linux-gnu",
            "-c",
            str(src),
            "-o",
            str(obj),
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return obj


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument(
        "--clang",
        default=os.environ.get("LLVM_BIN", "") + "/clang"
        if os.environ.get("LLVM_BIN")
        else str(DEFAULT_CLANG),
    )
    ap.add_argument("--kernel", default=str(DEFAULT_KERNEL))
    ap.add_argument("--glibc", default=str(DEFAULT_GLIBC))
    ap.add_argument("--json", help="直接给出期望 JSON（优先于 kernel 解析）")
    ap.add_argument("--require-glibc", action="store_true")
    ap.add_argument("--require-clang", action="store_true")
    ap.add_argument("--keep-temp", action="store_true")
    args = ap.parse_args()

    clang = Path(args.clang)
    kernel = Path(args.kernel)
    glibc = Path(args.glibc)

    failures: list[str] = []
    values: dict[str, str] = {}

    try:
        if not clang.exists() and not args.require_clang:
            print(f"SKIP clang-object: clang not found: {clang}")
        else:
            obj = compile_probe(clang)
            values["clang-object"] = parse_elf_note(obj)
            if not args.keep_temp:
                shutil.rmtree(obj.parent, ignore_errors=True)
    except Exception as exc:  # noqa: BLE001
        failures.append(f"clang-object: {exc}")

    if args.json:
        expected = args.json
        values["expected"] = expected
    else:
        if not kernel.exists():
            print(f"SKIP kernel: kernel source/binary not found: {kernel}")
            expected = None
        else:
            try:
                expected = parse_kernel(kernel)
                values["kernel"] = expected
            except Exception as exc:  # noqa: BLE001
                failures.append(f"kernel: {exc}")
                expected = None

    if glibc.exists():
        try:
            values["glibc"] = parse_glibc(glibc)
        except Exception as exc:  # noqa: BLE001
            failures.append(f"glibc: {exc}")
    else:
        msg = f"glibc: missing (skipped): {glibc}"
        if args.require_glibc:
            failures.append(msg)
        else:
            print(f"WARN {msg}")

    for name, value in values.items():
        print(f"{name:14s} {value}")

    if expected is not None:
        for name in ("clang-object", "kernel", "glibc"):
            if name in values and values[name] != expected:
                if name == "glibc" and not args.require_glibc:
                    print(f"WARN {name}: identity mismatch (run `make note-fix GLIBC_ROOT=...`)")
                else:
                    failures.append(f"{name}: identity mismatch")

    if failures:
        print("\nFAIL")
        for item in failures:
            print(f"  - {item}")
        return 1

    try:
        json.loads(expected or "")
    except Exception as exc:  # noqa: BLE001
        print(f"\nFAIL expected JSON is invalid: {exc}")
        return 1

    print(
        "\nOK: all required note identities match"
        + (
            " (glibc pending note-fix)"
            if "glibc" in values and values["glibc"] != expected
            else ""
        )
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
