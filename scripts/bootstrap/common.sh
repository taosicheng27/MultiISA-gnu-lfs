# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# shellcheck shell=bash
# 上游源码引导构建公共函数库（仅供 scripts/bootstrap/*.sh source 使用）。
set -euo pipefail

BOOTSTRAP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$BOOTSTRAP_DIR/../.." && pwd)"
# shellcheck source=../00-env.sh
source "$ROOT/scripts/00-env.sh"

BOOT_WORK="$TMP_ROOT/linx-bootstrap"
BOOT_REPO="$BOOT_WORK/linx-isa"
BOOT_LOG_DIR="$LOGS_ROOT/bootstrap"
mkdir -p "$BOOT_WORK" "$BOOT_LOG_DIR"

# 从 config/upstream-repos.tsv 按组件 id 读取字段：
# col: role | repo_url | commit_sha | rel_path | license | produces
upstream_lock_get() {
  local target_id="$1" field="$2"
  local col=0
  case "$field" in
    role) col=2 ;;
    repo_url) col=3 ;;
    commit_sha) col=4 ;;
    rel_path) col=5 ;;
    license) col=6 ;;
    produces) col=7 ;;
    *) die "unknown upstream_lock_get field: $field" ;;
  esac
  local val
  val="$(awk -F '\t' -v id="$target_id" -v c="$col" '
    /^#/ || NF < 7 || $1 == "id" { next }
    $1 == id { print $c; exit }
  ' "$UPSTREAM_REPOS_LOCK")"
  [[ -n "$val" ]] || die "missing [$target_id.$field] in $UPSTREAM_REPOS_LOCK"
  printf '%s\n' "$val"
}

git_retry() {
  local max_attempts="$1"
  local desc="$2"
  shift 2
  [[ "${1:-}" == "--" ]] && shift

  local attempt=1 rc=0
  while true; do
    log "git ($attempt/$max_attempts): $desc"
    rc=0
    "$@" || rc=$?
    if (( rc == 0 )); then
      return 0
    fi
    if (( attempt >= max_attempts )); then
      die "git failed after $max_attempts attempts (exit $rc): $desc"
    fi
    warn "git command failed (exit $rc), retrying in 5s: $desc"
    sleep 5
    attempt=$((attempt + 1))
  done
}

# 彻底剔除 QEMU 源码树中的 异构预编译固件、ROM 与异构 linux-user vDSO 二进制。
purge_qemu_foreign_blobs() {
  local qdir="$1"
  require_dir "$qdir"
  local removed=0 f
  while IFS= read -r -d '' f; do
    rm -f "$f"
    removed=$((removed + 1))
  done < <(
    find "$qdir/linux-user" -type f -name 'vdso*.so' -print0 2>/dev/null || true
    find "$qdir/pc-bios" -maxdepth 2 -type f \( \
      -name '*.bin' -o -name '*.rom' -o -name '*.img' -o -name '*.lid' \
      -o -name '*.ndrv' -o -name '*.bz2' -o -name '*.dtb' -o -name '*.ico' \
      -o -name '*.bmp' -o -name '*.rsrc' -o -name 'openbios-*' \
      -o -name 'palcode-*' -o -name 'u-boot*' \
    \) -print0 2>/dev/null || true
  )
  log "purged $removed foreign prebuilt blob files from $qdir (foreign prebuilt blobs eliminated)"

  python3 - "$qdir" <<'PY'
import pathlib, sys

qdir = pathlib.Path(sys.argv[1])

m_root = qdir / "meson.build"
if m_root.is_file():
    txt = m_root.read_text(encoding="utf-8")
    old = "    unpack_edk2_blobs = bzip2.found()"
    new = "    unpack_edk2_blobs = get_option('install_blobs') and bzip2.found()"
    if old in txt and new not in txt:
        m_root.write_text(txt.replace(old, new, 1), encoding="utf-8")

m_dtb = qdir / "pc-bios/dtb/meson.build"
if m_dtb.is_file():
    txt = m_dtb.read_text(encoding="utf-8")
    old = "else\n    install_data(dtbs, install_dir: qemu_datadir / 'dtb')"
    new = "elif get_option('install_blobs')\n    install_data(dtbs, install_dir: qemu_datadir / 'dtb')"
    if old in txt and new not in txt:
        m_dtb.write_text(txt.replace(old, new, 1), encoding="utf-8")

pci_c = qdir / "hw/pci/pci.c"
if pci_c.is_file():
    txt = pci_c.read_text(encoding="utf-8")
    old = "    if (!pdev->romfile || !strlen(pdev->romfile)) {\n        return;\n    }"
    new = (
        "    if (!pdev->romfile || !strlen(pdev->romfile)) {\n"
        "        return;\n"
        "    }\n"
        "    if (is_default_rom) {\n"
        "        g_autofree char *default_rom_path =\n"
        "            qemu_find_file(QEMU_FILE_TYPE_BIOS, pdev->romfile);\n"
        "        if (!default_rom_path && get_image_size(pdev->romfile, NULL) < 0) {\n"
        "            g_clear_pointer(&pdev->romfile, g_free);\n"
        "            return;\n"
        "        }\n"
        "    }"
    )
    if old in txt and "default_rom_path" not in txt:
        pci_c.write_text(txt.replace(old, new, 1), encoding="utf-8")

gen_vdso = qdir / "linux-user/gen-vdso-elfn.c.inc"
if gen_vdso.is_file():
    txt = gen_vdso.read_text(encoding="utf-8")
    old = (
        "            case PT_LOPROC + 3:\n"
        "                if (ehdr->e_machine == EM_PPC64) {\n"
        "                    break;  /* DT_PPC64_OPT: integer bitmask */\n"
        "                }\n"
        "                goto do_default;"
    )
    new = (
        "            case PT_LOPROC + 1:\n"
        "                if (ehdr->e_machine == EM_AARCH64) {\n"
        "                    break;  /* DT_AARCH64_BTI_PLT: flag */\n"
        "                }\n"
        "                goto do_default;\n\n"
        "            case PT_LOPROC + 3:\n"
        "                if (ehdr->e_machine == EM_PPC64 || ehdr->e_machine == EM_AARCH64) {\n"
        "                    break;  /* DT_PPC64_OPT / DT_AARCH64_PAC_PLT */\n"
        "                }\n"
        "                goto do_default;"
    )
    if old in txt and "DT_AARCH64_BTI_PLT" not in txt:
        gen_vdso.write_text(txt.replace(old, new, 1), encoding="utf-8")
PY
}
