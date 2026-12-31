#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 固件启动探针：riscv64 的 OpenSBI / 固件启动差异。
#
# 对比四种目标在 QEMU 下的启动链：
#   x86_64  : -kernel bzImage/ELF，QEMU 直接按 x86 启动协议进入内核（无固件层）
#   aarch64 : -kernel Image/ELF，QEMU virt 直接把 CPU 交给内核（EL1）；UEFI 可选
#   riscv64 : -kernel Image 需要经过 M 模式 OpenSBI 固件（SBI 调用），
#             QEMU virt 的 -bios default 即内置 opensbi-riscv64-generic-fw_dynamic.bin；
#             -bios none 时没有 SBI，Linux 无法启动
#   linx64  : 本项目 patched QEMU virt 直接加载 ELF（-bios none，无固件）
#
# 本探针验证固件层差异（OpenSBI 横幅 / -bios none 无横幅），并检查工作区内核
# 源码树是否具备构建 riscv64 Image 所需的 arch/riscv 文件（当前 Linx 裁剪树缺
# arch/riscv/kernel/vdso/vdso.lds.S 等，完整内核 Image 启动使用官方 linux-7.1.8 纯源码包编译）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export LFS_TARGET_NAME="${LFS_TARGET_NAME:-riscv64}"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

QEMU="$QEMU_SYSTEM"
require_exec "$QEMU"
[[ "$TARGET_NAME" == riscv64 ]] || die "this probe is for riscv64 (got $TARGET_NAME)"
qemu_test_lock

LOG_DIR="$LOGS_ROOT/targets/riscv64"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/opensbi-probe.log"
: >"$LOG"

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*" | tee -a "$LOG"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*" | tee -a "$LOG"; FAIL=$((FAIL + 1)); }
info(){ printf '  INFO %s\n' "$*" | tee -a "$LOG"; }

log "riscv64 OpenSBI/firmware probe (qemu=$QEMU)" | tee -a "$LOG"

# 1. QEMU 内置 OpenSBI 固件（-bios default）
opensbi_bin="$(ls $FIRMWARE_DIR/opensbi-riscv64-generic-fw_dynamic.bin 2>/dev/null || true)"
if [[ -n "$opensbi_bin" ]]; then
  ok "QEMU OpenSBI firmware present: $opensbi_bin -> $(readlink -f "$opensbi_bin")"
else
  bad "missing pure-source OpenSBI firmware: $FIRMWARE_DIR/opensbi-riscv64-generic-fw_dynamic.bin"
fi

bios_out="$(timeout --foreground 3s "$QEMU" -machine virt -bios default -m 128M \
  -display none -monitor none -serial stdio </dev/null 2>&1 || true)"
printf '%s\n' "$bios_out" | head -12 >>"$LOG"
if printf '%s\n' "$bios_out" | grep -q 'OpenSBI v'; then
  ok "riscv64 virt -bios default -> $(printf '%s\n' "$bios_out" | grep -m1 'OpenSBI v') banner (M-mode firmware runs before kernel)"
else
  bad "riscv64 virt -bios default: no OpenSBI banner"
fi

# 2. -bios none：无固件层，无 OpenSBI 横幅
none_out="$(timeout --foreground 2s "$QEMU" -machine virt -bios none -m 128M \
  -display none -monitor none -serial stdio </dev/null 2>&1 || true)"
if printf '%s\n' "$none_out" | grep -q 'OpenSBI v'; then
  bad "riscv64 virt -bios none: unexpected OpenSBI banner"
else
  ok "riscv64 virt -bios none -> no OpenSBI banner (no M-mode firmware; Linux needs SBI)"
fi

# 3. 内核源码树检查（工作区树为 Linx 裁剪版）
KR="${KERNEL_ROOT:-$TARGET_KERNEL_ROOT}"
require_dir "$KR"
missing=()
for f in arch/riscv/kernel/vdso/vdso.lds.S arch/riscv/kernel/vdso/vdso.S \
         arch/riscv/kernel/vdso/rt_sigreturn.S; do
  [[ -e "$KR/$f" ]] || missing+=("$f")
done
if (( ${#missing[@]} == 0 )); then
  ok "kernel tree has arch/riscv vdso sources (Image build possible)"
else
  info "kernel tree $KR is Linx-trimmed; missing ${#missing[@]} arch/riscv file(s): ${missing[*]}"
  info "-> building a riscv64 Image for an OpenSBI boot smoke needs a full kernel source (via official linux-7.1.8 source tarball)"
fi

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL" | tee -a "$LOG"
(( FAIL == 0 ))
