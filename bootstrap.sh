#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# MultiISA-gnu-lfs 五指令集 GNU 工具链与 LFS 基础构建依赖双模式引导入口（V1.2.0）。
#
# 支持两种指定入口模式：
#   1. --from-source   从 6 个官方锁定上游仓库（config/upstream-repos.tsv，含 LLVM/musl/dtc/
#                      SeaBIOS/OpenSBI 1.8.1/EDK2）与 76 个官方纯源码包（config/external-sources.tsv，
#                      含五架构统一 Linux 7.1.8 与统一 QEMU 11.2.0）全量从源码编译构建依赖与虚拟固件
#                      （100% 零预编译二进制）
#   2. --from-release  从 config/versions.env 配置的 GitHub Release 基地址下载 5 个模块化路径中性
#                      依赖归档包与 SHA256SUMS，逐包校验 SHA-256 后解压至 vendor/ 与 src/
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

usage() {
  cat <<'EOF'
MultiISA-gnu-lfs Dependency Bootstrap (V1.2.0)

Usage:
  ./bootstrap.sh --from-source [--force]
  ./bootstrap.sh --from-release

Entry Modes (select exactly one):
  1) --from-source    Fetch 6 pinned official upstream repositories & commits
                      (config/upstream-repos.tsv) and 76 official source tarballs
                      (config/external-sources.tsv, incl. unified Linux 7.1.8 &
                      QEMU 11.2.0), compiling all 5-ISA baseline dependencies
                      (LLVM, 10x QEMU 11.2.0, SeaBIOS, OpenSBI 1.8.1, EDK2,
                      Linx 7.1.8 kernel/musl) purely from source into vendor/ and src/.
  2) --from-release   Download the 5 modular prebuilt dependency archives and
                      SHA256SUMS from RELEASE_DEPS_BASE_URL in config/versions.env
                      and verify SHA-256 before unpacking into vendor/ and src/.

Options:
  --force             Force clean re-fetching and rebuilding in --from-source mode
  -h, --help          Show this help message
EOF
}

MODE=""
FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --from-source)
      [[ -z "$MODE" ]] || die "cannot specify both --from-source and --from-release"
      MODE="source"
      shift
      ;;
    --from-release)
      [[ -z "$MODE" ]] || die "cannot specify both --from-source and --from-release"
      MODE="release"
      shift
      ;;
    --force)
      FORCE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      die "unknown argument: $1"
      ;;
  esac
done

[[ -n "$MODE" ]] || { usage >&2; exit 2; }

FORCE_ARGS=()
(( FORCE )) && FORCE_ARGS+=(--force)

if [[ "$MODE" == "source" ]]; then
  log "== MultiISA-gnu-lfs Bootstrap Mode 1: Building all 5-ISA dependencies from pinned upstream sources =="
  bash "$ROOT/scripts/bootstrap/00-fetch-sources.sh" "${FORCE_ARGS[@]}"
  bash "$ROOT/scripts/bootstrap/10-build-isa-json.sh"
  bash "$ROOT/scripts/bootstrap/20-build-llvm.sh" "${FORCE_ARGS[@]}"
  bash "$ROOT/scripts/bootstrap/30-build-kernel-uapi.sh"
  bash "$ROOT/scripts/bootstrap/31-build-kernel-baseline.sh" "${FORCE_ARGS[@]}"
  bash "$ROOT/scripts/bootstrap/40-build-musl.sh" "${FORCE_ARGS[@]}"
  bash "$ROOT/scripts/bootstrap/50-build-hello.sh"
  bash "$ROOT/scripts/bootstrap/51-build-initramfs.sh"
  bash "$ROOT/scripts/bootstrap/60-build-qemu.sh" "${FORCE_ARGS[@]}"
  bash "$ROOT/scripts/bootstrap/65-build-firmware.sh" "${FORCE_ARGS[@]}"
  bash "$ROOT/scripts/bootstrap/32-build-kernel-lfs.sh" "${FORCE_ARGS[@]}"
  cp -a "$UPSTREAM_REPOS_LOCK" "$BASELINE/bootstrap-provenance.tsv"
