#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
"""normalize-pto-note.py

把 LinxISA ELF 中的 .note.pto.isa 规范化成唯一的 184 字节记录。

规范记录由 config/components.lock 的 isa 段派生（禁止手写）：

  Elf64_Nhdr   namesz=4, descsz=165, type=PTO_NT_ISA_IDENTITY(1)
  name         "PTO\\0"
  desc         {"encoding_abi":"pto-isa-0.58.6-mode-function-v1",
                "encoding_projection_sha256":"a757...",
                "release":"0.58.6"}
  pad          3 x '\\0'

  12 + 4 + 165 + 3 = 184 bytes

gas/clang 每个目标文件各注入 1 条；GNU ld 最终链接通过 fixed-size
SEC_MERGE 去重。但 ld -r（glibc 的 libc_pic.os / librtld.os / gcrt1.o
等）不运行 merge，会把成员 note 顺序拼接（libc.so.6 曾达 1780 条 /
327520B）。本脚本用 objcopy --update-section 把已有 .note.pto.isa 重写
为单条 184B 记录；其它 section/符号/重定位不变。identity 不一致
（例如 0.58.3）或记录损坏时拒绝改写。

用法：
  normalize-pto-note.py [--check] [--objcopy PATH] [--lock PATH]
                        [--tmp-dir DIR] [--emit-record PATH] PATH...

  PATH 可为文件或目录（递归，不跟随符号链接）。
  --check 只检查不改写：发现重复/非规范 note 返回 1。
  --emit-record FILE 只写出从 lock 派生的 184B 规范记录后退出。

退出码：0 规范/成功；1 存在需要规范化或处理失败；2 输入/配置错误。
"""

from __future__ import annotations

import argparse
import json
import os
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_LOCK = ROOT / "config" / "components.lock"
DEFAULT_TGT = os.environ.get("LFS_TGT", "linx64-unknown-linux-gnu")

EM_LINXISA = 233
NOTE_SECTION = ".note.pto.isa"
NOTE_TYPE = 1
NOTE_NAMESZ = 4
CANONICAL_SIZE = 184


class NoteError(ValueError):
    pass


def load_identity(lock: Path) -> tuple[bytes, bytes, dict[str, str]]:
    """从 components.lock 派生 (184B 规范记录, JSON payload, isa 字段)。"""
    try:
        text = lock.read_text(encoding="utf-8")
    except OSError as exc:
        raise NoteError(f"cannot read {lock}: {exc}") from exc

    in_isa = False
    values: dict[str, str] = {}
    for line in text.splitlines():
        if re.match(r"^isa:\s*(#.*)?$", line):
            in_isa = True
            continue
        if not in_isa:
            continue
        if line and not line[0].isspace():
            break
        m = re.match(r'^\s+([A-Za-z0-9_]+):\s*"([^"]*)"\s*(?:#.*)?$', line)
        if m:
            values[m.group(1)] = m.group(2)

    for key in ("release", "abi", "projection_sha256"):
        if key not in values:
            raise NoteError(f"{lock}: isa.{key} missing")

    release = values["release"]
    abi = values["abi"]
    projection = values["projection_sha256"]
    if not re.fullmatch(r"[0-9a-f]{64}", projection):
        raise NoteError(f"{lock}: isa.projection_sha256 is not a sha256 hex digest")

    payload = (
        '{"encoding_abi":"%s","encoding_projection_sha256":"%s","release":"%s"}'
        % (abi, projection, release)
    ).encode("ascii")
    # 规范化校验：payload 必须是合法 JSON 且键一致。
    parsed = json.loads(payload.decode("ascii"))
    if (
        parsed.get("encoding_abi") != abi
        or parsed.get("encoding_projection_sha256") != projection
        or parsed.get("release") != release
    ):
        raise NoteError(f"{lock}: derived PTO identity JSON is inconsistent")

    pad = (4 - len(payload) % 4) % 4
    record = (
        struct.pack("<III", NOTE_NAMESZ, len(payload), NOTE_TYPE)
        + b"PTO\0"
        + payload
        + b"\0" * pad
    )
    if len(record) != CANONICAL_SIZE:
        raise NoteError(
            f"{lock}: canonical PTO note is {len(record)}B, expected "
            f"{CANONICAL_SIZE}B (payload={len(payload)}B)"
        )
    return record, payload, values


