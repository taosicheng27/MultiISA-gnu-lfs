<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 多目标 L4（主流四架构）：纯源码 UEFI + GRUB 2.14 独立根盘启动（V1.2.0）

- **状态**：**完成** —— `x86_64` / `aarch64` / `riscv64` / `loongarch64` 全部达成 **L4**（100% 纯源码固件与引导器构建）
- **核心入口**：[`scripts/bootstrap/65-build-firmware.sh`](../scripts/bootstrap/65-build-firmware.sh)、[`scripts/build-edk2-firmware.sh`](../scripts/build-edk2-firmware.sh)、[`scripts/build-grub-efi.sh`](../scripts/build-grub-efi.sh)、[`scripts/lfs/stages/chapter11-diskboot-uefi.sh`](../scripts/lfs/stages/chapter11-diskboot-uefi.sh)
- **配套参考**：[`linx64` L4 独立磁盘引导](multi-target-l4-linx64.md)、[双模式基础依赖引导](bootstrap-dependencies.md)、[符合性矩阵](conformance-matrix.md)

---

## 1. 零预编译二进制 UEFI + GRUB 2.14 引导架构

主流四大 64 位架构的 L4 独立根盘启动完全摒弃任何 `.deb` 预编译二进制包与 QEMU 预置固件 blob，从上游锁定源码编译完整固件与引导链：

1. **纯源码虚拟固件（`$WORKSPACE/vendor/firmware/`）**：
   - 由 [`65-build-firmware.sh`](../scripts/bootstrap/65-build-firmware.sh) 与 [`build-edk2-firmware.sh`](../scripts/build-edk2-firmware.sh) 基于 [`config/upstream-repos.tsv`](../config/upstream-repos.tsv) 锁定的 **OpenSBI `v1.8.1`**（`74434f25`）与 **TianoCore EDK2 `edk2-stable202408.01`**（`4dfdca63`）结合五目标交叉工具链从源码编译产出 `edk2-{x86_64,aarch64,riscv,loongarch64}-code.fd` 与配套 `vars.fd` 模板；
2. **纯源码 GNU GRUB 2.14 EFI 引导器**：
   - 由 [`build-grub-efi.sh`](../scripts/build-grub-efi.sh) 基于 [`config/external-sources.tsv`](../config/external-sources.tsv) 锁定的官方 **`grub-2.14.tar.xz`** 交叉编译对应架构的 `grub-mkstandalone` 与平台模块，生成内嵌 `grub.cfg` 的独立 UEFI 可执行文件；
3. **GPT 双分区启动盘**：
   - **分区 1（LBA 2048，64 MiB，FAT32 ESP）**：存放 `/EFI/BOOT/BOOT*.EFI`；
   - **分区 2（LBA 133120，4 GiB，ext4 根分区）**：存放 `/boot/` 内核映像与完整 LFS 13.1-systemd 根文件系统（`/etc/fstab` 指向 `/dev/vda2`）；
   - QEMU 启动时**完全不传 `-kernel` 与 `-append`**，仅挂载 pflash 固件与 `virtio-blk-pci` 虚拟磁盘，由固件自动发现 ESP 中的 GRUB 并引导 Linux 7.1.8 至 `systemd` 多用户态。

| 目标架构 | 纯源码固件链路（pflash） | GRUB 平台格式 | ESP 标准启动路径 | 根分区内核映像 |
|---|---|---|---|---|
| `x86_64` | TianoCore EDK2 OVMF (`OvmfPkgX64`) + GRUB 2.14 | `x86_64-efi` | `/EFI/BOOT/BOOTX64.EFI` | `/boot/bzImage-7.1.8` |
| `aarch64` | TianoCore EDK2 ArmVirtQemu (`AARCH64`) + GRUB 2.14 | `arm64-efi` | `/EFI/BOOT/BOOTAA64.EFI` | `/boot/Image-7.1.8` |
| `riscv64` | OpenSBI `v1.8.1` + TianoCore EDK2 (`RiscVVirtQemu`) + GRUB 2.14 | `riscv64-efi` | `/EFI/BOOT/BOOTRISCV64.EFI` | `/boot/Image-7.1.8` |
| `loongarch64` | TianoCore EDK2 (`LoongArchQemu`) + GRUB 2.14 + EFI Stub | `loongarch64-efi` | `/EFI/BOOT/BOOTLOONGARCH64.EFI` | `/boot/vmlinux-7.1.8.efi` |

---

## 2. `chapter11-diskboot-uefi.sh` 自动化构建与验收流程

1. **按需确保纯源码固件与 GRUB 工具就绪**：若 `vendor/firmware/edk2-*-code.fd` 或目标架构 `grub-mkstandalone` 尚未构建，自动调用 `scripts/build-edk2-firmware.sh --target <t>` 与 `scripts/build-grub-efi.sh --target <t>`；
2. **准备根分区副本与内核**：复制 `chapter10-image` 产出的 4 GiB ext4 镜像，通过 `debugfs` 更新 `/etc/fstab` 为 `/dev/vda2` 并确认 `/boot/<kernel>`（`loongarch64` 强制启用 `CONFIG_EFI_STUB=y` 与 `CONFIG_EFI_ZBOOT=y` 产出 `vmlinux.efi`），执行 `e2fsck -fn` 核验；
3. **生成 standalone EFI 与 FAT32 ESP**：运行目标架构 `grub-mkstandalone` 打包 `part_gpt fat ext2 normal linux boot search` 等核心模块与嵌入式 `grub.cfg`，使用 `mkfs.vfat` + `mmd`/`mcopy` 无需 root 权限生成 64 MiB ESP 分区镜像；
4. **确定性 GPT 分区组装**：通过 `sfdisk` 使用固定磁盘与分区 GUID 组装 GPT 磁盘映像并校验 GPT 头、FAT32 与 ext4 魔数；
5. **无 `-kernel`/`-append` 全链路冷启动断言**：
   - 验证串口完整输出固件启动标记（`BdsDxe` / `UEFI firmware`，`riscv64` 额外核验 `OpenSBI v1.8.1` + `RISC-V EDK2 firmware`）与 GRUB 引导标记（`GRUB_START`、`GRUB_ROOT=hd0,gpt2`、`GRUB_LINUX_OK`）；
   - `root` / `linx` 串口登录后核验 `root=/dev/vda2`、`findmnt /` 为 `/dev/vda2`（`ext4`）、`systemctl is-system-running` 为 `running`、无内核错误日志，`systemctl poweroff` 正常关机退出（`rc=0`）；
   - 写入 `build/targets/<t>/L4.done`、`build/targets/<t>/lfs-stamps/chapter11-diskboot.done` 及 `images/targets/<t>/lfs-<t>-disk.img`。
