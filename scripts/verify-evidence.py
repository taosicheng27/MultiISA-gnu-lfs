#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
"""校验五目标 L4 证据链（只读检查）。

检查项：
  - build/targets/<t>/L4.done 存在且 result: PASS；
  - L4.done 中记录的磁盘/内核/rootfs/rootfs 副本 SHA256 与实际文件一致；
  - images/targets/<t>/lfs-*-disk.img 软链存在且指向该目标根盘；
  - 31 个阶段 stamp 齐全（与 config/targets/<t>/lfs-stages.tsv 一致）；
  - 固件/启动日志存在，guest 关键断言通过且无内核错误；
  - test-systemd-boot.log / test-gdbserver.log 均为 0 failed；
  - L4.done / stamp / 产物时间顺序合理（避免明显陈旧证据）。

输出：logs/evidence-verify.tsv 与 logs/evidence-verify.json。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORKSPACE = Path(os.environ.get("WORKSPACE") or ROOT)
LOGS_ROOT = WORKSPACE / "logs"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(4 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_done(path: Path) -> dict[str, str]:
    data: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if ":" not in line:
            continue
        k, v = line.split(":", 1)
        data[k.strip()] = v.strip()
    return data


def resolve_ws_path(path_str: str) -> Path:
    p = Path(path_str)
    return p if p.is_absolute() else (WORKSPACE / p)


def check_sha(label: str, path_str: str | None, expect: str | None, failures: list[str]) -> bool:
    if not path_str or not expect:
        failures.append(f"{label}: L4.done 缺少路径或 sha256")
        return False
    p = resolve_ws_path(path_str)
    if not p.is_file():
        failures.append(f"{label}: 文件不存在 {p}")
        return False
    actual = sha256_file(p)
    if actual != expect:
        failures.append(f"{label}: sha256 不匹配 actual={actual} expect={expect}")
        return False
    return True


def verify_target(t: str) -> dict:
    failures: list[str] = []
    checks: dict[str, bool] = {}
    tdir = ROOT / "config" / "targets" / t
    build = ROOT / "build" / "targets" / t
    l4_done = build / "L4.done"
    stamp = build / "lfs-stamps" / "chapter11-diskboot.done"

    if not l4_done.is_file():
        failures.append(f"missing L4.done: {l4_done}")
        return {"target": t, "status": "FAIL", "failures": failures, "checks": checks}

    meta = parse_done(l4_done)
    if meta.get("result") != "PASS":
        failures.append(f"L4.done result != PASS: {meta.get('result')!r}")
    if not stamp.is_file():
        failures.append(f"missing chapter11-diskboot stamp: {stamp}")
    else:
        checks["stamp"] = True

    # 1. SHA256 evidence
    disk_ok = check_sha("disk_image", meta.get("disk_image"), meta.get("disk_image_sha256"), failures)
    checks["disk_sha256"] = disk_ok
    rootfs_ok = check_sha("rootfs_image", meta.get("rootfs_image"), meta.get("rootfs_image_sha256"), failures)
    checks["rootfs_sha256"] = rootfs_ok
    if meta.get("kernel_elf") or meta.get("kernel_elf_sha256"):
        kernel_ok = check_sha("kernel_elf", meta.get("kernel_elf"), meta.get("kernel_elf_sha256"), failures)
    else:
        kernel_ok = check_sha("kernel", meta.get("kernel"), meta.get("kernel_sha256"), failures)
    checks["kernel_sha256"] = kernel_ok
    copy_ok = check_sha(
        "disk_rootfs_copy",
        str(build / "lfs-build" / "chapter11-diskboot" / "rootfs-disk.img"),
        meta.get("disk_rootfs_copy_sha256"),
        failures,
    )
    checks["rootfs_copy_sha256"] = copy_ok

    # 2. image symlink
    image_dir = ROOT / "images" / "targets" / t
    links = sorted(image_dir.glob("lfs-*-disk.img")) if image_dir.is_dir() else []
    disk_path = resolve_ws_path(meta["disk_image"]) if meta.get("disk_image") else None
    link_ok = False
    if not links:
        failures.append(f"missing disk image symlink under {image_dir}")
    elif disk_path is None:
        failures.append("L4.done missing disk_image path")
    else:
        resolved_disk = disk_path.resolve()
        for link in links:
            if link.resolve() == resolved_disk:
                link_ok = True
                break
        if not link_ok:
            failures.append(f"image symlink {links[0]} does not resolve to {resolved_disk}")
    checks["image_symlink"] = link_ok

    # 3. stages/stamps
    stages_file = tdir / "lfs-stages.tsv"
    stage_ok = True
    n_stages = 0
    if not stages_file.is_file():
        failures.append(f"missing stages file: {stages_file}")
        stage_ok = False
    else:
        for line in stages_file.read_text(encoding="utf-8").splitlines():
            if not line or line.startswith("#") or line.startswith("stage\t"):
                continue
            cols = line.split("\t")
            if len(cols) < 4:
                continue
            stage, status = cols[0], cols[3]
            n_stages += 1
            if status != "done":
                failures.append(f"stage not done: {stage} ({status})")
                stage_ok = False
                continue
            s = build / "lfs-stamps" / f"{stage}.done"
            if not s.is_file():
                failures.append(f"missing stamp: {s}")
                stage_ok = False
    if n_stages == 0:
        failures.append("no stages parsed")
        stage_ok = False
    checks["stages_stamps"] = stage_ok

    # 4. logs
    logs = LOGS_ROOT / "targets" / t
    boot_clean = logs / "lfs" / "chapter11-diskboot-boot.clean.log"
    fw_log = logs / "lfs" / "chapter11-diskboot-firmware.log"
    boot_log = logs / "lfs" / "chapter11-diskboot-boot.log"
    systemd_log = logs / "tests" / "test-systemd-boot.log"
    gdb_log = logs / "tests" / "test-gdbserver.log"
    logs_ok = True
    for p in (boot_clean, fw_log, boot_log):
        if not p.is_file() or p.stat().st_size == 0:
            failures.append(f"missing/empty log: {p}")
            logs_ok = False
    if boot_clean.is_file():
        txt = boot_clean.read_text(encoding="utf-8", errors="replace")
        for pat, label in [
            (r"CMDLINE=.*root=/dev/vda2", "CMDLINE root=/dev/vda2"),
            (r"ROOT_SRC=/dev/vda2", "ROOT_SRC=/dev/vda2"),
            (r"ROOT_FSTYPE=ext4", "ROOT_FSTYPE=ext4"),
            (r"SYSTEM_STATE=running", "SYSTEM_STATE=running"),
            (r"VDA2_PART=1", "VDA2_PART=1"),
            (r"DISKBOOT_CHECK_DONE", "DISKBOOT_CHECK_DONE"),
        ]:
            if not re.search(pat, txt):
                failures.append(f"boot log missing assertion: {label}")
                logs_ok = False
        if re.search(r"Oops|LINX_DIE|Unable to handle kernel|Kernel panic", txt):
            failures.append("boot log contains kernel error marker")
            logs_ok = False
    for p, label in ((systemd_log, "test-systemd-boot"), (gdb_log, "test-gdbserver")):
        if not p.is_file():
            failures.append(f"missing {label} log: {p}")
            logs_ok = False
            continue
        txt = p.read_text(encoding="utf-8", errors="replace")
        if not re.search(r"RESULT:\s*\d+\s+passed,\s*0\s+failed", txt):
            failures.append(f"{label} log does not show 0 failed")
            logs_ok = False
    checks["logs"] = logs_ok

    # 5. freshness/order: stamp 不早于 L4.done（产物内容已由 SHA256 校验）
    fresh_ok = True
    if l4_done.is_file() and stamp.is_file():
        if stamp.stat().st_mtime + 2 < l4_done.stat().st_mtime:
            failures.append("stale stamp older than L4.done")
            fresh_ok = False
    checks["freshness"] = fresh_ok

    return {
        "target": t,
        "status": "PASS" if not failures else "FAIL",
        "stages": n_stages,
        "checks": checks,
        "failures": failures,
        "disk_image_sha256": meta.get("disk_image_sha256", ""),
        "kernel_sha256": meta.get("kernel_elf_sha256") or meta.get("kernel_sha256", ""),
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--targets", default="", help="space/comma separated target list (default all)")
    ap.add_argument("--out-dir", default=str(LOGS_ROOT))
    args = ap.parse_args()

    if args.targets:
        targets = [x for x in re.split(r"[\s,]+", args.targets) if x]
    else:
        targets = sorted(p.name for p in (ROOT / "config" / "targets").iterdir() if p.is_dir())

    results = [verify_target(t) for t in targets]
    failed = [r for r in results if r["status"] != "PASS"]

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    tsv = out_dir / "evidence-verify.tsv"
    js = out_dir / "evidence-verify.json"

    with tsv.open("w", encoding="utf-8") as f:
        f.write("target\tstatus\tstages\tdisk_sha256\tkernel_sha256\tissues\n")
        for r in results:
            issues = "; ".join(r.get("failures", []))
            f.write(
                f"{r['target']}\t{r['status']}\t{r.get('stages', 0)}\t"
                f"{r.get('disk_image_sha256', '')}\t{r.get('kernel_sha256', '')}\t{issues}\n"
            )

    payload = {
        "generated": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "result": "PASS" if not failed else "FAIL",
        "targets": results,
    }
    js.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    for r in results:
        mark = "PASS" if r["status"] == "PASS" else "FAIL"
        print(f"  {mark:4s} {r['target']:12s} stages={r.get('stages', 0)} checks={len(r.get('checks', {}))}")
        for msg in r.get("failures", []):
            print(f"       - {msg}")
    print(f"evidence summary: {tsv} , {js}")
    print(f"RESULT: {'PASS' if not failed else 'FAIL'} ({len(results)} targets)")
    return 0 if not failed else 1


if __name__ == "__main__":
    sys.exit(main())
