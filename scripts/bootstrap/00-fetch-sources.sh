#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：从 6 个官方公开仓库检出并校验锁定 40 位 Commit 的上游源码（LLVM / musl / dtc /
#          SeaBIOS / OpenSBI 1.8.1 / EDK2），按 config/external-sources.tsv 下载校验全部 76 个
#          官方纯源码包（含五架构统一 linux-7.1.8.tar.xz 与统一 qemu-11.2.0.tar.xz），剔除全部
#          异构预编译二进制后准备可写源码树 src/qemu-11.2.0、src/targets/linx64/linux-7.1.8-linx
#          与 src/firmware/{seabios,opensbi,edk2}。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

export GIT_TERMINAL_PROMPT=0

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) echo "usage: 00-fetch-sources.sh [--force]"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

log "== [00] Checking host prerequisites =="
for cmd in git cmake ninja python3 cc c++ make pkg-config bison flex bc cpio tar patch zstd bzip2 xz gzip curl sha256sum md5sum nasm iasl; do
  command -v "$cmd" >/dev/null 2>&1 || die "missing host tool: $cmd"
done
for pkg in glib-2.0 gmodule-no-export-2.0 pixman-1; do
  pkg-config --exists "$pkg" || die "missing development package for pkg-config: $pkg"
done
if ! printf '#include <zlib.h>\nint main(void){return zlibVersion()==0;}\n' | cc -x c - -o /dev/null -lz >/dev/null 2>&1; then
  die "missing usable zlib development headers/library (-lz)"
fi

log "== [00] Verifying / fetching 76 official GNU/LFS/QEMU source tarballs ($LFS_PACKAGES) =="
mkdir -p "$LFS_PACKAGES"
require_file "$EXTERNAL_SOURCES"

