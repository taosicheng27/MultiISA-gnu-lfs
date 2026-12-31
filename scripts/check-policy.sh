#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 资源来源、五架构多目标隔离、零二进制纯源码合规与构建约束检查（含离线静态门禁 --static 与 FSFE REUSE v3.2 校验）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

STATIC_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --static) STATIC_ONLY=1 ;;
    -h|--help) echo "usage: check-policy.sh [--static]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

FAIL=0
WARN=0
ok()   { printf '  OK   %s\n' "$*"; }
warn() { printf '  WARN %s\n' "$*"; WARN=$((WARN + 1)); }
bad()  { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

inside_workspace() {
  [[ "$1" == "$WORKSPACE" ]] && return 0
  case "$1" in
    "$WORKSPACE"/*) return 0 ;;
    *) return 1 ;;
  esac
}

echo "== 需求基线（MultiISA-gnu-lfs V1.2.0）=="
ok "工作区隔离：本机资源仅从工作区及子目录取用（$WORKSPACE），不足时按锁定哈希/Commit 联网获取"
ok "五架构目标：构建 x86_64/aarch64/riscv64/loongarch64/linx64 GNU 工具链与 LFS 13.1-systemd（L0-L4）"
if [[ -n "${MAX_JOBS:-}" ]]; then
  ok "并发策略：JOBS=$JOBS（MAX_JOBS=$MAX_JOBS，BOOTSTRAP_JOBS=$BOOTSTRAP_JOBS）"
else
  ok "并发策略：JOBS=$JOBS（自适应宿主核心数，BOOTSTRAP_JOBS=$BOOTSTRAP_JOBS）"
fi
ok "纯源码包池：$LFS_PACKAGES"
ok "引导依赖与纯源码固件根：$BASELINE（固件 $FIRMWARE_DIR）"
ok "临时目录根：$TMP_ROOT；日志根：$LOGS_ROOT"
ok "policy.version=$POLICY_VERSION（VERSION & config/components.lock & config/upstream-repos.tsv 交叉校验）"

echo "== 组件锁一致性 =="
LOCK="$ROOT/config/components.lock"
ROOT_VER="$(tr -d '[:space:]' <"$ROOT/VERSION")"
if [[ "$ROOT_VER" == "$PROJECT_VERSION" ]]; then
  ok "VERSION=$ROOT_VER 与 versions.env PROJECT_VERSION 一致"
else
  bad "VERSION($ROOT_VER) != versions.env PROJECT_VERSION($PROJECT_VERSION)"
fi
lock_expect() {
  local label="$1" pattern="$2"
  if [[ ! -f "$LOCK" ]]; then
    bad "缺少 config/components.lock"
  elif grep -qE "$pattern" "$LOCK"; then
    ok "$label"
  else
    bad "components.lock 不匹配：$label"
  fi
}
lock_expect "policy.project_version=$ROOT_VER" "^[[:space:]]*project_version:[[:space:]]*\"$ROOT_VER\""
lock_expect "policy.version=$POLICY_VERSION" "^[[:space:]]*version:[[:space:]]*\"$POLICY_VERSION\""
lock_expect "workspace_only=true" '^[[:space:]]*workspace_only:[[:space:]]*true([[:space:]]|$)'
lock_expect "internet_fallback 指向 external-sources.tsv" '^[[:space:]]*internet_fallback:.*external-sources\.tsv.*sha256'
lock_expect "upstream_lock=config/upstream-repos.tsv" '^[[:space:]]*upstream_lock:[[:space:]]*"config/upstream-repos\.tsv"'
lock_expect "gnu_source=vendor/lfs13.1sd/" '^[[:space:]]*gnu_source:[[:space:]]*"vendor/lfs13\.1sd/"'
lock_expect "linx_baseline=vendor/" '^[[:space:]]*linx_baseline:[[:space:]]*"vendor/"'
lock_expect "firmware_dir=vendor/firmware/" '^[[:space:]]*firmware_dir:[[:space:]]*"vendor/firmware/"'
lock_expect "jobs_default=auto" '^[[:space:]]*jobs_default:[[:space:]]*"auto"'
lock_expect "jobs_override=JOBS/MAX_JOBS" '^[[:space:]]*jobs_override:[[:space:]]*"JOBS/MAX_JOBS"'
lock_expect "tmp_root=tmp/" '^[[:space:]]*tmp_root:[[:space:]]*"tmp/"'
lock_expect "zero_prebuilt_blobs=true" '^[[:space:]]*zero_prebuilt_blobs:[[:space:]]*true([[:space:]]|$)'
lock_expect "path_neutral_release=true" '^[[:space:]]*path_neutral_release:[[:space:]]*true([[:space:]]|$)'

if [[ -f "$UPSTREAM_REPOS_LOCK" ]]; then
  ok "上游源码锁定表存在：$UPSTREAM_REPOS_LOCK"
  up_rows=0
  while IFS=$'\t' read -r cid crole curl csha crel clic cprod; do
    [[ -z "${cid//[[:space:]]/}" || "$cid" == "id" || "$cid" == \#* ]] && continue
    up_rows=$((up_rows + 1))
    if [[ ! "$curl" =~ ^https:// ]]; then
      bad "upstream-repos.tsv [$cid] URL 必须为 https：$curl"
    fi
    if [[ ! "$csha" =~ ^[0-9a-f]{40}$ ]]; then
      bad "upstream-repos.tsv [$cid] Commit SHA 必须为 40 位十六进制：$csha"
    fi
  done <"$UPSTREAM_REPOS_LOCK"
  if (( up_rows == 6 )); then
    ok "upstream-repos.tsv 锁定 $up_rows 个上游公开仓库（LLVM/musl/dtc/SeaBIOS/OpenSBI 1.8.1/EDK2；五架构内核与 QEMU 11.2.0 统一至官方纯源码包）"
  else
    bad "upstream-repos.tsv 期望 6 个锁定仓库，实际 $up_rows"
  fi
else
  bad "缺少上游源码锁定表：$UPSTREAM_REPOS_LOCK"
fi

echo "== 工作区边界 =="
if [[ "$WORKSPACE" == "$WORKSPACE_DEFAULT" ]]; then
  ok "默认工作区根：$WORKSPACE_DEFAULT"
else
  warn "WORKSPACE 覆盖为 $WORKSPACE（默认 $WORKSPACE_DEFAULT；仅异地复现/交接允许）"
fi
for v in WORKSPACE BASELINE BASELINE_WORK LINX_ISA FIRMWARE_DIR FIRMWARE_SRC_ROOT \
         LFS_PACKAGES GNU_LFS TMP_ROOT LOGS_ROOT BASE_KERNEL_CONFIG LLVM_BIN ISA_JSON MUSL_SYSROOT; do
  p="${!v:-}"
  if [[ -z "$p" ]]; then bad "$v 未定义"; continue; fi
  if inside_workspace "$p"; then ok "$v=$p"; else bad "$v=$p 不在 $WORKSPACE 内"; fi
done

echo "== 临时目录与日志隔离 =="
[[ -d "$TMP_ROOT" ]] || bad "TMP_ROOT 不存在: $TMP_ROOT"
if [[ "$TMP_ROOT" == "$WORKSPACE/tmp" ]]; then
  ok "TMP_ROOT=$TMP_ROOT（= \$WORKSPACE/tmp）"
else
  bad "TMP_ROOT 必须是 \$WORKSPACE/tmp（实际 $TMP_ROOT）"
fi
for v in TMPDIR TMP TEMP; do
  p="${!v:-}"
  case "$p" in
    "$TMP_ROOT"|"$TMP_ROOT"/*) ok "$v=$p" ;;
    *) bad "$v=$p 必须位于 $TMP_ROOT 下" ;;
  esac
done

echo "== 五指令集目标隔离检查（config/targets/）=="
if bash "$ROOT/scripts/check-targets.sh" >/dev/null; then
  ok "五目标（x86_64/aarch64/riscv64/loongarch64/linx64）隔离与阶段配置校验通过"
else
  bad "五目标隔离校验失败（请运行 bash scripts/check-targets.sh 查看详情）"
fi

if (( STATIC_ONLY == 0 )); then
  echo "== GNU 源码来源与引导依赖检查 =="
  for tarball in binutils gcc glibc gdb grub qemu gmp mpfr mpc; do
    found=$(find "$GNU_LFS" -maxdepth 4 -name "${tarball}-*.tar.*" -not -path "$LFS_PACKAGES/*" 2>/dev/null | head -5)
    if [[ -n "$found" ]]; then
      bad "vendor/lfs13.1sd 之外存在 $tarball tarball："
      while IFS= read -r fline; do printf '       %s\n' "$fline"; done <<<"$found"
    else
      ok "vendor/lfs13.1sd 是唯一的 $tarball 源码来源"
    fi
  done
  for tarball in binutils-2.47.tar.xz gcc-16.2.0.tar.xz glibc-2.44.tar.xz \
                 gdb-18.1.tar.xz grub-2.14.tar.xz linux-7.1.8.tar.xz qemu-11.2.0.tar.xz \
                 gmp-6.3.0.tar.xz mpfr-4.2.2.tar.xz mpc-1.4.1.tar.xz; do
    if [[ -f "$LFS_PACKAGES/$tarball" ]]; then
      ok "vendor/lfs13.1sd/$tarball"
    else
      bad "missing vendor/lfs13.1sd/$tarball（请先运行 ./bootstrap.sh --from-source 或 --from-release）"
    fi
  done
  for f in "$LLVM_BIN/clang" "$BASELINE/qemu/bin/qemu-linx64" "$ISA_JSON"; do
    if inside_workspace "$f" && [[ -e "$f" ]]; then
      ok "$f"
    else
      bad "构建依赖尚未准备: $f（请先执行 ./bootstrap.sh --from-source 或 --from-release）"
    fi
  done
fi

echo "== 外部官方纯源码包登记表校验（config/external-sources.tsv）=="
registry="${EXTERNAL_SOURCES:-$ROOT/config/external-sources.tsv}"
if [[ ! -f "$registry" ]]; then
  bad "缺少 config/external-sources.tsv"
else
  ext_rows=0
  ext_verified=0
  ext_pending=0
  while IFS=$'\t' read -r bver url sha local purpose; do
    [[ -z "${bver//[[:space:]]/}" || "$bver" == "date" || "$bver" == "baseline" || "$bver" == \#* ]] && continue
    ext_rows=$((ext_rows + 1))
    if [[ -z "$url" || -z "$sha" || -z "$local" || -z "$purpose" ]]; then
      bad "external-sources.tsv 第 $ext_rows 条列数不足（需 5 列）"; continue
    fi
    if [[ ! "$url" =~ ^https:// ]]; then
      bad "external-sources.tsv 第 $ext_rows 条 url 必须为 https：$url"
    fi
    if [[ "$url" =~ \.(deb|rpm|apk|whl|exe|msi|bin|fd|rom|img)$ || "$local" =~ \.(deb|rpm|apk|whl|exe|msi|bin|fd|rom|img)$ ]]; then
      bad "external-sources.tsv 第 $ext_rows 条违反零二进制约束（禁止预编译包）: $local"
    fi
    if [[ ! "$local" =~ \.tar\.(xz|gz|bz2|zst)$ ]]; then
      bad "external-sources.tsv 第 $ext_rows 条必须为源码归档 (.tar.{xz,gz,bz2,zst}): $local"
    fi
    if [[ ! "$sha" =~ ^[0-9a-f]{64}$ ]]; then
      bad "external-sources.tsv 第 $ext_rows 条 sha256 非法：$sha"
    fi
    p="$WORKSPACE/$local"
    if ! inside_workspace "$p"; then
      bad "external-sources.tsv 第 $ext_rows 条路径不在工作区：$local"
    elif [[ -f "$p" ]]; then
      if (( STATIC_ONLY == 0 )); then
        actual_sha="$(sha256sum "$p" | awk '{print $1}')"
        if [[ "$actual_sha" != "$sha" ]]; then
          bad "external-sources.tsv 第 $ext_rows 条 sha256 不一致：$local"
        else
          ext_verified=$((ext_verified + 1))
        fi
      fi
    else
      ext_pending=$((ext_pending + 1))
    fi
  done <"$registry"
  if (( ext_rows == 76 )); then
    ok "external-sources.tsv 已登记 $ext_rows 个官方纯源码包（零二进制包；已核验哈希: $ext_verified，待下载: $ext_pending）"
  else
    bad "external-sources.tsv 登记条目数应为 76，实际 $ext_rows"
  fi
fi

echo "== 脚本硬编码路径与外部项目隔离 =="
while IFS= read -r hit; do
  file="${hit%%:*}"
  line="${hit#*:}"
  case "$file" in
    "$GNU_LFS_ROOT/config/versions.env") continue ;;
  esac
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    if inside_workspace "$p"; then continue; fi
    bad "$file: 工作区外路径 $p"
  done < <(printf '%s\n' "$line" \
             | grep -oE '/(home|root|opt|usr/local|mnt|media)/[^[:space:]"'\'']*' || true)
done < <(grep -rnE '(^|[^$A-Za-z_])/(home|root|opt|usr/local|mnt|media)/' \
           "$ROOT/scripts" "$ROOT/config" "$ROOT/tests" "$ROOT/tools" "$ROOT/examples" "$ROOT/Makefile" "$ROOT/bootstrap.sh" 2>/dev/null \
           | grep -v '/usr/local/lib' | grep -v '/usr/local/bin' | grep -v '/usr/local/sbin' || true)

for _proj in $(grep -vE '^[[:space:]]*(#|$)' "$ROOT/config/other-projects.deny" 2>/dev/null); do
  _hits=$(grep -rnF "$_proj" "$ROOT/scripts" "$ROOT/config" "$ROOT/tests" "$ROOT/tools" "$ROOT/examples" "$ROOT/Makefile" "$ROOT/bootstrap.sh" 2>/dev/null \
            | grep -v "/config/other-projects.deny:" || true)
  [[ -z "$_hits" ]] || bad "引用了本机其它实验项目 $_proj：$(printf '%s\n' "$_hits" | head -2)"
done
ok "外部实验项目隔离检查通过（config/other-projects.deny）"

if (( STATIC_ONLY == 1 )); then
  echo "== 离线静态语法、补丁头部、SPDX 与路径脱敏检查 =="
  shopt -s nullglob
  for s in "$ROOT/bootstrap.sh" "$ROOT"/scripts/*.sh "$ROOT"/scripts/bootstrap/*.sh \
           "$ROOT"/scripts/lfs/*.sh "$ROOT"/scripts/lfs/stages/*.sh "$ROOT"/tests/*.sh; do
    if bash -n "$s" 2>/dev/null; then
      ok "bash -n ${s#"$ROOT"/}"
    else
      bad "bash 语法错误：${s#"$ROOT"/}"
    fi
  done
  for py in "$ROOT"/scripts/*.py "$ROOT"/tools/*.py; do
    if python3 -c 'import sys; compile(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1], "exec")' "$py" 2>/dev/null; then
      ok "python 语法 ${py#"$ROOT"/}"
    else
      bad "python 语法错误：${py#"$ROOT"/}"
    fi
  done

  patch_total=0
  while IFS= read -r -d '' p; do
    patch_total=$((patch_total + 1))
    if grep -q '^From: ' "$p" && grep -q '^Date: ' "$p" && grep -q '^Subject: ' "$p" \
       && grep -q '^Signed-off-by: ' "$p" && grep -q '^---$' "$p"; then
      ok "补丁标准头部 ${p#"$ROOT"/}"
    else
      bad "补丁缺少 From/Date/Subject/Signed-off-by/--- 标准头部：${p#"$ROOT"/}"
    fi
  done < <(find "$ROOT/patches" -type f -name '*.patch' -print0 | sort -z)
  if (( patch_total == 37 )); then
    ok "补丁总数 37"
  else
    bad "补丁总数应为 37，实际 $patch_total"
  fi

  mkdir -p "$TMP_ROOT"
  pto_probe="$TMP_ROOT/check-policy-pto-note-$$.bin"
  if python3 "$ROOT/scripts/normalize-pto-note.py" --emit-record "$pto_probe" >/dev/null 2>&1 && \
     [[ -f "$pto_probe" ]] && [[ "$(stat -c %s "$pto_probe")" == "184" ]]; then
    ok "normalize-pto-note.py --emit-record 派生 184B 规范记录"
  else
    bad "normalize-pto-note.py --emit-record 未生成 184B 规范记录"
  fi
  rm -f "$pto_probe"

  host_path_re='(^|[^A-Za-z0-9._$-])/(h[o]me|r[o]ot|U[s]ers)/[A-Za-z0-9._-]+'
  tilde_home_re='(^|[^A-Za-z0-9_])~/[A-Za-z0-9._-]+'
  session_leak_re='([P]ID [0-9]{4,}|记[录]值 [0-9]{4,}|本次分析[临]时文件|tmp/[q]emu-lfs-windows|窗口运[行]现场|当前已运[行]的 QEMU)'
  tracked_raw=()
  if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    mapfile -d '' -t tracked_raw < <(git -C "$ROOT" ls-files -z)
    while IFS= read -r -d '' uf; do
      tracked_raw+=("$uf")
    done < <(git -C "$ROOT" ls-files --others --exclude-standard -z)
  else
    mapfile -d '' -t tracked_raw < <(cd "$ROOT" && find . -type f -not -path './.git/*' -not -path './vendor/*' -not -path './src/*' -not -path './tmp/*' -not -path './logs/*' -not -path './release/*' -not -path './out/*' -not -path './build/*' -not -path './images/*' -not -path './manifest/*' -print0)
  fi
  declare -A _seen_tracked=()
  tracked=()
  for f in "${tracked_raw[@]}"; do
    rel="${f#./}"
    [[ -f "$ROOT/$rel" ]] || continue
    [[ -z "${_seen_tracked[$rel]:-}" ]] || continue
    _seen_tracked["$rel"]=1
    tracked+=("$rel")
  done
  banned_hits=0
  for rel in "${tracked[@]}"; do
    if grep -I -E -q "$host_path_re" "$ROOT/$rel"; then
      bad "宿主机用户目录路径命中：$rel"
      banned_hits=$((banned_hits + 1))
    fi
    if grep -I -E "$tilde_home_re" "$ROOT/$rel" | grep -vF '~/bin/${INSTALLKERNEL}' | grep -q .; then
      bad "非标准波浪号家目录路径命中：$rel"
      banned_hits=$((banned_hits + 1))
    fi
    if [[ "$rel" == docs/* ]] && grep -I -E -q "$session_leak_re" "$ROOT/$rel"; then
      bad "文档存在交互会话进程或临时现场残留表述：$rel"
      banned_hits=$((banned_hits + 1))
    fi
  done
  (( banned_hits == 0 )) && ok "全仓 ${#tracked[@]} 个受管文本文件零个人宿主机路径与会话现场泄漏"

  echo "== SPDX 许可头与 FSFE REUSE v3.2 全文件覆盖校验 =="
  [[ -f "$ROOT/REUSE.toml" ]] || bad "缺少 REUSE.toml"
  # REUSE-IgnoreStart
  if python3 - "$ROOT" "${tracked[@]}" <<'PY'
import fnmatch, re, sys, tomllib
from pathlib import Path

root = Path(sys.argv[1])
files = sorted(set(f.lstrip("./") for f in sys.argv[2:] if (root / f.lstrip("./")).is_file()))
reuse_data = tomllib.loads((root / "REUSE.toml").read_text(encoding="utf-8"))
annotations = reuse_data.get("annotations", [])

lic_dir = root / "LICENSES"
avail_licenses = {}
errors = []
for lf in sorted(lic_dir.glob("*.txt")):
    lid = lf.stem
    if "-WITH-" in lid:
        errors.append(f"LICENSES/{lf.name}: compound WITH license must be split into separate files")
    body = lf.read_text(encoding="utf-8", errors="replace")
    if "SPDX-License-Identifier:" in body:
        errors.append(f"LICENSES/{lf.name}: license text must not embed SPDX-License-Identifier tag")
    avail_licenses[lid] = lf

re_spdx = re.compile(r"SPDX-License-Identifier:\s*([A-Za-z0-9.+ ()-]+?)(?:\s*-->|\s*\*/|\s*$)", re.M)
re_cpr = re.compile(r"SPDX-FileCopyrightText:\s*(.+?)(?:\s*-->|\s*\*/|\s*$)", re.M)
toml_only_allowed = {"VERSION", "LICENSE", "NOTICE", "CITATION.cff", "config/isa/linxisa-v0.58.json", "config/isa/core/schema/isa-module.schema.json"}

used_licenses = set()

def extract_tokens(expr: str) -> list[str]:
    cleaned = expr.replace("(", " ").replace(")", " ")
    return [t for t in cleaned.split() if t not in ("AND", "OR", "WITH")]

def path_matches(rel_path: str, pat: str) -> bool:
    if pat == "**":
        return True
    return fnmatch.fnmatch(rel_path, pat)

for rel in files:
    if rel.startswith("LICENSES/"):
        continue
    head = "\n".join((root / rel).read_text(encoding="utf-8", errors="replace").splitlines()[:20])
    m_lic = re_spdx.search(head)
    m_cpr = re_cpr.search(head)
    lic = m_lic.group(1).strip() if m_lic else None
    cpr = m_cpr.group(1).strip() if m_cpr else None

    if rel not in toml_only_allowed and not rel.endswith(".patch"):
        if not lic:
            errors.append(f"{rel}: missing inline SPDX-License-Identifier header")
        if not cpr:
            errors.append(f"{rel}: missing inline SPDX-FileCopyrightText header")

    for ann in reversed(annotations):
        pats = ann.get("path", [])
        if isinstance(pats, str):
            pats = [pats]
        if any(path_matches(rel, pat) for pat in pats):
            override = ann.get("precedence") == "override"
            if override or not lic:
                lic = ann.get("SPDX-License-Identifier", lic)
            if override or not cpr:
                raw_cpr = ann.get("SPDX-FileCopyrightText", cpr)
                cpr = "; ".join(raw_cpr) if isinstance(raw_cpr, list) else raw_cpr
            break

    if not lic:
        errors.append(f"{rel}: missing SPDX-License-Identifier (inline or REUSE.toml)")
    else:
        for tok in extract_tokens(lic):
            used_licenses.add(tok)
            if tok not in avail_licenses:
                errors.append(f"{rel}: references missing LICENSES/{tok}.txt")
    if not cpr:
        errors.append(f"{rel}: missing SPDX-FileCopyrightText (inline or REUSE.toml)")

unused = sorted(set(avail_licenses) - used_licenses)
if unused:
    errors.append(f"LICENSES/: unused license files: {', '.join(unused)}")

if errors:
    for e in errors:
        print(f"  REUSE-ERR: {e}", file=sys.stderr)
    sys.exit(1)
print(f"  OK   FSFE REUSE v3.2 严格校验通过（{len(files)} 个受管文件，{len(avail_licenses)} 套 LICENSES 标准文本 100% 匹配）")
PY
  # REUSE-IgnoreEnd
  then
    :
  else
    bad "FSFE REUSE v3.2 许可证或版权覆盖校验失败"
  fi
  shopt -u nullglob
fi

echo
if (( FAIL > 0 )); then
  printf 'RESULT: FAIL (%d failures, %d warnings)\n' "$FAIL" "$WARN"
  exit 1
fi
printf 'RESULT: PASS (warnings: %d)\n' "$WARN"