else
  log "== MultiISA-gnu-lfs Bootstrap Mode 2: Downloading 5 modular prebuilt archives from Release =="
  if [[ -z "${RELEASE_DEPS_BASE_URL:-}" || "$RELEASE_DEPS_BASE_URL" == *"PLACEHOLDER"* ]] || \
     [[ -z "${RELEASE_DEPS_SUMS_SHA256:-}" || "$RELEASE_DEPS_SUMS_SHA256" == *"PLACEHOLDER"* ]]; then
    die "RELEASE_DEPS_BASE_URL / RELEASE_DEPS_SUMS_SHA256 in config/versions.env is not populated yet ($RELEASE_DEPS_BASE_URL); populate the GitHub Release URL & SHA256SUMS digest after running 'make release-deps', or run './bootstrap.sh --from-source'"
  fi
  [[ "$RELEASE_DEPS_SUMS_SHA256" =~ ^[0-9a-f]{64}$ ]] || \
    die "invalid RELEASE_DEPS_SUMS_SHA256 in config/versions.env: $RELEASE_DEPS_SUMS_SHA256"

  VER="$(tr -d '[:space:]' <"$ROOT/VERSION")"
  PKG_PFX="${RELEASE_PKG_PREFIX:-multiisa-gnu-lfs}"
  BASE_URL="${RELEASE_DEPS_BASE_URL%/}"
  SUMS_NAME="${PKG_PFX}-${VER}-deps.SHA256SUMS"
  EXPECTED_ARCS=(
    "${PKG_PFX}-${VER}-deps-host-tools.tar.zst"
    "${PKG_PFX}-${VER}-deps-sys-firmware.tar.zst"
    "${PKG_PFX}-${VER}-deps-lfs-toolchain.tar.zst"
    "${PKG_PFX}-${VER}-deps-lfs-kernel-boot.tar.zst"
    "${PKG_PFX}-${VER}-deps-lfs-system.tar.zst"
  )

  DL_DIR="$(mktemp -d "$TMP_ROOT/multiisa-release-dl.XXXXXX")"
  trap 'rm -rf "$DL_DIR"' EXIT

  log "downloading $BASE_URL/$SUMS_NAME"
  curl -fL --retry 5 --connect-timeout 20 -o "$DL_DIR/$SUMS_NAME" "$BASE_URL/$SUMS_NAME"
  actual_sums_sha="$(sha256sum "$DL_DIR/$SUMS_NAME" | awk '{print $1}')"
  [[ "$actual_sums_sha" == "$RELEASE_DEPS_SUMS_SHA256" ]] || \
    die "SHA-256 mismatch for $SUMS_NAME: actual=$actual_sums_sha expected=$RELEASE_DEPS_SUMS_SHA256"
  log "verified $SUMS_NAME ($actual_sums_sha)"

  for arc in "${EXPECTED_ARCS[@]}"; do
    grep -qE "^[0-9a-f]{64}  ${arc}$" "$DL_DIR/$SUMS_NAME" || \
      die "$SUMS_NAME missing expected entry: $arc"
    log "downloading $BASE_URL/$arc"
    curl -fL --retry 5 --connect-timeout 20 -o "$DL_DIR/$arc" "$BASE_URL/$arc"
  done

  (cd "$DL_DIR" && sha256sum -c "$SUMS_NAME") || die "SHA-256 verification failed for release archives"
  log "all 5 modular release archives verified by SHA-256"

  rm -rf "$ROOT/vendor/llvm" "$ROOT/vendor/qemu" "$ROOT/vendor/kernel" \
         "$ROOT/vendor/musl" "$ROOT/vendor/isa" "$ROOT/vendor/hello" \
         "$ROOT/vendor/firmware" "$ROOT/vendor/lfs13.1sd" "$ROOT/vendor/LICENSES" \
         "$ROOT/vendor/bootstrap-provenance.tsv" \
         "$ROOT/src/qemu-11.2.0" \
         "$ROOT/src/targets/linx64/qemu-linx" \
         "$ROOT/src/targets/linx64/linux-7.1.8-linx"
  mkdir -p "$ROOT/vendor" "$ROOT/src/targets/linx64"
  for arc in "${EXPECTED_ARCS[@]}"; do
    log "extracting $arc"
    tar -C "$ROOT" -I zstd -xf "$DL_DIR/$arc"
  done

  rm -rf "$DL_DIR"
  trap - EXIT
fi

# 同步 build/host/qemu-11.2.0 规范目录与纯源码固件 bundle
source "$ROOT/scripts/00-env.sh"

log "== Verifying bootstrapped assets and PTO ISA note identity =="
bash "$ROOT/scripts/check-assets.sh"
python3 "$ROOT/scripts/check-note-identity.py"
log "== MultiISA-gnu-lfs bootstrap ($MODE) completed successfully =="
