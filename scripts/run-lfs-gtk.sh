#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 手动启动 Linx LFS 成果系统（QEMU 窗口模式）
#
# 说明：当前 LinxISA 版 QEMU（qemu-system-linx64）没有 VGA/SVGA 设备，
# 内核也未启用 VT/FB/DRM；窗口内显示的是 QEMU GTK 的 serial0 文本控制台
# （vc:100Cx40C）。登录账号：root，密码：linx。
#
# 用法：
#   bash scripts/run-lfs-gtk.sh [--no-snapshot]
#   DISPLAY=:0 bash scripts/run-lfs-gtk.sh
#
# 默认 snapshot=on：运行期间不写回 images/lfs-linx.img。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"
QEMU="${QEMU:-$TARGET_HOST_BUILD_ROOT/qemu-system-gtk/qemu-system-linx64}"
KERNEL="${KERNEL:-$LFS/$TARGET_KERNEL_BOOT_IMAGE}"
IMAGE="${IMAGE:-$LFS_BUILD/chapter10-image/lfs-linx.img}"
SNAPSHOT="${SNAPSHOT:-on}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-snapshot) SNAPSHOT=off; shift ;;
    --snapshot) SNAPSHOT=on; shift ;;
    -h|--help)
      sed -n '1,20p' "$0"
      exit 0
      ;;
    *) echo "ERROR: 未知参数: $1" >&2; exit 2 ;;
  esac
done

[[ -x "$QEMU" ]] || { echo "ERROR: QEMU 不存在: $QEMU" >&2; exit 1; }
[[ -f "$KERNEL" ]] || { echo "ERROR: 内核不存在: $KERNEL" >&2; exit 1; }
[[ -f "$IMAGE" ]] || { echo "ERROR: 镜像不存在: $IMAGE (先运行 chapter10-image)" >&2; exit 1; }
[[ -n "${DISPLAY:-}" ]] || { echo "ERROR: 未设置 DISPLAY（需要 X11 图形桌面）" >&2; exit 1; }

export DISPLAY
export GDK_BACKEND="${GDK_BACKEND:-x11}"

DRIVE="if=none,id=vd0,file=${IMAGE},format=raw"
if [[ "$SNAPSHOT" == on ]]; then
  DRIVE+=",snapshot=on"
fi

echo "启动 Linx LFS GTK 窗口：$QEMU"
echo "窗口模式：GTK + serial0 文本控制台（100x40）；登录：root / linx；snapshot=${SNAPSHOT}"
echo "提示：当前 Linx QEMU 无 VGA/SVGA 设备，使用串口文本控制台；Ctrl+C 结束 QEMU。"

exec "$QEMU" \
  -machine virt -m 512M -smp 1 \
  -kernel "$KERNEL" \
  -drive "$DRIVE" \
  -device virtio-blk-device,drive=vd0 \
  -netdev user,id=n0 \
  -device virtio-net-device,netdev=n0 \
  -display gtk \
  -serial vc:100Cx40C \
  -bios none \
  -append 'lpj=1000000 loglevel=4 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/sbin/init'
