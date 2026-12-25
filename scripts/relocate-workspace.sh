#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 异地工作区自动重定位工具（五指令集多目标感知，幂等）。
#
# 解决预构建交叉工具链（build/targets/<t>/lfs/tools）与目标 sysroot（build/targets/<t>/lfs）
# 在异地目录运行时的编译期硬编码前缀问题。
set -euo pipefail

GNU_LFS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../config/versions.env
source "$GNU_LFS_ROOT/config/versions.env"

FORCE=0
QUIET=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    --quiet) QUIET=1 ;;
    -h|--help)
      echo "usage: relocate-workspace.sh [--force] [--quiet]"
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

info() { (( QUIET )) || printf '[%s] [relocate] %s\n' "$(date '+%F %T')" "$*"; }

STAMP="$GNU_LFS_ROOT/build/.relocated-workspace"
if [[ ! -d "$GNU_LFS_ROOT/build/targets" ]]; then
  exit 0
fi
if (( FORCE == 0 )) && [[ -f "$STAMP" ]] && [[ "$(cat "$STAMP" 2>/dev/null || true)" == "$WORKSPACE" ]]; then
  exit 0
fi

TARGET_WS="$WORKSPACE"

for tenv in "$GNU_LFS_ROOT"/config/targets/*/target.env; do
  [[ -f "$tenv" ]] || continue
  tname="$(basename "$(dirname "$tenv")")"
  TARGET_LFS="$GNU_LFS_ROOT/build/targets/$tname/lfs"
  [[ -d "$TARGET_LFS" ]] || continue

  triplet="$(awk -F= '/^TARGET_TRIPLET=/{print $2; exit}' "$tenv")"
  slibdir="$(awk -F= '/^TARGET_SLIBDIR=/{print $2; exit}' "$tenv")"
  libdir="$(awk -F= '/^TARGET_LIBDIR=/{print $2; exit}' "$tenv")"
  [[ -n "$triplet" ]] || continue

  declare -A OLD_PREFIXES=()
  if [[ -f "$STAMP" ]]; then
    prev_ws="$(cat "$STAMP" 2>/dev/null || true)"
    [[ -n "$prev_ws" && "$prev_ws" != "$TARGET_WS" ]] && OLD_PREFIXES["$prev_ws"]=1
  fi

  CROSS_GCC="$TARGET_LFS/tools/bin/$triplet-gcc"
  if [[ -x "$CROSS_GCC" ]]; then
    raw_sysroot="$("$CROSS_GCC" -print-sysroot 2>/dev/null || true)"
    suffix="/build/targets/$tname/lfs"
    if [[ "$raw_sysroot" == *"$suffix" ]]; then
      cand="${raw_sysroot%"$suffix"}"
      [[ -n "$cand" && "$cand" != "$TARGET_WS" ]] && OLD_PREFIXES["$cand"]=1
    fi
  fi

  for la_probe in "$TARGET_LFS/tools/$triplet/lib/libstdc++.la" "$TARGET_LFS/usr/lib/libmpfr.la" "$TARGET_LFS/tools/lib/gcc/$triplet"/*/plugin/include/configargs.h; do
    [[ -f "$la_probe" ]] || continue
    while IFS= read -r cand; do
      [[ -n "$cand" && "$cand" != "$TARGET_WS" ]] && OLD_PREFIXES["$cand"]=1
    done < <(grep -oE "/[^[:space:]'\"]+/build/targets/$tname/lfs" "$la_probe" 2>/dev/null \
               | sed "s|/build/targets/$tname/lfs\$||" | sort -u || true)
  done

  for gccdir in "$TARGET_LFS/tools/lib/gcc/$triplet"/*; do
    [[ -d "$gccdir" ]] || continue
    cat >"$gccdir/specs" <<SPECS
*lib:
%{pthread:-lpthread} %{shared:-lc} %{!shared:%{profile:-lc_p}%{!profile:-lc}}

*link:
--eh-frame-hdr %(link_target)

*self_spec:
%{!--sysroot=*:--sysroot=$TARGET_LFS -B$TARGET_LFS${libdir:-/usr/lib}/ -B$TARGET_LFS${slibdir:-/lib}/}
SPECS
    info "updated [$tname] cross-gcc specs: $gccdir/specs"
  done

  if (( ${#OLD_PREFIXES[@]} > 0 )); then
    RELOCATE_QUIET="$QUIET" python3 - "$TARGET_WS" "$TARGET_LFS" "${!OLD_PREFIXES[@]}" <<'PY'
import os, sys
from pathlib import Path

new_ws = sys.argv[1]
lfs = Path(sys.argv[2])
old_prefixes = [p for p in sys.argv[3:] if p and p != new_ws]

candidates: list[Path] = []
for pattern in (
    "tools/*/lib/ldscripts/*",
    "tools/*/lib/*.la",
    "tools/*/lib/*-gdb.py",
    "tools/lib/gcc/*/*/install-tools/mkheaders.conf",
    "tools/libexec/gcc/*/*/install-tools/mkheaders",
    "tools/libexec/gcc/*/*/*.la",
    "tools/lib/gcc/*/*/plugin/include/*.h",
    "tools/lib/gcc/*/*/plugin/gtype.state",
    "usr/lib/*.la",
    "usr/lib64/*.la",
    "usr/lib/gcc/*/*/install-tools/mkheaders.conf",
    "usr/lib/gcc/*/*/plugin/include/*.h",
    "usr/lib/gcc/*/*/plugin/gtype.state",
    "usr/include/curses.h",
):
    candidates.extend(lfs.glob(pattern))

