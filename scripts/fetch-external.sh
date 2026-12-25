#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 官方纯源码联网获取与 SHA-256 登记工具：工作区资源不足时从互联网获取资源。
#
# 规则（config/versions.env + scripts/check-policy.sh 强制）：
#   - 默认 ALLOW_NETWORK=0，本脚本会拒绝执行；显式 ALLOW_NETWORK=1 后用；
#   - 下载到 $WORKSPACE/tmp（不使用系统 /tmp），校验 sha256 合格后才移入工作区；
#   - 自动在 config/external-sources.tsv 追加登记行（date url sha256 local_path purpose）；
#   - 落地路径必须在 $WORKSPACE 内；不覆盖已存在且哈希一致的文件。
#
# 用法：
#   ALLOW_NETWORK=1 bash scripts/fetch-external.sh \
#       --url https://... --sha256 <64-hex> \
#       --dest vendor/lfs13.1sd/foo-1.0.tar.xz --purpose "LFS 官方上游纯源码包"
#   --dest 为相对 $WORKSPACE 的路径（或 $WORKSPACE 内绝对路径）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

URL=""
SHA=""
DEST=""
PURPOSE=""
FORCE=0
NO_REGISTER=0

usage() {
  cat <<'EOF'
usage: fetch-external.sh --url URL --sha256 HEX --dest PATH --purpose TEXT [--force] [--no-register]
  官方源码联网获取：下载到 $WORKSPACE/tmp，校验 sha256，移入工作区并登记 external-sources.tsv。
  需要 ALLOW_NETWORK=1（默认 0 拒绝联网）。
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url) URL="${2:-}"; shift 2 ;;
    --sha256) SHA="${2:-}"; shift 2 ;;
    --dest) DEST="${2:-}"; shift 2 ;;
    --purpose) PURPOSE="${2:-}"; shift 2 ;;
    --force) FORCE=1; shift ;;
    --no-register) NO_REGISTER=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

[[ -n "$URL" && -n "$SHA" && -n "$DEST" && -n "$PURPOSE" ]] || { usage >&2; exit 2; }
[[ "$URL" =~ ^https:// ]] || die "url 必须是 https：$URL"
[[ "$SHA" =~ ^[0-9a-f]{64}$ ]] || die "sha256 必须是 64 位小写十六进制：$SHA"
if [[ "${ALLOW_NETWORK:-0}" != "1" ]]; then
  die "ALLOW_NETWORK=0（默认只用工作区资源）；确认工作区资源不足后显式 ALLOW_NETWORK=1 再执行"
fi

case "$DEST" in
  /*) dest_path="$DEST" ;;
  *)  dest_path="$WORKSPACE/$DEST" ;;
esac
case "$dest_path" in
  "$WORKSPACE"/?*) ;;
  *) die "dest 必须在工作区内（\$WORKSPACE）：$DEST" ;;
esac
[[ ! -e "$dest_path" || "$FORCE" == "1" ]] || die "目标已存在（如需覆盖加 --force）：$dest_path"

command -v curl >/dev/null || command -v wget >/dev/null || die "需要 curl 或 wget"

TMP_FILE="$TMP_ROOT/fetch-external.$$.$(basename "$dest_path")"
trap 'rm -f "$TMP_FILE"' EXIT

log "downloading $URL -> $TMP_FILE"
if command -v curl >/dev/null; then
  curl -fL --retry 3 --connect-timeout 15 -o "$TMP_FILE" "$URL"
else
  wget -O "$TMP_FILE" "$URL"
fi

actual_sha="$(sha256sum "$TMP_FILE" | awk '{print $1}')"
[[ "$actual_sha" == "$SHA" ]] || die "sha256 mismatch: actual=$actual_sha expected=$SHA（已丢弃下载文件）"

mkdir -p "$(dirname "$dest_path")"
mv -f "$TMP_FILE" "$dest_path"
trap - EXIT
log "saved $dest_path (sha256 $actual_sha)"

if [[ "$NO_REGISTER" != "1" ]]; then
  registry="${EXTERNAL_SOURCES:-$ROOT/config/external-sources.tsv}"
  [[ -f "$registry" ]] || die "缺少登记表：$registry"
  date_str="$(date '+%F')"
  # 相对路径登记（$WORKSPACE 内）
  rel_dest="${dest_path#"$WORKSPACE"/}"
  row="$date_str"$'\t'"$URL"$'\t'"$SHA"$'\t'"$rel_dest"$'\t'"$PURPOSE"
  if grep -qxF "$row" "$registry"; then
    log "already registered: $rel_dest"
  else
    printf '%s\n' "$row" >>"$registry"
    log "registered in $registry: $rel_dest"
  fi
fi

log "done; verify with: make env-check (ALLOW_NETWORK=1) 或 bash scripts/check-policy.sh"
