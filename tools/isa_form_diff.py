#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
"""v0.58 ISA form differential harness.

For every instruction form in the authoritative LinxISA JSON catalog:
  1. synthesize one legal encoding (honoring != / one-of / reserved constraints);
  2. disassemble the raw bytes with GNU objdump and vendor LLVM llvm-objdump;
  3. round-trip the LLVM disassembly through GNU as and vendor LLVM clang;
  4. emit a per-form TSV report and a summary JSON.

This is a conformance-measurement harness: it reports GNU/LLVM gaps instead of
silently skipping forms.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import re
import shutil
import struct
import subprocess
import tempfile
from collections import Counter
from pathlib import Path

DEFAULT_ISA = Path(__file__).resolve().parent.parent / "vendor/isa/linxisa-v0.58.json"
ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUT_DIR = Path(os.environ.get("LOGS_ROOT", str(ROOT / "logs"))) / "isa-forms-diff"
DEFAULT_TMP_DIR = Path(os.environ.get("TMPDIR", str(ROOT / "tmp")))

def load_isa(path: Path) -> dict:
    with path.open(encoding="utf-8") as fh:
        return json.load(fh)


def _field_defs(data: dict) -> dict:
    return data.get("field_definitions", {}).get("fields", {})


def choose_values(item: dict, field_defs: dict) -> dict[str, int]:
    parts = item.get("encoding", {}).get("parts", [])
    widths: dict[str, int] = {}
    for part in parts:
        for field in part.get("fields", []):
            name = field["name"]
            widths.setdefault(name, 0)
            for piece in field.get("pieces", []):
                widths[name] = max(
                    widths[name],
                    int(piece.get("value_lsb", 0)) + int(piece.get("width", 0)),
                )

    not_equal: dict[str, set[int]] = {}
    one_of: dict[str, list[int]] = {}
    for part in parts:
        for c in part.get("constraints", []):
            if c.get("op") == "!=":
                not_equal.setdefault(c["field"], set()).add(int(c["value"]))
    for c in item.get("pto_source_constraints") or []:
        op = c.get("operator")
        name = c.get("field")
        if op == "not-equal":
            not_equal.setdefault(name, set()).add(int(c["value"]))
        elif op == "one-of":
            one_of[name] = [int(v) for v in c.get("values", [])]

    values: dict[str, int] = {}
    for name, width in widths.items():
        width = max(width, 1)
        maxv = (1 << width) - 1
        reserved = set()
        fd = field_defs.get(name, {})
        if isinstance(fd, dict):
            reserved = {int(v) for v in fd.get("reserved_values", []) if int(v) <= maxv}
        excluded = not_equal.get(name, set()) | reserved
        namespace = fd.get("namespace") if isinstance(fd, dict) else None
        is_register = (
            namespace == "register-or-identifier"
            or (namespace is None and re.search(r"^(Reg|SrcL$|SrcR$|SrcP$|SrcD$)", name))
        )

        if name in one_of:
            candidates = list(one_of[name])
            if is_register:
                preferred = [v for v in (2, 3, 1, 0) if v in candidates]
                candidates = preferred + [v for v in candidates if v not in preferred]
        elif is_register:
            candidates = [2, 3, 1, 0, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
        else:
            candidates = list(range(0, min(maxv + 1, 64)))

        chosen = None
        for v in candidates:
            if 0 <= v <= maxv and v not in excluded:
                chosen = v
                break
        if chosen is None:
            for v in range(maxv + 1):
                if v not in excluded:
                    chosen = v
                    break
        if chosen is None:
            raise ValueError(f"no legal value for field {name} (width={width})")
        values[name] = chosen
    return values


def encode_item(item: dict, field_defs: dict) -> tuple[bytes, dict[str, int]]:
    values = choose_values(item, field_defs)
    enc_parts = item.get("encoding", {}).get("parts", [])
    top_parts = item.get("parts", [])
    if not enc_parts or not top_parts:
        raise ValueError("missing encoding parts")

    word = 0
    offset = 0
    for top, enc in zip(top_parts, enc_parts):
        width_bits = int(top.get("width_bits", enc.get("width_bits", 0)))
        for seg in top.get("segments", []):
            if "const" in seg:
                width = int(seg.get("width", 0))
                value = int(seg["const"]["value"]) & ((1 << width) - 1)
                word |= value << (offset + int(seg["lsb"]))
        offset += width_bits

    offset = 0
    for top, enc in zip(top_parts, enc_parts):
        width_bits = int(top.get("width_bits", enc.get("width_bits", 0)))
        for field in enc.get("fields", []):
            name = field["name"]
            if name not in values:
                raise ValueError(f"field {name} has no chosen value")
            value = values[name]
            for piece in field.get("pieces", []):
                width = int(piece.get("width", 0))
                value_lsb = int(piece.get("value_lsb", 0))
                piece_value = (value >> value_lsb) & ((1 << width) - 1)
                word |= piece_value << (offset + int(piece["insn_lsb"]))
        offset += width_bits

    nbytes = (int(item.get("length_bits", 0)) + 7) // 8
    if nbytes == 0:
        raise ValueError("bad length_bits")
    return word.to_bytes(nbytes, "little"), values


def parse_disasm(text: str) -> list[str]:
    lines: list[str] = []
    for line in text.splitlines():
        m = re.match(r"^\s*[0-9a-f]+:\s*(.*)$", line)
        if not m:
            continue
        insn = m.group(1).strip()
        if not insn:
            continue
        lines.append(insn)
    return lines


def normalize_text(text: str) -> str:
    """Canonicalize assembly text for semantic comparison.

    Case, comma placement, whitespace and numeric radix are formatting
    details; modifiers (`.neg`), operand counts and register/selector names
    are not, so they stay visible to the diff.
    """
    text = re.sub(r"#.*$", "", text)
    text = re.sub(r"\s*->\s*", " -> ", text)
    text = text.lower()

    def _num(match: re.Match[str]) -> str:
        try:
            return str(int(match.group(0), 0))
        except ValueError:
            return match.group(0)

    text = re.sub(r"\b0x[0-9a-f]+\b", _num, text)
    text = re.sub(r",", " ", text)
    text = re.sub(r"\s+", " ", text.strip())
    return text


def _tokens(text: str) -> list[str]:
    return re.findall(r"->|[a-z_][a-z0-9_.]*|-?\d+|[^\s]", normalize_text(text))


def disasm_root_cause(gnu: str, llvm: str) -> str:
    gt, lt = _tokens(gnu), _tokens(llvm)
    if gt == lt:
        return "format"
    if len(gt) != len(lt):
        return "operand_count"
    return "operand_value"


def last_error_line(stderr: str) -> str:
    lines = [ln.strip() for ln in stderr.splitlines() if ln.strip()]
    for ln in reversed(lines):
        if "Error:" in ln or "error:" in ln or "fatal error:" in ln:
            return ln[:240]
    return lines[-1][:240] if lines else ""


def gas_root_cause(stderr: str) -> str:
    msg = last_error_line(stderr)
    if "unrecognized instruction" in msg:
        return "missing_asm_form"
    if "unknown" in msg and "keyword" in msg:
        return "missing_keyword"
    if "internal:" in msg:
        return "gas_internal"
    return "gas_reject"


def text_bytes(elf: Path) -> bytes | None:
    data = elf.read_bytes()
    if len(data) < 0x40 or data[:4] != b"\x7fELF":
        return None
    shoff = struct.unpack_from("<Q", data, 0x28)[0]
    shent = struct.unpack_from("<H", data, 0x3A)[0]
    shnum = struct.unpack_from("<H", data, 0x3C)[0]
    shstrndx = struct.unpack_from("<H", data, 0x3E)[0]

    def section(i: int):
        return struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shent)

    _, _, _, _, str_off, str_size = section(shstrndx)[:6]
    strtab = data[str_off:str_off + str_size]

    def name_at(off: int) -> str:
        end = strtab.find(b"\0", off)
        return strtab[off:end].decode(errors="replace")

    for i in range(shnum):
        sh = section(i)
        name = name_at(sh[0])
        if name == ".text":
            off, size = sh[4], sh[5]
            return data[off:off + size]
    return None


def run_cmd(cmd: list[str], cwd: Path | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=cwd, text=True, capture_output=True)


def evaluate_form(item: dict, data: dict, tools: dict[str, str], work: Path) -> dict:
    form_id = item.get("id", "")
    mnemonic = item.get("mnemonic", "")
    length = item.get("length_bits", 0)
    result = {
        "id": form_id,
        "mnemonic": mnemonic,
        "length_bits": length,
        "encoding_hex": "",
        "values": "",
        "encode_status": "ok",
        "gnu_disasm": "",
        "llvm_disasm": "",
        "disasm_status": "not_run",
        "gas_asm": "",
        "llvm_asm": "",
        "asm_status": "not_run",
        "disasm_root": "",
        "asm_root": "",
        "detail": "",
    }
    try:
        raw, values = encode_item(item, _field_defs(data))
    except Exception as exc:  # noqa: BLE001 - report per-form failure
        result["encode_status"] = "error"
        result["detail"] = f"encode: {exc}"
        return result

    result["encoding_hex"] = raw.hex()
    result["values"] = ",".join(f"{k}={v}" for k, v in sorted(values.items()))

    form_dir = work / form_id
    form_dir.mkdir(parents=True, exist_ok=True)
    raw_s = form_dir / "raw.s"
    raw_o = form_dir / "raw.o"
    raw_s.write_text(
        ".text\n.byte " + ",".join(str(b) for b in raw) + "\n",
        encoding="utf-8",
    )

    r = run_cmd([tools["as"], "-o", str(raw_o), str(raw_s)])
    if r.returncode != 0:
        result["encode_status"] = "as_failed"
        result["detail"] = r.stderr.strip().replace("\n", " ")[:300]
        return result

    g = run_cmd([tools["objdump"], "-d", "-z", "--no-show-raw-insn", str(raw_o)])
    l = run_cmd([tools["llvm_objdump"], "-d", "--no-show-raw-insn", str(raw_o)])
    glines = parse_disasm(g.stdout)
    llines = parse_disasm(l.stdout)
    gtext = " ; ".join(glines)
    ltext = " ; ".join(llines)
    result["gnu_disasm"] = gtext
    result["llvm_disasm"] = ltext

    g_bad = (not glines) or any(x.startswith(".byte") or x.startswith(".word") for x in glines)
    l_bad = (not llines) or any("unknown" in x.lower() for x in llines)
    if g_bad or l_bad:
        result["disasm_status"] = "decode_fail"
        result["disasm_root"] = "llvm_decode_fail" if l_bad else "gnu_decode_fail"
        if g_bad:
            result["detail"] += " gnu_decode_fail"
        if l_bad:
            result["detail"] += " llvm_decode_fail"
    elif len(glines) != 1 or len(llines) != 1:
        result["disasm_status"] = "multi_insn"
        result["disasm_root"] = "multi_insn"
    elif normalize_text(gtext) == normalize_text(ltext):
        result["disasm_status"] = "match"
    else:
        result["disasm_status"] = "diff"
        result["disasm_root"] = disasm_root_cause(gtext, ltext)

    # Assembler round-trip: use the LLVM canonical disassembly as source.
    if len(llines) != 1 or l_bad:
        result["asm_status"] = "skipped"
        return result

    asm_text = llines[0]
    gas_s = form_dir / "gas.s"
    gas_o = form_dir / "gas.o"
    llvm_s = form_dir / "llvm.s"
    llvm_o = form_dir / "llvm.o"
    gas_s.write_text(f".text\n{asm_text}\n", encoding="utf-8")
    llvm_s.write_text(f".text\n{asm_text}\n", encoding="utf-8")

    gas = run_cmd([tools["as"], "-o", str(gas_o), str(gas_s)])
    llvm = run_cmd(
        [
            tools["clang"],
            "--target=linx64-unknown-linux-gnu",
            "-c",
            str(llvm_s),
            "-o",
            str(llvm_o),
        ]
    )
    result["gas_asm"] = "ok" if gas.returncode == 0 else "fail"
    result["llvm_asm"] = "ok" if llvm.returncode == 0 else "fail"
    if gas.returncode != 0:
        result["asm_status"] = "gas_unsupported"
        result["asm_root"] = gas_root_cause(gas.stderr)
        err = last_error_line(gas.stderr)
        result["detail"] += " gas_err=" + (err if err else "gas failed")
        return result
    if llvm.returncode != 0:
        result["asm_status"] = "llvm_asm_fail"
        result["asm_root"] = "llvm_reject"
        err = last_error_line(llvm.stderr)
        result["detail"] += " llvm_asm_err=" + (err if err else "llvm failed")
        return result

    gb = text_bytes(gas_o)
    lb = text_bytes(llvm_o)
    if gb is None or lb is None:
        result["asm_status"] = "text_extract_fail"
    elif gb != lb:
        result["asm_status"] = "asm_diff"
        result["detail"] += f" gas={gb.hex()} llvm={lb.hex()}"
    elif gb == raw:
        result["asm_status"] = "match"
    else:
        result["asm_status"] = "canonical_diff"
        result["detail"] += f" roundtrip={gb.hex()} raw={raw.hex()}"
    return result


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--isa", type=Path, default=DEFAULT_ISA)
    ap.add_argument("--as", dest="as_bin", default=str(ROOT / "out/targets/linx64/binutils/bin/linx64-unknown-linux-gnu-as"))
    ap.add_argument("--objdump", default=str(ROOT / "out/targets/linx64/binutils/bin/linx64-unknown-linux-gnu-objdump"))
    ap.add_argument("--clang", default=str(Path(os.environ.get("LLVM_BIN", str(ROOT / "vendor/llvm/bin"))) / "clang"))
    ap.add_argument("--llvm-objdump", default=str(Path(os.environ.get("LLVM_BIN", str(ROOT / "vendor/llvm/bin"))) / "llvm-objdump"))
    ap.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR)
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--strict", action="store_true", help="exit 1 unless every form matches")
    args = ap.parse_args()

    tool_paths = {
        "as": args.as_bin,
        "objdump": args.objdump,
        "clang": args.clang,
        "llvm_objdump": args.llvm_objdump,
    }
    for name, path in tool_paths.items():
        if not Path(path).exists():
            raise SystemExit(f"missing tool {name}: {path}")

    data = load_isa(args.isa)
    items = data["instructions"]
    if args.limit:
        items = items[: args.limit]

    args.out_dir.mkdir(parents=True, exist_ok=True)
    DEFAULT_TMP_DIR.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="isa-forms-", dir=str(DEFAULT_TMP_DIR)))
    tools = tool_paths

    results: list[dict] = []
    jobs = max(1, min(args.jobs, 2))
    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as pool:
            futs = [pool.submit(evaluate_form, item, data, tools, work) for item in items]
            for fut in concurrent.futures.as_completed(futs):
                results.append(fut.result())
    finally:
        shutil.rmtree(work, ignore_errors=True)

    results.sort(key=lambda r: r["id"])
    report = args.out_dir / "isa-forms-report.tsv"
    cols = [
        "id", "mnemonic", "length_bits", "encoding_hex", "values",
        "encode_status", "gnu_disasm", "llvm_disasm", "disasm_status",
        "gas_asm", "llvm_asm", "asm_status", "disasm_root", "asm_root", "detail",
    ]
    with report.open("w", encoding="utf-8") as fh:
        fh.write("\t".join(cols) + "\n")
        for r in results:
            vals = []
            for c in cols:
                v = str(r.get(c, "")).replace("\t", " ").replace("\n", " ").replace("\r", " ")
                vals.append(v)
            fh.write("\t".join(vals) + "\n")

    def overall(r: dict) -> str:
        if r["encode_status"] != "ok":
            return "encode_error"
        if r["disasm_status"] != "match":
            return f"disasm_{r['disasm_status']}"
        if r["asm_status"] == "match":
            return "PASS"
        if r["asm_status"] == "canonical_diff":
            return "PASS_canonical"
        if r["asm_status"] in ("gas_unsupported", "asm_diff"):
            return "ASM_GAP"
        if r["asm_status"] == "skipped":
            return "ASM_SKIPPED"
        return f"ASM_{r['asm_status']}"

    counts = Counter(overall(r) for r in results)
    summary = {
        "isa": data.get("isa"),
        "version": data.get("version"),
        "total_forms": len(items),
        "overall": dict(sorted(counts.items())),
        "disasm": dict(sorted(Counter(r["disasm_status"] for r in results).items())),
        "disasm_roots": dict(sorted(Counter(
            r["disasm_root"] for r in results if r["disasm_root"]).items())),
        "asm": dict(sorted(Counter(r["asm_status"] for r in results).items())),
        "asm_roots": dict(sorted(Counter(
            r["asm_root"] for r in results if r["asm_root"]).items())),
        "report": str(report),
    }
    summary_path = args.out_dir / "summary.json"
    summary_path.write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps(summary, indent=2, ensure_ascii=False))

    if args.strict:
        return 0 if counts.get("PASS", 0) == len(items) else 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
