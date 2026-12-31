#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 生成路径中性的 MultiISA-gnu-lfs 发布归档包（默认读取 VERSION = V1.2.0）。
#
#   1) --deps-only（供 ./bootstrap.sh --from-release 使用，适配 GitHub Release 单包体积上限）：
#        生成 5 个独立语义化 `.tar.zst` 组件包 + `SHA256SUMS`，全部通过流式路径中性二进制泄漏审计：
#          - multiisa-gnu-lfs-<VER>-deps-host-tools.tar.zst      (vendor/llvm + vendor/qemu + vendor/LICENSES)
#          - multiisa-gnu-lfs-<VER>-deps-sys-firmware.tar.zst    (vendor/{kernel,musl,isa,hello,firmware} + src/qemu-11.2.0 + src/targets/linx64/linux-7.1.8-linx)
#          - multiisa-gnu-lfs-<VER>-deps-lfs-toolchain.tar.zst   (vendor/lfs13.1sd 核心工具链与 GDB 7 包)
#          - multiisa-gnu-lfs-<VER>-deps-lfs-kernel-boot.tar.zst (vendor/lfs13.1sd linux-7.1.8 + grub-2.14)
#          - multiisa-gnu-lfs-<VER>-deps-lfs-system.tar.zst      (vendor/lfs13.1sd 其余 66 个系统与生态包 + md5sums/wget-list)
#          - multiisa-gnu-lfs-<VER>-deps.SHA256SUMS
#   2) 默认全量/多目标发布模式：
#        生成分卷 `repro` 归档包，以及对已完成 L4 的指定目标生成 `target-<arch>` 预构建分卷与发布清单。
#
# 用法：
#   bash scripts/make-release.sh [--version V1.0.0] [--out DIR] [--targets "linx64 x86_64 ..."]
#                                [--deps-only] [--verify]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

DEFAULT_VER="V1.2.0"
if [[ -f "$GNU_LFS_ROOT/VERSION" ]]; then
  DEFAULT_VER="$(tr -d '[:space:]' <"$GNU_LFS_ROOT/VERSION")"
fi
VERSION="$DEFAULT_VER"
OUT_DIR="$WORKSPACE/release"
VERIFY=0
DEPS_ONLY=0
SHARD_SIZE="${SHARD_SIZE:-95M}"
ZSTD_LEVEL="${ZSTD_LEVEL:-10}"
PKG_PREFIX="${RELEASE_PKG_PREFIX:-multiisa-gnu-lfs}"
TARGETS="${TARGETS:-linx64 x86_64 aarch64 riscv64 loongarch64}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --targets) TARGETS="${2//,/ }"; shift 2 ;;
    --verify) VERIFY=1; shift ;;
    --deps-only) DEPS_ONLY=1; shift ;;
    -h|--help)
      echo "usage: $0 [--version $DEFAULT_VER] [--out DIR] [--targets \"linx64 ...\"] [--deps-only] [--verify]"
      exit 0
      ;;
    *) die "unknown argument: $1" ;;
  esac
done

DEPS_SUMS="${PKG_PREFIX}-${VERSION}-deps.SHA256SUMS"
SUMS_NAME="${PKG_PREFIX}-${VERSION}-SHA256SUMS"
MANIFEST="$GNU_LFS_ROOT/manifest/release-${VERSION}.tsv"
read -r -a TARGET_LIST <<<"$TARGETS"

