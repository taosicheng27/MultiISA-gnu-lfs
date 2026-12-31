#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 清理目标构建中间产物，保留运行/测试/证据所需的精简产物。
#
# 保留：
#   build/targets/<t>/lfs/                        目标 sysroot/工具链/内核
#   build/targets/<t>/lfs-stamps/                 31 阶段 stamp
#   build/targets/<t>/L4.done                     L4 证据
#   build/targets/<t>/lfs-build/chapter10-image/lfs-*.img
#   build/targets/<t>/lfs-build/chapter11-diskboot/lfs-*-disk.img
#   build/targets/<t>/lfs-build/chapter11-diskboot/rootfs-disk.img
#   build/targets/linx64/lfs-build/chapter11-diskboot/vmlinux-7.1.8-linx（L4 内核副本）
#   linx64: host/{qemu-static,qemu-system-gtk,host-tools} + host/gcc-linx/gcc/cc1
#   其它目标: host/{host-tools,qemu-static,grub-efi}
# 清理：
#   lfs-build 其余中间树、build/targets/<t>/src 解压缓存、host 其余构建树。
#
# 用法：clean-target.sh <target|all>
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

TARGET_ARG="${1:-}"
[[ -n "$TARGET_ARG" ]] || die "usage: clean-target.sh <target|all>"
if [[ "$TARGET_ARG" == "all" ]]; then
  mapfile -t TARGETS < <(ls -d "$ROOT"/config/targets/*/ | xargs -r -n1 basename | sort)
else
  [[ -f "$ROOT/config/targets/$TARGET_ARG/target.env" ]] ||
    die "unknown target: $TARGET_ARG"
  TARGETS=("$TARGET_ARG")
fi

clean_one() {
  local t="$1"
  local build="$ROOT/build/targets/$t"
  local lb="$build/lfs-build"
  local src_cache="$build/src"
  local host="$build/host"
  [[ -d "$build" ]] || { log "skip $t: missing $build"; return 0; }
  local before after
  before="$(du -sh "$build" 2>/dev/null | awk '{print $1}')"
  log "[$t] before: $before"

  # 1. lfs-build：只保留根镜像、L4 根盘与 rootfs 副本。
  if [[ -d "$lb" ]]; then
    while IFS= read -r -d '' e; do
      local name
      name="$(basename "$e")"
      case "$name" in
        chapter10-image)
          for sub in "$e"/*; do
            [[ -e "$sub" || -L "$sub" ]] || continue
            [[ -f "$sub" && "$(basename "$sub")" == lfs-*.img ]] || rm -rf "$sub"
          done
          ;;
        chapter11-diskboot)
          for sub in "$e"/*; do
            [[ -e "$sub" || -L "$sub" ]] || continue
            local b
            b="$(basename "$sub")"
            case "$b" in
              lfs-*-disk.img|rootfs-disk.img|vmlinux-*|BOOT*.EFI) ;;
              *) rm -rf "$sub" ;;
            esac
          done
          ;;
        *)
          rm -rf "$e"
          ;;
      esac
    done < <(find "$lb" -mindepth 1 -maxdepth 1 -print0)
  fi

  # 2. LFS 阶段解压源码缓存。
  if [[ -d "$src_cache" ]]; then
    rm -rf "$src_cache"
    mkdir -p "$src_cache"
  fi

  # 3. host 构建树：保留测试/运行所需二进制，清理其余中间树。
  if [[ -d "$host" ]]; then
    if [[ "$t" == linx64 ]]; then
      local keep=(qemu-static qemu-system-gtk host-tools gcc-linx)
      if [[ -f "$host/gcc-linx/gcc/cc1" ]]; then
        local cc1_tmp="$TMP_ROOT/clean-target-cc1.$$"
        mv "$host/gcc-linx/gcc/cc1" "$cc1_tmp"
        rm -rf "$host/gcc-linx"
        mkdir -p "$host/gcc-linx/gcc"
        mv "$cc1_tmp" "$host/gcc-linx/gcc/cc1"
      else
        rm -rf "$host/gcc-linx"
      fi
      for e in "$host"/*; do
        [[ -e "$e" || -L "$e" ]] || continue
        local name
        name="$(basename "$e")"
        local k found=0
        for k in "${keep[@]}"; do
          [[ "$name" == "$k" ]] && found=1 && break
        done
        (( found )) || rm -rf "$e"
      done
    else
      for e in "$host"/*; do
        [[ -e "$e" || -L "$e" ]] || continue
        case "$(basename "$e")" in
          host-tools|qemu-static|grub-efi) ;;
          *) rm -rf "$e" ;;
        esac
      done
    fi
  fi

  after="$(du -sh "$build" 2>/dev/null | awk '{print $1}')"
  log "[$t] after:  $after"
}

for t in "${TARGETS[@]}"; do
  clean_one "$t"
done
log "clean-target done: ${TARGETS[*]}"
