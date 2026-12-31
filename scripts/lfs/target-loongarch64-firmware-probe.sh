#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 固件启动探针：loongarch64 的 QEMU 固件/启动差异。
#
# 四种目标在 QEMU 下的启动链对比：
#   x86_64      : -kernel bzImage/ELF，QEMU 按 x86 启动协议直启（无固件层）
#   aarch64     : -kernel Image/ELF，QEMU virt 直接把 CPU 交给内核（EL1）；UEFI 可选
#   riscv64     : -kernel Image 需经 M 模式 OpenSBI 固件（SBI）；-bios default 内置
#   loongarch64 : QEMU virt 没有内置默认固件（-bios default 报 "Could not find
#                 ROM image 'default'"）；两种启动方式：
#                   (a) 无 -bios：-kernel 直接装载 Linux LoongArch Image
#                       （64 字节 MZ/PE 头 + linux_pe_magic，可 EFI zboot 压缩），
#                       无 SBI 类固件层；
#                   (b) -bios <EDK2 UEFI>：工作区纯源码固件 vendor/firmware/
#                       edk2-loongarch64-code.fd，QEMU 通过 fw_cfg 把 kernel/cmdline/initrd 交给
#                       固件，由 EFI stub 启动内核。
#   linx64      : patched QEMU virt 直接加载 ELF（-bios none）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export LFS_TARGET_NAME="${LFS_TARGET_NAME:-loongarch64}"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

QEMU="$QEMU_SYSTEM"
require_exec "$QEMU"
[[ "$TARGET_NAME" == loongarch64 ]] || die "this probe is for loongarch64 (got $TARGET_NAME)"
qemu_test_lock

LOG_DIR="$LOGS_ROOT/targets/loongarch64"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/firmware-probe.log"
: >"$LOG"

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*" | tee -a "$LOG"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*" | tee -a "$LOG"; FAIL=$((FAIL + 1)); }
info(){ printf '  INFO %s\n' "$*" | tee -a "$LOG"; }

log "loongarch64 firmware/boot probe (qemu=$QEMU)" | tee -a "$LOG"

# 1. 无内置默认固件（与 riscv64 的 -bios default=OpenSBI 不同）
def_out="$(timeout --foreground 3s "$QEMU" -machine virt -bios default -m 128M \
  -display none -monitor none -serial stdio </dev/null 2>&1 || true)"
printf '%s\n' "$def_out" | head -4 >>"$LOG"
if printf '%s\n' "$def_out" | grep -q "Could not find ROM image 'default'"; then
  ok "loongarch virt -bios default -> no built-in firmware (unlike riscv64 OpenSBI)"
else
  bad "loongarch virt -bios default: unexpected output: $(printf '%s\n' "$def_out" | head -1)"
fi

# 2. 工作区纯源码 EDK2 LoongArch UEFI 固件（vendor/firmware/edk2-loongarch64-code.fd）
EFI_CODE="$FIRMWARE_DIR/edk2-loongarch64-code.fd"
EFI_VARS="$FIRMWARE_DIR/edk2-loongarch64-vars.fd"
if [[ -f "$EFI_CODE" ]]; then
  ok "pure-source EDK2 LoongArch UEFI firmware present: $EFI_CODE ($(stat -c '%s' "$EFI_CODE") bytes)"
  [[ -f "$EFI_VARS" ]] && ok "pure-source EDK2 vars template present: $EFI_VARS"
  efi_out="$(timeout --foreground 3s "$QEMU" -machine virt -bios "$EFI_CODE" -m 128M \
    -display none -monitor none -serial stdio </dev/null 2>&1 || true)"
  printf '%s\n' "$efi_out" | head -8 >>"$LOG"
  if printf '%s\n' "$efi_out" | grep -qE 'PROGRESS CODE|InitializeExceptions|UEFI|EDK|BdsDxe'; then
    ok "loongarch virt -bios edk2-loongarch64-code.fd -> pure-source EDK2 UEFI firmware runs"
  else
    bad "loongarch virt -bios edk2-loongarch64-code.fd: no EDK2/UEFI output"
  fi
else
  info "pure-source EDK2 LoongArch firmware not yet built at $EFI_CODE"
fi

# 3. -kernel 直启要求 LoongArch Linux Image（MZ/PE 头）；非 Image 文件被拒绝
notimg="$TMP_ROOT/loongarch-notimage.$$.bin"
printf 'not a kernel image\n' >"$notimg"
k_out="$(timeout --foreground 3s "$QEMU" -machine virt -m 128M -kernel "$notimg" \
  -display none -monitor none -serial stdio </dev/null 2>&1 || true)"
rm -f "$notimg"
printf '%s\n' "$k_out" | head -4 >>"$LOG"
if printf '%s\n' "$k_out" | grep -qE 'could not load kernel|Failed to load'; then
  ok "loongarch virt -kernel <non-image> rejected (direct boot expects LoongArch Linux Image: MZ/PE header + linux_pe_magic)"
else
  info "loongarch virt -kernel <non-image>: $(printf '%s\n' "$k_out" | head -1)"
fi

# 4. 内核源码树检查（工作区树为 Linx 裁剪版）
KR="${KERNEL_ROOT:-$TARGET_KERNEL_ROOT}"
require_dir "$KR"
missing=()
for f in arch/loongarch/kernel/head.S arch/loongarch/kernel/vmlinux.lds.S \
         arch/loongarch/kernel/vdso/vdso.lds.S; do
  [[ -e "$KR/$f" ]] || missing+=("$f")
done
if (( ${#missing[@]} == 0 )); then
  ok "kernel tree has loongarch Image sources (Image build possible)"
else
  info "kernel tree $KR is Linx-trimmed; missing ${#missing[@]} arch/loongarch file(s): ${missing[*]}"
  info "-> building a loongarch64 Image for a -kernel/EDK2 boot smoke needs a full kernel source (via official linux-7.1.8 source tarball)"
fi

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL" | tee -a "$LOG"
(( FAIL == 0 ))