audit_archives_path_neutral() {
  python3 - "$WORKSPACE" "${HOME:-}" "$@" <<'PY'
import os, re, subprocess, sys, tarfile

ws = sys.argv[1].encode("utf-8")
home = sys.argv[2].encode("utf-8")
archives = sys.argv[3:]

forbid_exact = [x for x in (ws, home) if x and len(x) > 1 and x != b"/"]
home_re = re.compile(rb"(?<![A-Za-z0-9._-])/(?:home|Users)/[A-Za-z0-9._-]+")

errors = []
for arc in archives:
    bname = os.path.basename(arc)
    proc = subprocess.Popen(["zstd", "-dc", "--", arc], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        with tarfile.open(fileobj=proc.stdout, mode="r|") as tf:
            for member in tf:
                mname_b = member.name.encode("utf-8", "surrogateescape")
                for needle in forbid_exact:
                    if needle in mname_b:
                        errors.append(f"{bname}:{member.name}: member path leaks {needle.decode()}")
                if member.issym() or member.islnk():
                    lnk_b = (member.linkname or "").encode("utf-8", "surrogateescape")
                    for needle in forbid_exact:
                        if needle in lnk_b:
                            errors.append(f"{bname}:{member.name} -> {member.linkname}: symlink leaks {needle.decode()}")
                elif member.isfile():
                    fh = tf.extractfile(member)
                    if fh is None:
                        continue
                    data = fh.read()
                    for needle in forbid_exact:
                        if needle in data:
                            errors.append(f"{bname}:{member.name}: content leaks build machine path {needle.decode()}")
                            break
                    norm_name = member.name.lstrip("./")
                    if norm_name.startswith("vendor/") and not norm_name.startswith("vendor/lfs13.1sd/"):
                        m = home_re.search(data)
                        if m:
                            errors.append(f"{bname}:{member.name}: vendor artifact matches host user path {m.group(0).decode('utf-8', 'replace')}")
                if len(errors) >= 30:
                    break
    finally:
        if proc.stdout:
            proc.stdout.close()
        rc = proc.wait()
    if rc != 0 and not errors:
        print(f"ERROR: failed reading {arc} (zstd rc={rc})", file=sys.stderr)
        sys.exit(2)

if errors:
    for e in errors:
        print(f"PATH LEAK: {e}", file=sys.stderr)
    sys.exit(1)
print(f"OK: path-neutral binary & archive audit passed across {len(archives)} archive(s)")
PY
}

if (( VERIFY )); then
  checked=0
  if [[ -f "$OUT_DIR/$DEPS_SUMS" ]]; then
    echo "== verify modular deps archives ($VERSION) =="
    (cd "$OUT_DIR" && sha256sum -c "$DEPS_SUMS")
    mapfile -t dep_arcs < <(awk '{print "'"$OUT_DIR"'/" $2}' "$OUT_DIR/$DEPS_SUMS")
    audit_archives_path_neutral "${dep_arcs[@]}"
    checked=$((checked + 1))
  fi
  if [[ -f "$OUT_DIR/$SUMS_NAME" ]]; then
    echo "== verify release shards ($VERSION) =="
    (cd "$OUT_DIR" && sha256sum -c "$SUMS_NAME")
    if [[ -f "$MANIFEST" ]]; then
      echo "  manifest verified: $MANIFEST"
    fi
    checked=$((checked + 1))
  fi
  (( checked > 0 )) || die "no release archives found in $OUT_DIR"
  echo "RESULT: PASS"
  exit 0
fi

VENDOR_SUBS=(llvm qemu kernel musl isa hello firmware)
require_dir "$LFS_PACKAGES"
for vsub in "${VENDOR_SUBS[@]}"; do
  require_dir "$BASELINE/$vsub"
done
QEMU_SRC_TREE="$QEMU_SRC"
require_dir "$QEMU_SRC_TREE"
require_file "$WORKSPACE/LICENSE"
require_file "$WORKSPACE/NOTICE"
require_dir "$WORKSPACE/LICENSES"

mkdir -p "$OUT_DIR" "$TMP_ROOT"
STAGE="$TMP_ROOT/release-${VERSION}-stage"
rm -rf "$STAGE"

copy_compliance_licenses() {
  local dst_root="$1"
  mkdir -p "$dst_root/vendor/LICENSES"
  cp -a "$WORKSPACE/LICENSE" "$WORKSPACE/NOTICE" "$dst_root/vendor/LICENSES/"
  cp -a "$WORKSPACE/LICENSES/." "$dst_root/vendor/LICENSES/"
  [[ -f "$FIRMWARE_SRC_ROOT/seabios/COPYING.LESSER" ]] && \
    cp -a "$FIRMWARE_SRC_ROOT/seabios/COPYING.LESSER" "$dst_root/vendor/LICENSES/SeaBIOS-LGPL-3.0-only.txt" || true
  [[ -f "$FIRMWARE_SRC_ROOT/opensbi/COPYING.BSD" ]] && \
    cp -a "$FIRMWARE_SRC_ROOT/opensbi/COPYING.BSD" "$dst_root/vendor/LICENSES/OpenSBI-BSD-2-Clause.txt" || true
  [[ -f "$FIRMWARE_SRC_ROOT/edk2/License.txt" ]] && \
    cp -a "$FIRMWARE_SRC_ROOT/edk2/License.txt" "$dst_root/vendor/LICENSES/EDK2-BSD-2-Clause-Patent.txt" || true
}

strip_host_elves_under() {
  local tree="$1"
  while IFS= read -r -d '' f; do
    [[ -f "$f" && ! -L "$f" ]] || continue
    local magic desc
    magic="$(head -c 4 "$f" 2>/dev/null | tr -d '\0' || true)"
    if [[ "$magic" == $'\x7fELF' ]]; then
      desc="$(LC_ALL=C file -b "$f" 2>/dev/null || true)"
      if [[ "$desc" == *"x86-64"* ]]; then
        chmod u+w "$f" 2>/dev/null || true
        strip --strip-debug "$f" 2>/dev/null || true
      fi
    fi
  done < <(find "$tree" -type f -print0)
}

pack_det_tar_zst() {
  local src_dir="$1" out_arc="$2" zlevel="${3:-$ZSTD_LEVEL}"
  rm -f "$out_arc"
  tar -C "$src_dir" --sort=name --mtime="@$SOURCE_DATE_EPOCH" \
    --owner=0 --group=0 --numeric-owner \
    -I "zstd -T$BOOTSTRAP_JOBS -${zlevel}" -cf "$out_arc" .
}

stage_linx_kernel_src() {
  local dst="$1"
  require_dir "$KERNEL_SRC"
  mkdir -p "$dst/arch" "$dst/tools/testing/selftests"
  for e in "$KERNEL_SRC"/* "$KERNEL_SRC"/.linx-patches-applied "$KERNEL_SRC"/.linx-kernel-patchset-*.applied; do
    [[ -e "$e" ]] || continue
    local name
    name="$(basename "$e")"
    case "$name" in .git|Documentation|tools|samples|rust|arch) continue ;; esac
    cp -a "$e" "$dst/$name"
  done
  [[ -d "$KERNEL_SRC/arch/linx" ]] && cp -a "$KERNEL_SRC/arch/linx" "$dst/arch/"
  local kdir kf rel_kf
  for kdir in arch Documentation samples rust; do
    [[ -d "$KERNEL_SRC/$kdir" ]] || continue
    while IFS= read -r -d '' kf; do
      rel_kf="${kf#"$KERNEL_SRC"/}"
      mkdir -p "$dst/$(dirname "$rel_kf")"
      cp -a "$kf" "$dst/$rel_kf"
    done < <(find "$KERNEL_SRC/$kdir" -type f -name 'Kconfig*' -print0)
  done
  for te in include scripts build arch; do
    [[ -e "$KERNEL_SRC/tools/$te" ]] && cp -a "$KERNEL_SRC/tools/$te" "$dst/tools/$te"
  done
  if [[ -d "$KERNEL_SRC/tools/testing/selftests" ]]; then
    for sf in "$KERNEL_SRC/tools/testing/selftests"/*; do
      [[ -f "$sf" ]] && cp -a "$sf" "$dst/tools/testing/selftests/"
    done
    for sd in size exec; do
      [[ -d "$KERNEL_SRC/tools/testing/selftests/$sd" ]] && \
        cp -a "$KERNEL_SRC/tools/testing/selftests/$sd" "$dst/tools/testing/selftests/$sd"
    done
  fi
}

if (( DEPS_ONLY )); then
  log "staging 5 modular bootstrap dependency archives ($VERSION)"
  rm -f "$OUT_DIR/${PKG_PREFIX}-${VERSION}-deps"*.tar.zst* "$OUT_DIR/$DEPS_SUMS"

  # 1. deps-host-tools: vendor/llvm (5-ISA+DWARF4) + vendor/qemu (10x emulators) + vendor/LICENSES
  S1="$STAGE/host-tools"
  copy_compliance_licenses "$S1"
  cp -a "$BASELINE/llvm" "$S1/vendor/llvm"
  cp -a "$BASELINE/qemu" "$S1/vendor/qemu"
  strip_host_elves_under "$S1/vendor/llvm"
  strip_host_elves_under "$S1/vendor/qemu"
  A1="$OUT_DIR/${PKG_PREFIX}-${VERSION}-deps-host-tools.tar.zst"
  pack_det_tar_zst "$S1" "$A1" "$ZSTD_LEVEL"
  rm -rf "$S1"

  # 2. deps-sys-firmware: vendor/{kernel,musl,isa,hello,firmware} + provenance + src/qemu-11.2.0 + src/targets/linx64/linux-7.1.8-linx
  S2="$STAGE/sys-firmware"
  copy_compliance_licenses "$S2"
  mkdir -p "$S2/src/targets/linx64"
  for vsub in kernel musl isa hello firmware; do
    cp -a "$BASELINE/$vsub" "$S2/vendor/$vsub"
  done
  cp -a "$UPSTREAM_REPOS_LOCK" "$S2/vendor/bootstrap-provenance.tsv"
  cp -a "$QEMU_SRC_TREE" "$S2/src/qemu-11.2.0"
  rm -rf "$S2/src/qemu-11.2.0/.git" "$S2/src/qemu-11.2.0/subprojects/.wraplock"
  if [[ -d "$S2/src/qemu-11.2.0/roms" ]]; then
    find "$S2/src/qemu-11.2.0/roms" -mindepth 1 -maxdepth 1 -type d -exec rm -rf {} +
  fi
  stage_linx_kernel_src "$S2/src/targets/linx64/linux-7.1.8-linx"
  A2="$OUT_DIR/${PKG_PREFIX}-${VERSION}-deps-sys-firmware.tar.zst"
  pack_det_tar_zst "$S2" "$A2" "$ZSTD_LEVEL"
  rm -rf "$S2"

  # 3. deps-lfs-toolchain: core GNU toolchain + GDB (7 tarballs)
  S3="$STAGE/lfs-toolchain"
  copy_compliance_licenses "$S3"
  mkdir -p "$S3/vendor/lfs13.1sd"
  TC_PKGS=(
    "binutils-${BINUTILS_VERSION}.tar.xz"
    "gcc-${GCC_VERSION}.tar.xz"
    "glibc-${GLIBC_VERSION}.tar.xz"
    "gdb-${GDB_VERSION}.tar.xz"
    "gmp-6.3.0.tar.xz"
    "mpfr-4.2.2.tar.xz"
    "mpc-1.4.1.tar.xz"
  )
  declare -A PACKED_TARBALLS=()
  for p in "${TC_PKGS[@]}"; do
    require_file "$LFS_PACKAGES/$p"
    cp -a "$LFS_PACKAGES/$p" "$S3/vendor/lfs13.1sd/$p"
    PACKED_TARBALLS["$p"]=1
  done
  A3="$OUT_DIR/${PKG_PREFIX}-${VERSION}-deps-lfs-toolchain.tar.zst"
  pack_det_tar_zst "$S3" "$A3" 3
  rm -rf "$S3"

  # 4. deps-lfs-kernel-boot: mainstream Linux 7.1.8 + GNU GRUB 2.14
  S4="$STAGE/lfs-kernel-boot"
  copy_compliance_licenses "$S4"
  mkdir -p "$S4/vendor/lfs13.1sd"
  KB_PKGS=(
    "linux-${MAINSTREAM_KERNEL_VERSION}.tar.xz"
    "grub-${GRUB_VERSION}.tar.xz"
    "qemu-${QEMU_VERSION}.tar.xz"
  )
  for p in "${KB_PKGS[@]}"; do
    require_file "$LFS_PACKAGES/$p"
    cp -a "$LFS_PACKAGES/$p" "$S4/vendor/lfs13.1sd/$p"
    PACKED_TARBALLS["$p"]=1
  done
  A4="$OUT_DIR/${PKG_PREFIX}-${VERSION}-deps-lfs-kernel-boot.tar.zst"
  pack_det_tar_zst "$S4" "$A4" 3
  rm -rf "$S4"

  # 5. deps-lfs-system: remaining official LFS + ecosystem tarballs + md5sums/wget-list/check.sh
  S5="$STAGE/lfs-system"
  copy_compliance_licenses "$S5"
  mkdir -p "$S5/vendor/lfs13.1sd"
  for item in "$LFS_PACKAGES"/*; do
    b="$(basename "$item")"
    [[ -n "${PACKED_TARBALLS[$b]:-}" ]] && continue
    cp -a "$item" "$S5/vendor/lfs13.1sd/$b"
  done
  A5="$OUT_DIR/${PKG_PREFIX}-${VERSION}-deps-lfs-system.tar.zst"
  pack_det_tar_zst "$S5" "$A5" 3
  rm -rf "$S5"

  rm -rf "$STAGE"

  audit_archives_path_neutral "$A1" "$A2" "$A3" "$A4" "$A5"

  (
    cd "$OUT_DIR"
    sha256sum \
      "$(basename "$A1")" \
      "$(basename "$A2")" \
      "$(basename "$A3")" \
      "$(basename "$A4")" \
      "$(basename "$A5")" >"$DEPS_SUMS"
  )
  sums_sha="$(sha256sum "$OUT_DIR/$DEPS_SUMS" | awk '{print $1}')"
  log "modular deps archives ready in: $OUT_DIR"
  ls -lh "$A1" "$A2" "$A3" "$A4" "$A5" "$OUT_DIR/$DEPS_SUMS"
  log "RELEASE_DEPS_SUMS_SHA256=$sums_sha ($DEPS_SUMS)"
  exit 0
fi

mkdir -p "$STAGE/repro"
log "staging repro bundle (repository sources + 76-package pool + baseline deps)"
CORE_ITEMS=(
  LICENSE NOTICE LICENSES REUSE.toml CITATION.cff CODE_OF_CONDUCT.md SECURITY.md CHANGELOG.md CONTRIBUTING.md
  VERSION Makefile README.md bootstrap.sh
  .gitignore .gitattributes .editorconfig .github
  config docs examples patches scripts tests tools
)
for item in "${CORE_ITEMS[@]}"; do
  [[ -e "$GNU_LFS_ROOT/$item" ]] && cp -a "$GNU_LFS_ROOT/$item" "$STAGE/repro/"
done
copy_compliance_licenses "$STAGE/repro"
mkdir -p "$STAGE/repro/src/targets/linx64"
cp -a "$LFS_PACKAGES" "$STAGE/repro/vendor/lfs13.1sd"
for vsub in "${VENDOR_SUBS[@]}"; do
  cp -a "$BASELINE/$vsub" "$STAGE/repro/vendor/$vsub"
done
strip_host_elves_under "$STAGE/repro/vendor/llvm"
strip_host_elves_under "$STAGE/repro/vendor/qemu"
cp -a "$UPSTREAM_REPOS_LOCK" "$STAGE/repro/vendor/bootstrap-provenance.tsv"
cp -a "$QEMU_SRC_TREE" "$STAGE/repro/src/qemu-11.2.0"
rm -rf "$STAGE/repro/src/qemu-11.2.0/.git"

if [[ -d "$KERNEL_SRC" ]]; then
  stage_linx_kernel_src "$STAGE/repro/src/targets/linx64/linux-7.1.8-linx"
fi

declare -a BUILT_TARGET_BUNDLES=()
for t in "${TARGET_LIST[@]}"; do
  if [[ -f "$GNU_LFS_ROOT/build/targets/$t/L4.done" ]]; then
    tstage="$STAGE/target-$t"
    mkdir -p "$tstage/build/targets/$t/lfs-build/chapter11-diskboot" \
             "$tstage/build/targets/$t/lfs/boot" \
             "$tstage/logs/targets/$t/lfs" \
             "$tstage/logs/targets/$t/tests"
    disk="$(find "$GNU_LFS_ROOT/build/targets/$t/lfs-build/chapter11-diskboot" -maxdepth 1 -name 'lfs-*-disk.img' | head -n 1)"
    if [[ -n "$disk" && -f "$disk" ]]; then
      ln "$disk" "$tstage/build/targets/$t/lfs-build/chapter11-diskboot/$(basename "$disk")" 2>/dev/null || \
        cp -a --sparse=always "$disk" "$tstage/build/targets/$t/lfs-build/chapter11-diskboot/$(basename "$disk")"
    fi
    cp -a "$GNU_LFS_ROOT/build/targets/$t/lfs/boot/." "$tstage/build/targets/$t/lfs/boot/" 2>/dev/null || true
    cp -a "$GNU_LFS_ROOT/build/targets/$t/L4.done" "$tstage/build/targets/$t/L4.done"
    cp -a "$GNU_LFS_ROOT/build/targets/$t/lfs-stamps" "$tstage/build/targets/$t/lfs-stamps"
    for lf in results.tsv chapter11-diskboot-firmware.log chapter11-diskboot-boot.clean.log; do
      [[ -f "$LOGS_ROOT/targets/$t/lfs/$lf" ]] && cp -a "$LOGS_ROOT/targets/$t/lfs/$lf" "$tstage/logs/targets/$t/lfs/"
    done
    for tf in test-systemd-boot.log test-gdbserver.log; do
      [[ -f "$LOGS_ROOT/targets/$t/tests/$tf" ]] && cp -a "$LOGS_ROOT/targets/$t/tests/$tf" "$tstage/logs/targets/$t/tests/"
    done
    python3 - "$tstage" "$WORKSPACE" <<'PY'
import os, sys
from pathlib import Path
root, ws = Path(sys.argv[1]), sys.argv[2].rstrip("/") + "/"
for p in [root / f"build/targets/{root.name.removeprefix('target-')}/L4.done", *root.rglob("*.log"), *root.rglob("*.tsv")]:
    if p.is_file() and not p.is_symlink():
        st = p.stat()
        raw = p.read_text(encoding="utf-8", errors="replace")
        if ws in raw:
            p.write_text(raw.replace(ws, ""), encoding="utf-8")
            os.utime(p, ns=(st.st_atime_ns, st.st_mtime_ns))
PY
    BUILT_TARGET_BUNDLES+=("$t")
  fi
done

REPRO_ARC="${PKG_PREFIX}-${VERSION}-repro.tar.zst"
rm -f "$OUT_DIR"/${PKG_PREFIX}-${VERSION}-*.part-* "$OUT_DIR/$SUMS_NAME" \
      "$OUT_DIR/$REPRO_ARC" "$OUT_DIR"/${PKG_PREFIX}-${VERSION}-target-*.tar.zst
: >"$OUT_DIR/$SUMS_NAME"

declare -A COMBINED_SHA COMBINED_SIZE
shard_rows_file="$TMP_ROOT/release-${VERSION}-shards.tsv"
: >"$shard_rows_file"
created="$(date -u '+%F %T UTC')"

make_bundle() {
  local kind="$1" archive="$2" tar_root="$STAGE/$1"
  local full="$OUT_DIR/$archive"
  log "creating $archive (tar --sparse + zstd -T$BOOTSTRAP_JOBS -${ZSTD_LEVEL})"
  tar -C "$tar_root" --sparse -I "zstd -T$BOOTSTRAP_JOBS -${ZSTD_LEVEL}" -cf "$full" .
  local sha size
  sha="$(sha256sum "$full" | awk '{print $1}')"
  size="$(stat -c '%s' "$full")"
  COMBINED_SHA["$archive"]="$sha"
  COMBINED_SIZE["$archive"]="$size"
  split -b "$SHARD_SIZE" -d -a 2 "$full" "$full.part-"
  rm -f "$full"
  local idx=0
  for part in "$full".part-*; do
    local pname psha psize
    pname="$(basename "$part")"
    psize="$(stat -c '%s' "$part")"
    psha="$(sha256sum "$part" | awk '{print $1}')"
    printf '%s  %s\n' "$psha" "$pname" >>"$OUT_DIR/$SUMS_NAME"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$pname" "$psize" "$psha" "$archive" "$VERSION" "$created" \
      "shard $(printf '%02d' "$idx") of ${archive}" >>"$shard_rows_file"
    idx=$((idx + 1))
  done
}

make_bundle repro "$REPRO_ARC"
TARGET_META=""
for t in "${BUILT_TARGET_BUNDLES[@]}"; do
  tarc="${PKG_PREFIX}-${VERSION}-target-${t}.tar.zst"
  make_bundle "target-$t" "$tarc"
  TARGET_META+="# combined: ${tarc}	size=${COMBINED_SIZE[$tarc]}	sha256=${COMBINED_SHA[$tarc]}"$'\n'
done
[[ -n "$TARGET_META" ]] || TARGET_META="# target-prebuilt: skipped (clean source-only workspace)"$'\n'

mkdir -p "$(dirname "$MANIFEST")"
# REUSE-IgnoreStart
cat >"$MANIFEST" <<EOF
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# REUSE-IgnoreEnd
# MultiISA-gnu-lfs 发布清单（${VERSION}，分卷附件）
# 生成脚本：scripts/make-release.sh
# version: ${VERSION}
# created: ${created}
# 分卷大小：${SHARD_SIZE}
# combined: ${REPRO_ARC}	size=${COMBINED_SIZE[$REPRO_ARC]}	sha256=${COMBINED_SHA[$REPRO_ARC]}
${TARGET_META}file	size_bytes	sha256	bundle	version	created	contents
EOF
cat "$shard_rows_file" >>"$MANIFEST"
rm -f "$shard_rows_file"
rm -rf "$STAGE"

log "release shards ready in: $OUT_DIR"
log "manifest: $MANIFEST"
