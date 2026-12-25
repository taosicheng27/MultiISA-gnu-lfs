#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 生成/校验 5×L0–L4 符合性矩阵（5 目标 × 5 能力等级）。
#
# 能力等级与证据（只读检查，不执行构建）：
#   L0 工具链        : chapter05 五个 stamp + ch05 smoke PASS
#                      （logs/targets/<t>/ch05-smoke.log，由 target-ch05-smoke.sh 写入）
#   L1 用户态/chroot : chapter06-gcc-pass2.done + chapter07-chroot.done
#   L2 系统启动      : chapter08-system.done + chapter10-kernel.done +
#                      chapter10-image.done + test-systemd-boot PASS
#   L3 目标自举开发  : L2 + test-gdbserver PASS + systemd-boot 中 guest native gcc PASS
#   L4 磁盘直启/真机 : chapter11-diskboot.done + build/targets/<t>/L4.done (result: PASS)
#
# 用法：
#   conformance-matrix.sh            打印矩阵
#   conformance-matrix.sh --write    同时写入 docs/conformance-matrix.md
#   conformance-matrix.sh --check    校验 target lock 的 conformance 声明不超过实际达成
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/00-env.sh"

WRITE=0
CHECK=0
for arg in "$@"; do
  case "$arg" in
    --write) WRITE=1 ;;
    --check) CHECK=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

rank_of() {
  case "$1" in
    L0) echo 0 ;; L1) echo 1 ;; L2) echo 2 ;; L3) echo 3 ;; L4) echo 4 ;;
    *) echo -1 ;;
  esac
}