def locate_note_section(data: bytes):
    """返回 ("skip"|"missing"|"found", (offset, size, flags, entsize) | None)。"""
    if len(data) < 64 or data[:4] != b"\x7fELF":
        return "skip", None
    if data[4] != 2 or data[5] != 1:
        return "skip", None
    if struct.unpack_from("<H", data, 18)[0] != EM_LINXISA:
        return "skip", None

    e_shoff = struct.unpack_from("<Q", data, 0x28)[0]
    e_shentsize = struct.unpack_from("<H", data, 0x3A)[0]
    e_shnum = struct.unpack_from("<H", data, 0x3C)[0]
    e_shstrndx = struct.unpack_from("<H", data, 0x3E)[0]
    if e_shoff == 0:
        return "missing", None
    if e_shentsize < 64:
        raise NoteError(f"bad section header size {e_shentsize}")

    total = len(data)

    def shdr(i: int):
        off = e_shoff + i * e_shentsize
        if off < 0 or off + 64 > total:
            raise NoteError(f"section header {i} out of range")
        return struct.unpack_from("<IIQQQQIIQQ", data, off)

    first = shdr(0)
    if e_shnum == 0:
        e_shnum = first[5]
    if e_shstrndx == 0xFFFF:
        e_shstrndx = first[6]
    if e_shnum == 0 or e_shnum > 100000 or e_shstrndx >= e_shnum:
        raise NoteError("invalid section header table")

    shstr = shdr(e_shstrndx)
    str_off, str_size = shstr[4], shstr[5]
    if str_off + str_size > total:
        raise NoteError("shstrtab out of range")
    strtab = data[str_off:str_off + str_size]

    for i in range(e_shnum):
        name_off, _typ, flags, _addr, off, size, _link, _info, _align, entsize = shdr(i)
        if name_off >= len(strtab):
            continue
        end = strtab.find(b"\0", name_off)
        if end < 0:
            end = len(strtab)
        if strtab[name_off:end] != NOTE_SECTION.encode("ascii"):
            continue
        if off + size > total:
            raise NoteError(f"{NOTE_SECTION} out of range")
        return "found", (off, size, flags, entsize)

    return "missing", None


def classify_blob(blob: bytes, canonical: bytes, payload: bytes):
    """返回 (kind, records, message)；kind = ok|duplicate|mismatch|malformed。"""
    if blob == canonical:
        return "ok", 1, ""

    off = 0
    count = 0
    while off < len(blob):
        if len(blob) - off < 12:
            return "malformed", count, f"trailing {len(blob) - off} bytes at offset {off}"
        namesz, descsz, ntype = struct.unpack_from("<III", blob, off)
        name_start = off + 12
        desc_start = name_start + ((namesz + 3) & ~3)
        desc_end = desc_start + descsz
        rec_end = desc_start + ((descsz + 3) & ~3)
        if rec_end > len(blob) or desc_end > len(blob):
            return "malformed", count + 1, f"truncated record at offset {off}"
        name = blob[name_start:name_start + namesz]
        if namesz != NOTE_NAMESZ or name != b"PTO\0" or ntype != NOTE_TYPE:
            return "mismatch", count + 1, (
                f"unexpected note at offset {off} "
                f"(namesz={namesz}, type={ntype}, name={name!r})"
            )
        desc = blob[desc_start:desc_end]
        if desc != payload:
            text = desc.decode("utf-8", "replace")
            return "mismatch", count + 1, f"identity differs: {text[:160]}"
        count += 1
        off = rec_end

    if count == 0:
        return "malformed", 0, "empty note section"
    return "duplicate", count, ""


def default_objcopy() -> Path | None:
    tgt = os.environ.get("LFS_TGT", DEFAULT_TGT)
    cands: list[Path] = []
    env = os.environ.get("PTO_NOTE_OBJCOPY")
    if env:
        cands.append(Path(env))
    for base in (os.environ.get("LFS_TOOLS"), os.environ.get("LFS")):
        if not base:
            continue
        b = Path(base)
        cands.append(b / "bin" / f"{tgt}-objcopy")
        cands.append(b / "tools" / "bin" / f"{tgt}-objcopy")
    cands.extend(
        [
            ROOT / "build" / "lfs" / "tools" / "bin" / f"{tgt}-objcopy",
            ROOT / "out" / "binutils" / "bin" / f"{tgt}-objcopy",
        ]
    )
    seen: set[Path] = set()
    for cand in cands:
        if cand in seen:
            continue
        seen.add(cand)
        if cand.is_file() and os.access(cand, os.X_OK):
            return cand
    return None