updated = 0
for path in candidates:
    if not path.is_file() or path.is_symlink():
        continue
    try:
        raw = path.read_bytes()
    except OSError:
        continue
    if b"\x00" in raw[:4096]:
        continue
    text = raw.decode("utf-8", "surrogateescape")
    orig = text
    for old in old_prefixes:
        text = text.replace(old, new_ws)
    if text != orig:
        path.write_bytes(text.encode("utf-8", "surrogateescape"))
        updated += 1

if updated and os.environ.get("RELOCATE_QUIET") != "1":
    print(f"[relocate] updated {updated} metadata/script file(s) under {lfs}")
PY
  fi

  DBUS_SESSION="$TARGET_LFS/usr/share/dbus-1/session.conf"
  if [[ -f "$DBUS_SESSION" ]] && grep -q 'unix:tmpdir=.*/tmp' "$DBUS_SESSION"; then
    sed -i -E 's|<listen>unix:tmpdir=[^<]+</listen>|<listen>unix:tmpdir=/tmp</listen>|g' "$DBUS_SESSION"
    info "normalized [$tname] dbus session.conf tmpdir -> /tmp"
  fi

  L4_DONE="$GNU_LFS_ROOT/build/targets/$tname/L4.done"
  if [[ -f "$L4_DONE" ]]; then
    python3 - "$L4_DONE" "$TARGET_WS" "${!OLD_PREFIXES[@]}" <<'PY'
import os, re, sys
from pathlib import Path

l4 = Path(sys.argv[1])
prefixes = [p.rstrip("/") + "/" for p in sys.argv[2:] if p]
st = l4.stat()
txt = l4.read_text(encoding="utf-8", errors="replace")
orig = txt
for pref in prefixes:
    txt = txt.replace(pref, "")
txt = re.sub(r"(/[^ \t\n]+)/(?=build/targets/|logs/targets/|vendor/firmware/)", "", txt)
if txt != orig:
    l4.write_text(txt, encoding="utf-8")
    os.utime(l4, ns=(st.st_atime_ns, st.st_mtime_ns))
PY
  fi
  unset OLD_PREFIXES
done

mkdir -p "$(dirname "$STAMP")"
printf '%s\n' "$WORKSPACE" >"$STAMP"
info "workspace relocated cleanly to $WORKSPACE"