mapfile -t TARGETS < <(ls -d "$ROOT"/config/targets/*/ 2>/dev/null | xargs -r -n1 basename | sort)

declare -A ACHIEVED CLAIMED
FAIL=0
ROWS=()

for t in "${TARGETS[@]}"; do
  stamps="$GNU_LFS/build/targets/$t/lfs-stamps"
  tlogs="$LOGS_ROOT/targets/$t/tests"
  smoke_log="$LOGS_ROOT/targets/$t/ch05-smoke.log"

  has_stamp() { [[ -f "$stamps/$1.done" ]]; }

  # L0
  l0=0
  ok5=1
  for s in chapter05-binutils-pass1 chapter05-gcc-pass1 chapter05-linux-headers \
           chapter05-glibc chapter05-libstdcxx; do
    has_stamp "$s" || ok5=0
  done
  if (( ok5 == 1 )) && [[ -f "$smoke_log" ]] &&
     grep -q "PASS: $t chapter05 static hello" "$smoke_log"; then
    l0=1
  fi

  # L1
  l1=0
  if (( l0 == 1 )) && has_stamp chapter06-gcc-pass2 && has_stamp chapter07-chroot; then
    l1=1
  fi

  # L2
  l2=0
  boot_log="$tlogs/test-systemd-boot.log"
  if (( l1 == 1 )) && has_stamp chapter08-system && has_stamp chapter10-kernel &&
     has_stamp chapter10-image && [[ -f "$boot_log" ]] &&
     grep -qE 'RESULT: [0-9]+ passed, 0 failed' "$boot_log"; then
    l2=1
  fi

  # L3
  l3=0
  gdb_log="$tlogs/test-gdbserver.log"
  if (( l2 == 1 )) && [[ -f "$gdb_log" ]] &&
     grep -qE 'RESULT: [0-9]+ passed, 0 failed' "$gdb_log" &&
     [[ -f "$boot_log" ]] &&
     grep -q 'PASS guest native gcc -static-pie compile/run' "$boot_log"; then
    l3=1
  fi

  # L4
  l4=0
  l4_evidence="$GNU_LFS/build/targets/$t/L4.done"
  if has_stamp chapter11-diskboot && [[ -f "$l4_evidence" ]] &&
     grep -q '^result: PASS' "$l4_evidence"; then
    l4=1
  fi

  achieved="-"
  (( l0 )) && achieved="L0"
  (( l1 )) && achieved="L1"
  (( l2 )) && achieved="L2"
  (( l3 )) && achieved="L3"
  (( l4 )) && achieved="L4"
  ACHIEVED[$t]="$achieved"

  claimed="$(sed -n 's/^[[:space:]]*conformance:[[:space:]]*"\(.*\)"/\1/p' \
    "$ROOT/config/targets/$t/components.lock" 2>/dev/null | head -1)"
  claimed="${claimed:-?}"
  CLAIMED[$t]="$claimed"

  mk() { (( $1 )) && echo "✓" || echo "✗"; }
  ROWS+=("$(printf '| %-12s | %s | %s | %s | %s | %s | %-4s | %-4s |' \
    "$t" "$(mk $l0)" "$(mk $l1)" "$(mk $l2)" "$(mk $l3)" "$(mk $l4)" "$achieved" "$claimed")")

  if (( CHECK )); then
    if (( $(rank_of "$claimed") > $(rank_of "$achieved") )); then
      printf 'FAIL: %s claimed %s but achieved %s\n' "$t" "$claimed" "$achieved" >&2
      FAIL=1
    fi
  fi
done

out="$(mktemp --tmpdir="$TMP_ROOT" conformance-matrix.XXXXXX)"
{
  printf '| target       | L0 | L1 | L2 | L3 | L4 | 达成 | 声明 |\n'
  printf '|--------------|----|----|----|----|----|------|------|\n'
  printf '%s\n' "${ROWS[@]}"
} >"$out"

cat "$out"

if (( WRITE )); then
  {
    # REUSE-IgnoreStart
    printf '<!-- SPDX-License-Identifier: BSD-3-Clause -->\n'
    printf '<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->\n'
    # REUSE-IgnoreEnd
    printf '# 多目标符合性矩阵（5 目标 × L0–L4）\n\n'
    printf '> 由 `scripts/conformance-matrix.sh --write` 生成（`make matrix`）；证据只读检查，不执行构建。\n'
    printf '> 生成时间：%s\n\n' "$(date '+%F %T')"
    cat "$out"
    cat <<'EOF'

## 等级定义与证据

| 等级 | 含义 | 证据 |
|---|---|---|
| L0 | 工具链 | `chapter05-{binutils-pass1,gcc-pass1,linux-headers,glibc,libstdcxx}.done` + `logs/targets/<t>/ch05-smoke.log` 含 `PASS: <t> chapter05 static hello` |
| L1 | 用户态 / chroot | `chapter06-gcc-pass2.done` + `chapter07-chroot.done` |
| L2 | 系统启动 | `chapter08-system.done` + `chapter10-kernel.done` + `chapter10-image.done` + `test-systemd-boot.log` 全通过 |
| L3 | 目标自举开发 | L2 + `test-gdbserver.log` 全通过 + `test-systemd-boot.log` 含 `PASS guest native gcc -static-pie compile/run` |
| L4 | 磁盘直启 / 真机 | `chapter11-diskboot.done` + `build/targets/<t>/L4.done`（`result: PASS`）：主流架构经 GPT p1 FAT32 ESP + GRUB standalone 加载 p2 ext4 根 `/boot` 内核（riscv64 为 OpenSBI+UEFI+GRUB）；linx64 经 QEMU virt 内置磁盘引导 ROM 从 MBR p1 ELF 内核 + p2 ext4 根启动 |

- 声明值来自 `config/targets/<t>/components.lock` 的 `conformance` 字段；
  `--check`（CI 中启用）要求声明不超过实际达成。
- 当前状态：五目标均达成 L4（独立磁盘根分区启动 + 固件/引导链路日志与镜像 SHA256 证据）。
- 说明：Linx virt 无 UEFI/BIOS 固件、无 GRUB 移植、内核 `CONFIG_EFI=n`；linx64 L4 的
  “引导方案”为 QEMU virt 内置 MBR 磁盘引导 ROM（非 UEFI/BIOS/GRUB 链路）；主流架构
  x86_64/aarch64/loongarch64 为 EDK2 UEFI + GRUB，riscv64 为 OpenSBI + EDK2 UEFI + GRUB。
  证据见 `logs/targets/<t>/lfs/chapter11-diskboot-{firmware,boot}.log` 与 `L4.done`。
EOF
  } >"$ROOT/docs/conformance-matrix.md"
  echo "written: $ROOT/docs/conformance-matrix.md"
fi

rm -f "$out"
exit "$FAIL"
