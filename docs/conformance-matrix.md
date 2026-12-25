<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 多目标符合性矩阵（5 目标 × L0–L4）

> 由 `scripts/conformance-matrix.sh --write` 生成（`make matrix`）；证据只读检查，不执行构建。
> 生成时间：2026-12-26 10:57:29

| target       | L0 | L1 | L2 | L3 | L4 | 达成 | 声明 |
|--------------|----|----|----|----|----|------|------|
| aarch64      | ✓ | ✓ | ✓ | ✓ | ✓ | L4   | L4   |
| linx64       | ✓ | ✓ | ✓ | ✓ | ✓ | L4   | L4   |
| loongarch64  | ✓ | ✓ | ✓ | ✓ | ✓ | L4   | L4   |
| riscv64      | ✓ | ✓ | ✓ | ✓ | ✓ | L4   | L4   |
| x86_64       | ✓ | ✓ | ✓ | ✓ | ✓ | L4   | L4   |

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