pkg_count=0
while IFS=$'\t' read -r bver url sha rel purpose; do
  [[ -z "${bver//[[:space:]]/}" || "$bver" == "baseline" || "$bver" == "date" || "$bver" == \#* ]] && continue
  pkg_count=$((pkg_count + 1))
  if [[ ! -f "$WORKSPACE/$rel" ]]; then
    ALLOW_NETWORK=1 bash "$ROOT/scripts/fetch-external.sh" \
      --url "$url" --sha256 "$sha" --dest "$rel" --purpose "$purpose" --no-register
  else
    actual_sha="$(sha256sum "$WORKSPACE/$rel" | awk '{print $1}')"
    [[ "$actual_sha" == "$sha" ]] || die "SHA-256 mismatch for $rel: actual=$actual_sha expected=$sha"
  fi
done <"$EXTERNAL_SOURCES"

awk -F'\t' '!/^(#|baseline|date|[[:space:]]*$)/ {print $2}' "$EXTERNAL_SOURCES" >"$LFS_PACKAGES/wget-list"
cat >"$LFS_PACKAGES/check.sh" <<'EOF'
#!/usr/bin/env bash
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  base="$(basename "$line")"
  if [[ ! -s "$base" ]]; then
    echo "$base missing"
  fi
done < "wget-list"
EOF
chmod +x "$LFS_PACKAGES/check.sh"
(
  cd "$LFS_PACKAGES"
  md5sum ./*.tar.* | sed 's|  \./|  |' | LC_ALL=C sort -k2 >md5sums
  md5sum -c --quiet md5sums
) || die "LFS package pool md5sums check failed"
log "LFS package pool SHA-256 & MD5 verified ($pkg_count official source archives)"

if (( FORCE )) && [[ -d "$BOOT_REPO" ]]; then
  log "removing existing $BOOT_REPO (--force)"
  rm -rf "$BOOT_REPO"
fi
mkdir -p "$BOOT_REPO"

fetch_pinned_repo() {
  local comp_id="$1"
  local url sha rel dest actual
  url="$(upstream_lock_get "$comp_id" repo_url)"
  sha="$(upstream_lock_get "$comp_id" commit_sha)"
  rel="$(upstream_lock_get "$comp_id" rel_path)"
  dest="$BOOT_REPO/$rel"

  if [[ -d "$dest/.git" ]]; then
    actual="$(git -C "$dest" rev-parse HEAD 2>/dev/null || true)"
    if [[ "$actual" != "$sha" ]]; then
      warn "$comp_id at $actual != $sha; re-fetching"
      rm -rf "$dest"
    fi
  fi

  if [[ ! -d "$dest/.git" ]]; then
    # Reuse prebuilt vendor/llvm during incremental runs unless --force is set.
    if [[ "$comp_id" == "llvm-project" ]] && (( FORCE == 0 )) && [[ -x "$LLVM_BIN/clang" ]]; then
      log "== [00] Reusing existing $LLVM_BIN/clang (skipping llvm-project clone; pass --force to clone) =="
      return 0
    fi
    log "== [00] Fetching $comp_id ($url @ $sha) -> $rel =="
    rm -rf "$dest"
    mkdir -p "$dest"
    git init --quiet "$dest"
    git -C "$dest" remote add origin "$url"
    git_retry 8 "fetch $comp_id $sha" -- \
      git -C "$dest" fetch --depth=1 origin "$sha"
    git -C "$dest" checkout --detach FETCH_HEAD
  else
    git -C "$dest" checkout -- .
    if [[ "$comp_id" != "edk2" ]]; then
      git -C "$dest" clean -fdx
    fi
  fi

  actual="$(git -C "$dest" rev-parse HEAD)"
  [[ "$actual" == "$sha" ]] || die "$comp_id commit mismatch: actual=$actual expected=$sha"
  log "verified $comp_id @ $actual"
}

for cid in llvm-project musl dtc seabios opensbi edk2; do
  fetch_pinned_repo "$cid"
done

log "== [00] Preparing unified Linux 7.1.8 + LinxISA kernel-7.1.8 bootstrap tree =="
LINUX_TARBALL="$LFS_PACKAGES/linux-7.1.8.tar.xz"
require_file "$LINUX_TARBALL"
LINUX_BOOT_TREE="$BOOT_REPO/kernel/linux"
if (( FORCE )) || [[ ! -f "$LINUX_BOOT_TREE/.linx-kernel-patchset-7.1.8-linx.applied" ]]; then
  rm -rf "$LINUX_BOOT_TREE" "$BOOT_REPO/kernel/linux-7.1.8"
  mkdir -p "$BOOT_REPO/kernel"
  tar -xf "$LINUX_TARBALL" -C "$BOOT_REPO/kernel"
  [[ -d "$BOOT_REPO/kernel/linux-7.1.8" ]] || die "unexpected tarball layout: $LINUX_TARBALL"
  mv "$BOOT_REPO/kernel/linux-7.1.8" "$LINUX_BOOT_TREE"
  kernel_patches=()
  for kp in "$ROOT"/patches/targets/linx64/kernel-7.1.8/*.patch; do
    [[ -f "$kp" ]] && kernel_patches+=("$kp")
  done
  (( ${#kernel_patches[@]} > 0 )) || die "missing patches under patches/targets/linx64/kernel-7.1.8"
  apply_patch_series "linux-7.1.8-linx" "$LINUX_BOOT_TREE" "${kernel_patches[@]}"
  if [[ -d "$LINUX_BOOT_TREE/arch/linx" ]]; then
    find "$LINUX_BOOT_TREE/arch/linx" -type f \( -name '*.sh' -o -name '*.py' \) -exec chmod 0755 {} +
  fi
  if [[ -d "$LINUX_BOOT_TREE/tools/linxisa" ]]; then
    find "$LINUX_BOOT_TREE/tools/linxisa" -type f \( -name '*.sh' -o -name '*.py' \) -exec chmod 0755 {} +
  fi
  touch "$LINUX_BOOT_TREE/.linx-kernel-patchset-7.1.8-linx.applied"
else
  # Apply any newly added incremental kernel patches (e.g. 0005-linx-kconfig-debug.patch).
  kernel_patches=()
  for kp in "$ROOT"/patches/targets/linx64/kernel-7.1.8/*.patch; do
    [[ -f "$kp" ]] && kernel_patches+=("$kp")
  done
  apply_patch_series "linux-7.1.8-linx" "$LINUX_BOOT_TREE" "${kernel_patches[@]}"
  log "reusing patched Linux 7.1.8-linx bootstrap tree: $LINUX_BOOT_TREE"
fi

log "== [00] Verifying EDK2 required build submodules =="
EDK2_SUBMODULES=(
  BaseTools/Source/C/BrotliCompress/brotli
  MdeModulePkg/Library/BrotliCustomDecompressLib/brotli
  MdeModulePkg/Universal/RegularExpressionDxe/oniguruma
  CryptoPkg/Library/OpensslLib/openssl
  CryptoPkg/Library/MbedTlsLib/mbedtls
  ArmPkg/Library/ArmSoftFloatLib/berkeley-softfloat-3
  MdePkg/Library/MipiSysTLib/mipisyst
  SecurityPkg/DeviceSecurity/SpdmLib/libspdm
  MdePkg/Library/BaseFdtLib/libfdt
)
need_edk2_sub=0
for sm in "${EDK2_SUBMODULES[@]}"; do
  if [[ -z "$(ls -A "$BOOT_REPO/firmware/edk2/$sm" 2>/dev/null || true)" ]]; then
    need_edk2_sub=1
    break
  fi
done
if (( need_edk2_sub )); then
  git_retry 6 "init edk2 submodules" -- \
    git -C "$BOOT_REPO/firmware/edk2" submodule update --init --depth=1 -- "${EDK2_SUBMODULES[@]}"
else
  log "reusing verified EDK2 submodules in $BOOT_REPO/firmware/edk2"
fi

log "== [00] Preparing clean writable source trees in src/ =="
mkdir -p "$(dirname "$KERNEL_SRC")" "$FIRMWARE_SRC_ROOT"

rm -rf "$KERNEL_SRC"
mkdir -p "$KERNEL_SRC"
tar -C "$BOOT_REPO/kernel/linux" --exclude='.git' -cf - . | tar -C "$KERNEL_SRC" -xf -
log "staged clean Linx 7.1.8-linx kernel source tree: $KERNEL_SRC"

rm -rf "$QEMU_SRC" "$GNU_LFS/src/targets/linx64/qemu-linx"
ensure_qemu_11_2_0_source "$QEMU_SRC"
leftover_vdso="$(find "$QEMU_SRC/linux-user" -type f -name 'vdso*.so' 2>/dev/null | wc -l)"
leftover_rom="$(find "$QEMU_SRC/pc-bios" -maxdepth 2 -type f \( -name '*.bin' -o -name '*.rom' -o -name '*.img' -o -name '*.lid' -o -name '*.ndrv' -o -name '*.bz2' -o -name '*.dtb' -o -name 'openbios-*' -o -name 'palcode-*' -o -name 'u-boot*' \) 2>/dev/null | wc -l)"
(( leftover_vdso == 0 && leftover_rom == 0 )) || \
  die "foreign blobs remain in $QEMU_SRC (vdso=$leftover_vdso rom=$leftover_rom)"
log "staged blob-free patched QEMU 11.2.0 source tree: $QEMU_SRC"

for fw in seabios opensbi edk2; do
  rm -rf "$FIRMWARE_SRC_ROOT/$fw"
  mkdir -p "$FIRMWARE_SRC_ROOT/$fw"
  tar -C "$BOOT_REPO/firmware/$fw" --exclude='.git' -cf - . | tar -C "$FIRMWARE_SRC_ROOT/$fw" -xf -
  log "staged pure-source firmware tree: $FIRMWARE_SRC_ROOT/$fw"
done
