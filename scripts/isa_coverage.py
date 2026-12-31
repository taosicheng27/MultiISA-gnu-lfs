#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
"""Five-ISA LFS coverage evaluator.

读取每个 ISA 子模块的：
  - isa-config-table.tsv   （配置表：module TOML/target.env 一致性）
  - isa-eval-checklist.tsv （L0-L4 ISA/LFS 覆盖度评测清单）
并输出五架构覆盖度报告。
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

import isa_config as ic

ROOT = ic.ROOT
WORKSPACE = ROOT
LOG_ROOT = WORKSPACE / "logs"
REPORT_TSV = LOG_ROOT / "isa-coverage.tsv"
REPORT_JSON = LOG_ROOT / "isa-coverage.json"


def resolve_work_path(rel: str) -> Path:
    """logs/ 指向工作区父目录的 logs；其余指向 works。"""
    if rel.startswith("logs/"):
        return WORKSPACE / rel
    return ROOT / rel


def module_data(isa: str) -> tuple[Path, dict[str, Any]]:
    _reg, modules = ic.load_registry()
    mdir = ROOT / modules[isa]["path"]
    data: dict[str, Any] = {
        "isa": ic.load_toml(mdir / "isa.toml"),
        "kernel": ic.load_toml(mdir / "kernel.toml"),
        "qemu": ic.load_toml(mdir / "qemu.toml"),
        "boot": ic.load_toml(mdir / "boot.toml"),
        "lfs": ic.load_toml(mdir / "lfs.toml"),
        "conformance": ic.load_toml(mdir / "conformance.toml"),
    }
    return mdir, data


def resolve_source(mdir: Path, source: str) -> Any:
    """解析 isa-config-table.tsv 的 source 字段，如 isa.toml:profile.baseline。"""
    if ":" not in source:
        raise KeyError(f"bad source spec: {source}")
    fname, dotted = source.split(":", 1)
    data: Any = ic.load_toml(mdir / fname)
    for part in dotted.split("."):
        if isinstance(data, dict) and part in data:
            data = data[part]
        else:
            raise KeyError(f"source not found: {source}")
    return data


def value_to_str(value: Any) -> str:
    if isinstance(value, list):
        return ",".join(str(x) for x in value)
    if isinstance(value, bool):
        return "true" if value else "false"
    return str(value)


def validate_config_table(target: str, isa: str, mdir: Path) -> tuple[bool, list[str], int, int]:
    """校验 isa-config-table.tsv；返回 (ok, errors, filled_required, total_required)。"""
    errors: list[str] = []
    path = mdir / "isa-config-table.tsv"
    if not path.is_file():
        return False, [f"missing {path}"], 0, 0
    header, rows = ic.read_tsv(path)
    if header[:6] != ["key", "value", "source", "env_var", "required", "notes"]:
        errors.append(f"bad header: {header}")
    env_path = ROOT / "config" / "targets" / target / "target.env"
    env = ic.parse_target_env(env_path) if env_path.is_file() else {}
    if not env:
        errors.append(f"target.env missing/unparsable: {env_path}")
    total_req = 0
    filled_req = 0
    for r in rows:
        key = r.get("key", "")
        value = r.get("value", "")
        required = r.get("required", "").lower() == "yes"
        if required:
            total_req += 1
            if value:
                filled_req += 1
            else:
                errors.append(f"{key}: empty required value")
        source = r.get("source", "")
        if source:
            try:
                actual_source = value_to_str(resolve_source(mdir, source))
                if actual_source != value:
                    errors.append(f"{key}: value={value!r} != {source}={actual_source!r}")
            except Exception as e:  # noqa: BLE001
                errors.append(f"{key}: source error: {e}")
        env_var = r.get("env_var", "")
        if env_var and value:
            if env_var not in env:
                errors.append(f"{key}: {env_var} missing in target.env")
            else:
                raw_env = env[env_var]
                if "$" in raw_env:
                    # 例如 linx64 的 $QEMU_SYSTEM/$QEMU_USER 由 versions.env 展开
                    continue
                norm_env = ic.normalize_env_path(raw_env)
                if norm_env != value:
                    errors.append(f"{key}: {env_var}={raw_env!r} != table value={value!r}")
    return not errors, errors, filled_req, total_req


def validate_instruction_list(isa: str, mdir: Path, isa_data: dict[str, Any]) -> tuple[bool, list[str], dict[str, Any]]:
    errors: list[str] = []
    path = mdir / "isa-instruction-list.tsv"
    if not path.is_file():
        return False, [f"missing {path}"], {}
    header, rows = ic.read_tsv(path)
    want = ["id", "group", "extension", "examples", "probe", "required", "notes"]
    if header[:7] != want:
        errors.append(f"bad header: {header}")
    ids: set[str] = set()
    row_ext: set[str] = set()
    required_rows = 0
    groups: set[str] = set()
    for r in rows:
        rid = r.get("id", "")
        if not rid:
            errors.append("row missing id")
        elif rid in ids:
            errors.append(f"duplicate id: {rid}")
        ids.add(rid)
        ext = r.get("extension", "")
        if ext:
            row_ext.add(ext)
            row_ext.add(ext.replace("(optional)", ""))
        grp = r.get("group", "")
        if grp:
            groups.add(grp)
        req = r.get("required", "").lower() == "yes"
        if req:
            required_rows += 1
            for col in ("group", "extension", "examples", "probe"):
                if not r.get(col, "").strip():
                    errors.append(f"{rid}: empty required column {col}")
    profile = isa_data.get("profile", {})
    expected = [x for x in [profile.get("baseline", "")] + list(profile.get("extensions", [])) if x]
    covered = 0
    for ex in expected:
        if ex in row_ext or ex.replace("(optional)", "") in row_ext:
            covered += 1
        else:
            errors.append(f"missing extension coverage: {ex}")
    stats = {
        "groups": len(groups),
        "rows": len(rows),
        "required_rows": required_rows,
        "declared_extensions": len(expected),
        "covered_extensions": covered,
    }
    return not errors, errors, stats


def make_placeholders(target: str, isa: str, data: dict[str, Any]) -> dict[str, str]:
    isa_t = data["isa"]
    kernel = data["kernel"]
    boot = data["boot"]
    qemu = data["qemu"]
    return {
        "target": target,
        "isa": isa,
        "triplet": str(isa_t.get("triplet", "")),
        "elf_machine": str(isa_t.get("elf_machine", "")),
        "dynamic_loader_path": str(isa_t.get("dynamic_loader_path", "")),
        "image_file": str(boot.get("image_file", "")),
        "disk_image": str(boot.get("disk_image", "")),
        "kernel_boot_image": str(kernel.get("boot_image", "")),
        "qemu_system_binary": str(qemu.get("system_binary", "")),
        "qemu_user_binary": str(qemu.get("user_binary", "")),
        "user_static": str(qemu.get("user_static_binary", "")),
    }


def expand(text: str, ph: dict[str, str]) -> str:
    out = text
    for k, v in ph.items():
        out = out.replace("{" + k + "}", v)
    return out


def evaluate_row(
    row: dict[str, str],
    target: str,
    isa: str,
    data: dict[str, Any],
    env: dict[str, str],
    ph: dict[str, str],
    table_ok: bool,
    table_errors: list[str],
    instr_ok: bool = False,
    instr_errors: list[str] | None = None,
) -> tuple[str, str]:
    ctype = row.get("check_type", "")
    arg = expand(row.get("arg", ""), ph)
    expected = expand(row.get("expected", ""), ph)
    if ctype == "config-table-valid":
        return ("PASS" if table_ok else "FAIL"), ("all rows valid" if table_ok else "; ".join(table_errors[:2]))
    if ctype == "instruction-list-valid":
        errs = instr_errors or []
        return ("PASS" if instr_ok else "FAIL"), ("all groups/extensions covered" if instr_ok else "; ".join(errs[:2]))
    if ctype == "config-eq":
        actual = env.get(arg, "")
        return ("PASS" if actual == expected else "FAIL"), f"{arg}={actual!r}"
    path = resolve_work_path(arg)
    if ctype == "file-exists":
        ok = path.is_file()
        return ("PASS" if ok else "FAIL"), str(path)
    if ctype == "file-nonempty":
        ok = path.is_file() and path.stat().st_size > 0
        return ("PASS" if ok else "FAIL"), f"{path} size={path.stat().st_size if path.exists() else 'missing'}"
    if ctype == "dir-exists":
        ok = path.is_dir()
        return ("PASS" if ok else "FAIL"), str(path)
    if ctype == "stamps-done":
        want = int(expected or "1")
        count = len(list(path.glob("*.done"))) if path.is_dir() else 0
        return ("PASS" if count >= want else "FAIL"), f"{count}/{want} stamps"
    if ctype == "evidence-pass":
        evidence = resolve_work_path(arg)
        if not evidence.is_file():
            return "FAIL", f"missing {evidence}"
        _h, rows = ic.read_tsv(evidence)
        hit = next((r for r in rows if r.get("target") == target), None)
        if not hit:
            return "FAIL", f"no evidence row for {target}"
        stages = int(hit.get("stages", "0") or "0")
        want = int(expected or "0")
        ok = hit.get("status") == "PASS" and stages >= want
        return ("PASS" if ok else "FAIL"), f"status={hit.get('status')} stages={stages}"
    if ctype == "file-contains":
        if not path.is_file():
            return "FAIL", f"missing {path}"
        text = path.read_text(encoding="utf-8", errors="replace")
        ok = expected in text
        return ("PASS" if ok else "FAIL"), f"expected {expected!r}"
    return "FAIL", f"unsupported check_type {ctype!r}"


def evaluate_target(target: str, isa: str) -> tuple[list[dict[str, str]], dict[str, Any]]:
    mdir, data = module_data(isa)
    env_path = ROOT / "config" / "targets" / target / "target.env"
    env = ic.parse_target_env(env_path) if env_path.is_file() else {}
    ph = make_placeholders(target, isa, data)
    table_ok, table_errors, filled_req, total_req = validate_config_table(target, isa, mdir)
    instr_ok, instr_errors, instr_stats = validate_instruction_list(isa, mdir, data["isa"])
    checklist = mdir / "isa-eval-checklist.tsv"
    if not checklist.is_file():
        return [], {"error": f"missing {checklist}"}
    header, rows = ic.read_tsv(checklist)
    results: list[dict[str, str]] = []
    by_level: dict[str, list[int]] = {"L0": [0, 0], "L1": [0, 0], "L2": [0, 0], "L3": [0, 0], "L4": [0, 0]}
    for row in rows:
        status, detail = evaluate_row(
            row, target, isa, data, env, ph, table_ok, table_errors, instr_ok, instr_errors
        )
        req = row.get("required", "yes").lower() == "yes"
        results.append(
            {
                "target": target,
                "isa": isa,
                "id": row.get("id", ""),
                "level": row.get("level", ""),
                "category": row.get("category", ""),
                "item": row.get("item", ""),
                "check_type": row.get("check_type", ""),
                "required": "yes" if req else "no",
                "status": status,
                "detail": detail,
            }
        )
        if req:
            lv = row.get("level", "")
            if lv in by_level:
                by_level[lv][1] += 1
                if status == "PASS":
                    by_level[lv][0] += 1
    passed = sum(1 for r in results if r["required"] == "yes" and r["status"] == "PASS")
    total = sum(1 for r in results if r["required"] == "yes")
    summary = {
        "target": target,
        "isa": isa,
        "config_table": {
            "ok": table_ok,
            "filled_required": filled_req,
            "total_required": total_req,
            "errors": table_errors,
        },
        "instruction_list": {
            "ok": instr_ok,
            "errors": instr_errors,
            **instr_stats,
        },
        "checklist": {
            "passed": passed,
            "total": total,
            "percent": round(100.0 * passed / total, 1) if total else 0.0,
            "by_level": {
                lv: {
                    "passed": p,
                    "total": t,
                    "percent": round(100.0 * p / t, 1) if t else 0.0,
                }
                for lv, (p, t) in by_level.items()
            },
        },
    }
    return results, summary


def cmd_check(args: argparse.Namespace) -> int:
    _reg, modules = ic.load_registry()
    targets = [args.target] if args.target else [modules[i].get("target", i) for i in modules]
    all_rows: list[dict[str, str]] = []
    summaries: list[dict[str, Any]] = []
    failed = 0
    for target in targets:
        isa, _binding, _path = ic.binding_for(target)
        if isa not in modules:
            print(f"FAIL {target}: unknown ISA {isa}", file=sys.stderr)
            failed += 1
            continue
        rows, summary = evaluate_target(target, isa)
        all_rows.extend(rows)
        if "error" in summary:
            print(f"FAIL {target}: {summary['error']}", file=sys.stderr)
            failed += 1
            continue
        summaries.append(summary)
        bad = [r for r in rows if r["required"] == "yes" and r["status"] != "PASS"]
        failed += len(bad)

    if args.verbose:
        for r in all_rows:
            print(
                "\t".join(
                    r[k]
                    for k in (
                        "target",
                        "isa",
                        "id",
                        "level",
                        "category",
                        "item",
                        "check_type",
                        "required",
                        "status",
                        "detail",
                    )
                )
            )

    print("== five-ISA LFS coverage ==")
    print(f"{'target':<12} {'L0':<9} {'L1':<9} {'L2':<9} {'L3':<9} {'L4':<9} {'overall':<9} {'config-table':<14} instructions")
    for s in summaries:
        lv = s["checklist"]["by_level"]

        def fmt(d: dict[str, Any]) -> str:
            return f"{d['passed']}/{d['total']}"

        ct = s["config_table"]
        il = s.get("instruction_list", {})
        print(
            f"{s['target']:<12} {fmt(lv['L0']):<9} {fmt(lv['L1']):<9} {fmt(lv['L2']):<9} "
            f"{fmt(lv['L3']):<9} {fmt(lv['L4']):<9} "
            f"{s['checklist']['passed']}/{s['checklist']['total']} ({s['checklist']['percent']}%) "
            f"{'PASS' if ct['ok'] else 'FAIL'} ({ct['filled_required']}/{ct['total_required']})"
            f"{' ' * 2}{'PASS' if il.get('ok') else 'FAIL'} "
            f"({il.get('rows', 0)} instr rows, {il.get('covered_extensions', 0)}/{il.get('declared_extensions', 0)} ext)"
        )
    if failed:
        print(f"RESULT: FAIL ({failed} required checklist failures)")
    else:
        print(f"RESULT: PASS ({len(summaries)} targets, all required checks passed)")

    if args.write:
        REPORT_TSV.parent.mkdir(parents=True, exist_ok=True)
        cols = [
            "target", "isa", "id", "level", "category", "item",
            "check_type", "required", "status", "detail",
        ]
        with REPORT_TSV.open("w", encoding="utf-8") as f:
            f.write("\t".join(cols) + "\n")
            for r in all_rows:
                f.write("\t".join(r[k] for k in cols) + "\n")
        REPORT_JSON.write_text(
            json.dumps(
                {"reports": summaries, "rows": all_rows},
                ensure_ascii=False,
                indent=2,
            )
            + "\n",
            encoding="utf-8",
        )
        print(f"wrote {REPORT_TSV}")
        print(f"wrote {REPORT_JSON}")
    return 1 if failed else 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Five-ISA LFS coverage evaluator")
    sub = ap.add_subparsers(dest="cmd")
    p = sub.add_parser("check", help="evaluate ISA coverage checklist")
    p.add_argument("--target", default=None, help="only evaluate one target")
    p.add_argument("-v", "--verbose", action="store_true", help="print per-row results")
    p.add_argument("--write", action="store_true", help="write logs/isa-coverage.{tsv,json}")
    p.set_defaults(func=cmd_check)
    args = ap.parse_args()
    if not getattr(args, "cmd", None):
        args.target = None
        args.verbose = False
        args.write = False
        return cmd_check(args)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