def rewrite_file(path: Path, blob_path: Path, objcopy: Path, canonical: bytes) -> None:
    proc = subprocess.run(
        [
            str(objcopy),
            "--update-section",
            f"{NOTE_SECTION}={blob_path}",
            str(path),
        ],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip().splitlines()
        raise NoteError(
            f"objcopy failed (rc={proc.returncode})"
            + (f": {detail[0]}" if detail else "")
        )

    data = path.read_bytes()
    status, sec = locate_note_section(data)
    if status != "found" or sec is None:
        raise NoteError("post-rewrite: note section disappeared")
    off, size, _flags, _entsize = sec
    if size != CANONICAL_SIZE or data[off:off + size] != canonical:
        raise NoteError(
            f"post-rewrite: note is {size}B, expected canonical {CANONICAL_SIZE}B"
        )


def iter_files(paths: list[Path]):
    for p in paths:
        if p.is_dir():
            for dirpath, dirnames, filenames in os.walk(p, followlinks=False):
                dirnames[:] = sorted(
                    d
                    for d in dirnames
                    if not os.path.islink(os.path.join(dirpath, d))
                )
                for name in sorted(filenames):
                    yield Path(dirpath) / name
        else:
            yield p


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--check", action="store_true", help="只检查，不改写")
    ap.add_argument("--objcopy", type=Path, default=None, help="Linx objcopy 路径")
    ap.add_argument("--lock", type=Path, default=DEFAULT_LOCK, help="组件锁文件")
    ap.add_argument("--tmp-dir", type=Path, default=None, help="临时文件目录")
    ap.add_argument(
        "--emit-record",
        type=Path,
        default=None,
        metavar="FILE",
        help="写出 184B 规范记录后退出",
    )
    ap.add_argument("-v", "--verbose", action="store_true")
    ap.add_argument("paths", nargs="*", type=Path)
    args = ap.parse_args()

    try:
        canonical, payload, identity = load_identity(args.lock)
    except NoteError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    if args.emit_record is not None:
        try:
            args.emit_record.parent.mkdir(parents=True, exist_ok=True)
            args.emit_record.write_bytes(canonical)
        except OSError as exc:
            print(f"ERROR: cannot write {args.emit_record}: {exc}", file=sys.stderr)
            return 2
        print(
            f"wrote {args.emit_record} ({len(canonical)} bytes, "
            f"{identity['abi']}, release {identity['release']})"
        )
        return 0

    if not args.paths:
        ap.error("at least one PATH is required (or use --emit-record)")

    missing_paths = [p for p in args.paths if not p.exists()]
    if missing_paths:
        for p in missing_paths:
            print(f"ERROR: path not found: {p}", file=sys.stderr)
        return 2

    objcopy: Path | None
    if args.objcopy is not None:
        if not args.objcopy.is_file() or not os.access(args.objcopy, os.X_OK):
            print(f"ERROR: objcopy not executable: {args.objcopy}", file=sys.stderr)
            return 2
        objcopy = args.objcopy
    else:
        objcopy = default_objcopy()

    if args.tmp_dir is not None:
        tmpdir = args.tmp_dir
    else:
        tmpdir = Path(os.environ.get("TMPDIR") or (ROOT / "tmp"))
    try:
        tmpdir.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        print(f"ERROR: cannot create temp dir {tmpdir}: {exc}", file=sys.stderr)
        return 2

    stats = {
        "canonical": 0,
        "normalized": 0,
        "needed": 0,
        "missing": 0,
        "skipped": 0,
        "errors": 0,
    }
    blob_path: Path | None = None

    try:
        for path in iter_files(args.paths):
            if path.is_symlink() or not path.is_file():
                stats["skipped"] += 1
                continue
            try:
                with path.open("rb") as fh:
                    magic = fh.read(4)
                if magic != b"\x7fELF":
                    stats["skipped"] += 1
                    continue
                data = path.read_bytes()
                status, sec = locate_note_section(data)
            except (OSError, NoteError) as exc:
                stats["errors"] += 1
                print(f"ERROR: {path}: {exc}", file=sys.stderr)
                continue

            if status == "skip":
                stats["skipped"] += 1
                continue
            if status == "missing":
                stats["missing"] += 1
                if args.verbose:
                    print(f"missing: {path}")
                continue

            assert sec is not None
            off, size, _flags, _entsize = sec
            blob = data[off:off + size]
            kind, count, msg = classify_blob(blob, canonical, payload)

            if kind == "ok":
                stats["canonical"] += 1
                if args.verbose:
                    print(f"ok: {path}")
            elif kind == "duplicate":
                if args.check:
                    stats["needed"] += 1
                    print(
                        f"needs-normalize: {path} "
                        f"({count} records, {size}B -> {CANONICAL_SIZE}B)"
                    )
                    continue
                if objcopy is None:
                    stats["errors"] += 1
                    print(
                        f"ERROR: {path}: needs normalization but no Linx "
                        "objcopy found (build binutils-pass1 or pass --objcopy PATH)",
                        file=sys.stderr,
                    )
                    continue
                try:
                    if blob_path is None:
                        fd, name = tempfile.mkstemp(
                            prefix="pto-note-", suffix=".bin", dir=str(tmpdir)
                        )
                        with os.fdopen(fd, "wb") as fh:
                            fh.write(canonical)
                        blob_path = Path(name)
                    rewrite_file(path, blob_path, objcopy, canonical)
                except (OSError, NoteError) as exc:
                    stats["errors"] += 1
                    print(f"ERROR: {path}: {exc}", file=sys.stderr)
                    continue
                stats["normalized"] += 1
                print(
                    f"normalized: {path} "
                    f"({count} records, {size}B -> {CANONICAL_SIZE}B)"
                )
            else:
                stats["errors"] += 1
                print(f"ERROR: {path}: {msg}", file=sys.stderr)
    finally:
        if blob_path is not None:
            try:
                blob_path.unlink()
            except OSError:
                pass

    if args.check:
        print(
            "summary: "
            f"canonical={stats['canonical']} needs-normalize={stats['needed']} "
            f"missing={stats['missing']} skipped={stats['skipped']} "
            f"errors={stats['errors']}"
        )
    else:
        print(
            "summary: "
            f"canonical={stats['canonical']} normalized={stats['normalized']} "
            f"missing={stats['missing']} skipped={stats['skipped']} "
            f"errors={stats['errors']}"
        )

    if stats["errors"]:
        return 1
    if args.check and stats["needed"]:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
