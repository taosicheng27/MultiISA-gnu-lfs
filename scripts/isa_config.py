#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
"""Five-ISA configuration management CLI (isa-core).

命令：
  validate [--all]            校验 registry、五个 ISA 子模块、target 绑定及 target.env 一致性
  resolve --target <target>   输出合并后的 ISA 配置 JSON
  env --target <target>       输出 shell 可 source 的 ISA 公共环境变量
  matrix                      输出五目标 ISA/ABI/内核/启动概览
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import tomllib
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
ISA_ROOT = ROOT / "config" / "isa"
SCHEMA_PATH = ISA_ROOT / "core" / "schema" / "isa-module.schema.json"
MODULE_FILES = (
    "isa",
    "toolchain",
    "kernel",
    "qemu",
    "boot",
    "lfs",
    "conformance",
    "patches",
)


def load_toml(path: Path) -> dict[str, Any]:
    with path.open("rb") as f:
        return tomllib.load(f)


def load_registry() -> tuple[dict[str, Any], dict[str, dict[str, Any]]]:
    reg = load_toml(ISA_ROOT / "registry.toml")
    modules = {m["name"]: m for m in reg.get("modules", [])}
    return reg, modules


def parse_target_env(path: Path) -> dict[str, str]:
    env: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].strip()
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", key):
            continue
        value = value.strip()
        if value.startswith('"') and value.endswith('"') and len(value) >= 2:
            value = value[1:-1]
        elif value.startswith("'") and value.endswith("'") and len(value) >= 2:
            value = value[1:-1]
        else:
            value = value.split(" #", 1)[0].strip()
        env[key] = value
    return env


def read_tsv(path: Path) -> tuple[list[str], list[dict[str, str]]]:
    lines = [
        ln for ln in path.read_text(encoding="utf-8").splitlines()
        if ln.strip() and not ln.lstrip().startswith("#")
    ]
    if not lines:
        return [], []
    header = lines[0].split("\t")
    rows: list[dict[str, str]] = []
    for line in lines[1:]:
        parts = line.split("\t")
        if len(parts) < len(header):
            parts.extend([""] * (len(header) - len(parts)))
        rows.append(dict(zip(header, parts)))
    return header, rows


def normalize_env_path(value: str) -> str:
    """把 target.env 里的 $GNU_LFS_ROOT/... 归一化为 works 相对路径。"""
    if value.startswith("$GNU_LFS_ROOT/"):
        return value[len("$GNU_LFS_ROOT/") :]
    if value.startswith("${GNU_LFS_ROOT}/"):
        return value[len("${GNU_LFS_ROOT}/") :]
    return value


def binding_for(target: str) -> tuple[str, dict[str, Any] | None, Path | None]:
    """返回 (isa, binding_data, binding_path)；无绑定文件时按 target 同名回退。"""
    path = ROOT / "config" / "targets" / target / "isa.toml"
    if path.is_file():
        data = load_toml(path)
        return str(data.get("isa", target)), data, path
    return target, None, None


def module_dir(isa: str, modules: dict[str, dict[str, Any]]) -> Path:
    if isa not in modules:
        raise KeyError(f"unknown ISA module: {isa}")
    return ROOT / modules[isa]["path"]


def resolve_config(target: str) -> dict[str, Any]:
    _reg, modules = load_registry()
    isa, binding, binding_path = binding_for(target)
    mdir = module_dir(isa, modules)
    result: dict[str, Any] = {
        "root": str(ROOT),
        "target": target,
        "isa": isa,
        "binding": binding,
        "binding_path": str(binding_path) if binding_path else None,
        "common": {
            "defaults": load_toml(ISA_ROOT / "common" / "defaults.toml"),
            "lfs_baseline": load_toml(ISA_ROOT / "common" / "lfs-13.1-systemd.toml"),
            "patch_policy": load_toml(ISA_ROOT / "common" / "patch-policy.toml"),
        },
    }
    for name in MODULE_FILES:
        key = "isa_toml" if name == "isa" else name
        result[key] = load_toml(mdir / f"{name}.toml")
    return result


def cmd_validate(_args: argparse.Namespace) -> int:
    errors: list[str] = []
    warns: list[str] = []

    def err(msg: str) -> None:
        errors.append(msg)

    def warn(msg: str) -> None:
        warns.append(msg)

    try:
        schema = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
    except Exception as e:  # noqa: BLE001
        print(f"FAIL cannot load schema {SCHEMA_PATH}: {e}", file=sys.stderr)
        return 1

    try:
        reg, modules = load_registry()
    except Exception as e:  # noqa: BLE001
        print(f"FAIL cannot load registry: {e}", file=sys.stderr)
        return 1

    if not modules:
        err("registry.toml has no modules")
    if reg.get("default") not in modules:
        err(f"registry default ISA not found: {reg.get('default')}")

    required_files = schema.get("required_files", [])
    toml_files = schema.get("toml_files", [f for f in required_files if f.endswith(".toml")])
    file_specs = schema.get("files", {})
    table_specs = schema.get("tables", {})

    # 1) 校验每个 ISA 子模块文件契约
    for isa, meta in modules.items():
        mdir = ROOT / meta["path"]
        if not mdir.is_dir():
            err(f"{isa}: module dir missing: {meta['path']}")
            continue
        for fname in required_files:
            if not (mdir / fname).is_file():
                err(f"{isa}: missing {meta['path']}/{fname}")
        for fname in toml_files:
            path = mdir / fname
            if not path.is_file():
                continue
            try:
                data = load_toml(path)
            except Exception as e:  # noqa: BLE001
                err(f"{isa}: invalid TOML {meta['path']}/{fname}: {e}")
                continue
            spec = file_specs.get(fname, {})
            expect_schema = spec.get("schema")
            if expect_schema and data.get("schema") != expect_schema:
                err(f"{isa}: {fname} schema={data.get('schema')!r} expect {expect_schema!r}")
            if data.get("isa") != isa:
                err(f"{isa}: {fname} isa={data.get('isa')!r} mismatch")
            for key in spec.get("required", []):
                if key not in data:
                    err(f"{isa}: {fname} missing required key '{key}'")
            for sec in spec.get("sections", []):
                if not isinstance(data.get(sec), dict):
                    err(f"{isa}: {fname} missing table [{sec}]")

        # 2) 校验配置表/评测清单表头与关键行
        for fname, tspec in table_specs.items():
            path = mdir / fname
            if not path.is_file():
                continue
            try:
                header, rows = read_tsv(path)
            except Exception as e:  # noqa: BLE001
                err(f"{isa}: cannot parse {fname}: {e}")
                continue
            want_cols = tspec.get("columns", [])
            if header[: len(want_cols)] != want_cols:
                err(f"{isa}: {fname} header={header} expect {want_cols}")
            if fname == "isa-config-table.tsv":
                keys = {r.get("key", "") for r in rows}
                for rk in tspec.get("required_keys", []):
                    if rk not in keys:
                        err(f"{isa}: {fname} missing required key '{rk}'")
                for r in rows:
                    if r.get("required", "").lower() == "yes" and not r.get("value", ""):
                        err(f"{isa}: {fname} key '{r.get('key')}' has empty required value")
            elif fname == "isa-instruction-list.tsv":
                ids = set()
                row_exts: set[str] = set()
                for r in rows:
                    rid = r.get("id", "")
                    if not rid:
                        err(f"{isa}: {fname} row missing id")
                    elif rid in ids:
                        err(f"{isa}: {fname} duplicate id {rid}")
                    ids.add(rid)
                    if r.get("required", "").lower() == "yes":
                        for col in ("group", "extension", "examples", "probe"):
                            if not r.get(col, ""):
                                err(f"{isa}: {fname} {rid} missing required column {col}")
                    ext = r.get("extension", "")
                    if ext:
                        row_exts.add(ext)
                        row_exts.add(ext.replace("(optional)", ""))
                try:
                    isa_data = load_toml(mdir / "isa.toml")
                    profile = isa_data.get("profile", {})
                    expected = [profile.get("baseline", "")] + profile.get("extensions", [])
                    for ex in expected:
                        if not ex:
                            continue
                        if ex not in row_exts and ex.replace("(optional)", "") not in row_exts:
                            err(f"{isa}: {fname} missing extension coverage for '{ex}'")
                except Exception as e:  # noqa: BLE001
                    err(f"{isa}: cannot check instruction list extensions: {e}")
            elif fname == "isa-eval-checklist.tsv":
                levels = {r.get("level", "") for r in rows}
                for lv in tspec.get("required_levels", []):
                    if lv not in levels:
                        err(f"{isa}: {fname} missing level {lv}")
                allowed = set(tspec.get("check_types", []))
                ids = set()
                for r in rows:
                    rid = r.get("id", "")
                    if not rid:
                        err(f"{isa}: {fname} row missing id")
                    elif rid in ids:
                        err(f"{isa}: {fname} duplicate id {rid}")
                    ids.add(rid)
                    if allowed and r.get("check_type", "") not in allowed:
                        err(f"{isa}: {fname} {rid} unknown check_type {r.get('check_type')!r}")
                    if not r.get("arg", ""):
                        err(f"{isa}: {fname} {rid} missing arg")

        # 3) 校验补丁清单、阶段文件、内核补丁目录
        try:
            patches = load_toml(mdir / "patches.toml")
            for rel in patches.get("common_patch_dirs", []):
                if not (ROOT / rel).is_dir():
                    err(f"{isa}: common patch dir missing: {rel}")
            tdir = patches.get("target_patch_dir", "")
            if tdir and not (ROOT / tdir).is_dir():
                err(f"{isa}: target_patch_dir missing: {tdir}")
            for comp, plist in patches.get("components", {}).items():
                for rel in plist:
                    if not (ROOT / rel).is_file():
                        err(f"{isa}: patch missing for {comp}: {rel}")
        except Exception as e:  # noqa: BLE001
            err(f"{isa}: cannot validate patches.toml: {e}")

        try:
            lfs = load_toml(mdir / "lfs.toml")
            rel = lfs.get("stages_file", "")
            stages_path = ROOT / rel
            if not stages_path.is_file():
                err(f"{isa}: stages_file missing: {rel}")
            else:
                n = sum(1 for line in stages_path.read_text(encoding="utf-8").splitlines()
                        if line.strip() and not line.lstrip().startswith("#") and not line.startswith("stage\t"))
                if n != lfs.get("stage_count"):
                    err(f"{isa}: stage_count={lfs.get('stage_count')} but stages file has {n}")
        except Exception as e:  # noqa: BLE001
            err(f"{isa}: cannot validate lfs.toml: {e}")

        try:
            k = load_toml(mdir / "kernel.toml")
            ps = k.get("patchset", {})
            if ps.get("dir") and not (ROOT / ps["dir"]).is_dir():
                err(f"{isa}: kernel patchset dir missing: {ps['dir']}")
        except Exception as e:  # noqa: BLE001
            err(f"{isa}: cannot validate kernel.toml: {e}")

    # 3) 校验 target 绑定及 target.env 字段一致性
    targets_dir = ROOT / "config" / "targets"
    targets = sorted(p.name for p in targets_dir.iterdir() if p.is_dir())
    if not targets:
        err("no targets under config/targets/")
    for target in targets:
        tdir = targets_dir / target
        isa, binding, bpath = binding_for(target)
        if bpath is None:
            err(f"{target}: missing config/targets/{target}/isa.toml binding")
            continue
        if binding.get("target") != target:
            err(f"{target}: binding target={binding.get('target')!r} mismatch")
        if isa not in modules:
            err(f"{target}: binding isa={isa!r} not in registry")
            continue
        for key in ("target_env", "components_lock", "stages_file"):
            rel = binding.get(key, "")
            if not rel or not (ROOT / rel).is_file():
                err(f"{target}: binding {key} missing file: {rel}")
        if binding.get("stages_file") != f"config/targets/{target}/lfs-stages.tsv":
            err(f"{target}: binding stages_file should be config/targets/{target}/lfs-stages.tsv")

        env_path = ROOT / binding.get("target_env", "")
        if not env_path.is_file():
            continue
        env = parse_target_env(env_path)
        mdir = module_dir(isa, modules)
        isa_data = load_toml(mdir / "isa.toml")
        kernel = load_toml(mdir / "kernel.toml")
        boot = load_toml(mdir / "boot.toml")
        qemu = load_toml(mdir / "qemu.toml")
        conf = load_toml(mdir / "conformance.toml")

        checks: list[tuple[str, Any, str]] = [
            ("TARGET_ARCH_LABEL", isa_data.get("arch_label"), "arch_label"),
            ("TARGET_TRIPLET", isa_data.get("triplet"), "triplet"),
            ("TARGET_BUILD_TRIPLET", isa_data.get("build_triplet"), "build_triplet"),
            ("TARGET_MESON_CPU_FAMILY", isa_data.get("meson_cpu_family"), "meson_cpu_family"),
            ("TARGET_ELF_MACHINE", isa_data.get("elf_machine"), "elf_machine"),
            ("TARGET_DYNAMIC_LOADER", isa_data.get("dynamic_loader"), "dynamic_loader"),
            ("TARGET_DYNAMIC_LOADER_PATH", isa_data.get("dynamic_loader_path"), "dynamic_loader_path"),
            ("TARGET_LIBDIR", isa_data.get("libdir"), "libdir"),
            ("TARGET_SLIBDIR", isa_data.get("slibdir"), "slibdir"),
            ("TARGET_RTLDDIR", isa_data.get("rtlddir"), "rtlddir"),
            ("TARGET_LIBC_SO_PATH", isa_data.get("libc_so_path"), "libc_so_path"),
            ("TARGET_OS_NAME", isa_data.get("os_name"), "os_name"),
            ("TARGET_OS_ID", isa_data.get("os_id"), "os_id"),
            ("TARGET_MIN_KERNEL", isa_data.get("min_kernel"), "min_kernel"),
            ("TARGET_KERNEL_ARCH", kernel.get("arch"), "kernel.arch"),
            ("TARGET_KERNEL_VERSION", kernel.get("version"), "kernel.version"),
            ("TARGET_KERNEL_CONFIG", kernel.get("config"), "kernel.config"),
            ("TARGET_KERNEL_ARTIFACT", kernel.get("artifact"), "kernel.artifact"),
            ("TARGET_KERNEL_BOOT_IMAGE", kernel.get("boot_image"), "kernel.boot_image"),
            ("TARGET_IMAGE_FILE", boot.get("image_file"), "boot.image_file"),
            ("TARGET_CONFORMANCE", conf.get("level"), "conformance.level"),
        ]
        overlay_expected = "1" if isa_data.get("linx_overlay") else "0"
        checks.append(("TARGET_HAS_LINX_OVERLAY", overlay_expected, "linx_overlay"))
        if kernel.get("patchset", {}).get("name"):
            checks.append(("TARGET_KERNEL_PATCHSET", kernel["patchset"]["name"], "kernel.patchset.name"))
        if kernel.get("patchset", {}).get("base_version"):
            checks.append(("TARGET_KERNEL_BASE_VERSION", kernel["patchset"]["base_version"], "kernel.patchset.base_version"))
        for key, value, src in checks:
            if key not in env:
                # 非所有目标 target.env 都声明 base_version 等可选字段
                if src.startswith("kernel.patchset."):
                    continue
                err(f"{target}: target.env missing {key}")
                continue
            if str(value) != env[key]:
                err(f"{target}: {key}={env[key]!r} != {src}={value!r}")

        # qemu 路径：target.env / target.env 中的 $GNU_LFS_ROOT 归一化后比对；
        # linx64 使用 $QEMU_SYSTEM/$QEMU_USER 变量，跳过字面比较。
        for env_key, cfg_key in (
            ("TARGET_QEMU_SYSTEM", "system_binary"),
            ("TARGET_QEMU_USER", "user_binary"),
            ("TARGET_QEMU_USER_STATIC", "user_static_binary"),
        ):
            if env_key not in env:
                continue
            expected = str(qemu.get(cfg_key, ""))
            actual = env[env_key]
            if "$" in actual:
                continue
            if normalize_env_path(actual) != expected:
                err(f"{target}: {env_key}={actual!r} != qemu.{cfg_key}={expected!r}")

    for w in warns:
        print(f"WARN {w}")
    if errors:
        for e in errors:
            print(f"FAIL {e}")
        print(f"RESULT: FAIL ({len(errors)} errors, {len(warns)} warnings)")
        return 1
    print(f"RESULT: PASS ({len(modules)} ISA modules, {len(targets)} targets, {len(warns)} warnings)")
    return 0


def cmd_resolve(args: argparse.Namespace) -> int:
    cfg = resolve_config(args.target)
    print(json.dumps(cfg, ensure_ascii=False, indent=2, sort_keys=True))
    return 0


def cmd_env(args: argparse.Namespace) -> int:
    cfg = resolve_config(args.target)
    isa = cfg["isa_toml"]
    kernel = cfg["kernel"]
    qemu = cfg["qemu"]
    boot = cfg["boot"]
    conf = cfg["conformance"]
    profile = isa.get("profile", {})
    exts = " ".join(profile.get("extensions", []))
    values = {
        "ISA_NAME": cfg["isa"],
        "ISA_ARCH_LABEL": isa.get("arch_label", ""),
        "ISA_BASELINE": profile.get("baseline", ""),
        "ISA_EXTENSIONS": exts,
        "TARGET_NAME": args.target,
        "TARGET_TRIPLET": isa.get("triplet", ""),
        "TARGET_ELF_MACHINE": isa.get("elf_machine", ""),
        "TARGET_DYNAMIC_LOADER_PATH": isa.get("dynamic_loader_path", ""),
        "TARGET_KERNEL_ARCH": kernel.get("arch", ""),
        "TARGET_KERNEL_CONFIG": kernel.get("config", ""),
        "TARGET_KERNEL_ARTIFACT": kernel.get("artifact", ""),
        "TARGET_KERNEL_BOOT_IMAGE": kernel.get("boot_image", ""),
        "TARGET_QEMU_SYSTEM": str(ROOT / qemu.get("system_binary", "")),
        "TARGET_QEMU_USER": str(ROOT / qemu.get("user_binary", "")),
        "TARGET_QEMU_USER_STATIC": str(ROOT / qemu.get("user_static_binary", "")),
        "TARGET_BOOT_SCHEME": boot.get("scheme", ""),
        "TARGET_CONFORMANCE": conf.get("level", ""),
    }
    for key, value in values.items():
        escaped = str(value).replace("\\", "\\\\").replace('"', '\\"')
        print(f'{key}="{escaped}"')
    return 0


def cmd_matrix(_args: argparse.Namespace) -> int:
    _reg, modules = load_registry()
    cols = [
        "target",
        "isa",
        "triplet",
        "elf_machine",
        "dynamic_loader",
        "kernel_arch",
        "kernel_config",
        "boot_scheme",
        "conformance",
    ]
    print("\t".join(cols))
    for isa in modules:
        mdir = ROOT / modules[isa]["path"]
        isa_data = load_toml(mdir / "isa.toml")
        kernel = load_toml(mdir / "kernel.toml")
        qemu = load_toml(mdir / "qemu.toml")
        boot = load_toml(mdir / "boot.toml")
        conf = load_toml(mdir / "conformance.toml")
        row = [
            modules[isa].get("target", isa),
            isa,
            isa_data.get("triplet", ""),
            isa_data.get("elf_machine", ""),
            isa_data.get("dynamic_loader", ""),
            kernel.get("arch", ""),
            kernel.get("config", ""),
            boot.get("scheme", qemu.get("boot_scheme", "")),
            conf.get("level", ""),
        ]
        print("\t".join(str(x) for x in row))
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Linx LFS five-ISA configuration manager")
    sub = ap.add_subparsers(dest="cmd")

    p_val = sub.add_parser("validate", help="validate ISA modules and target bindings")
    p_val.add_argument("--all", action="store_true", help="validate all ISA modules and targets")
    p_val.set_defaults(func=cmd_validate)

    p_res = sub.add_parser("resolve", help="print resolved ISA config JSON")
    p_res.add_argument("--target", default="linx64")
    p_res.add_argument("--isa", default=None, help="(unused compatibility option)")
    p_res.set_defaults(func=cmd_resolve)

    p_env = sub.add_parser("env", help="print shell environment for target")
    p_env.add_argument("--target", default="linx64")
    p_env.set_defaults(func=cmd_env)

    p_mat = sub.add_parser("matrix", help="print five-ISA matrix")
    p_mat.set_defaults(func=cmd_matrix)

    args = ap.parse_args()
    if not getattr(args, "cmd", None):
        return cmd_validate(args)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
