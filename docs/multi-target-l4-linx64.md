<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 多目标 L4（`linx64`）：独立磁盘引导与 QEMU `virt` 磁盘引导 ROM 验证（V1.0.0）

- **状态**：**完成** —— `linx64` 达成 **L4**（无 `-kernel` 独立虚拟磁盘根分区启动）
- **核心入口**：[`patches/targets/linx64/qemu/0009-linx-disk-boot.patch`](../patches/targets/linx64/qemu/0009-linx-disk-boot.patch)、[`scripts/lfs/stages/chapter11-diskboot.sh`](../scripts/lfs/stages/chapter11-diskboot.sh)
- **配套参考**：[主流四架构 UEFI+GRUB L4 引导](multi-target-l4-mainstream.md)、[符合性矩阵](conformance-matrix.md)、[内核与运行时稳定性](stability-kernel-runtime.md)

---

## 1. 平台固件边界与引导架构设计

经探测与代码核验，当前 LinxISA 虚拟平台具有以下客观边界：
- QEMU `linx64` `virt` 机器无 UEFI / TianoCore EDK2 或传统 BIOS 固件（`-bios default` 无 `-kernel` 与启动盘时拒绝启动）；
- 上游 GNU GRUB 2.14 尚无 `linx64` 架构移植；
- Linux `6.18.8-linx` 当前配置为 `CONFIG_EFI=n`，无 PE/COFF EFI stub 入口。

为此，工程在 QEMU `linx64` `virt` 机器中实现了 **内置 MBR 磁盘引导 ROM**（固化于 [`0009-linx-disk-boot.patch`](../patches/targets/linx64/qemu/0009-linx-disk-boot.patch)）：当命令行不传 `-kernel` 时，`virt` 板级初始化自动读取首块 `virtio-blk` 磁盘（`vd0`）的 MBR 分区表，从 **分区 1（type `0xea`）加载裸 ELF64 内核**至物理内存并设置入口地址，随后挂载 **分区 2（type `0x83`，4 GiB ext4）作为根文件系统 `/dev/vda2`** 完成 `systemd 261.2` 多用户冷启动。

---

## 2. 关键实现细节

### 2.1 QEMU `hw/linx/virt.c` 磁盘引导 ROM（`0009-linx-disk-boot.patch`）
- 将 ELF 内核装载器重构为内存缓冲区接口 `linx_load_elf_buf()` 与文件包装器 `linx_load_elf()`；
- 新增 `linx_load_elf_disk()`：通过 `blk_by_name("vd0")` 读取 LBA 0 的 512 字节 MBR，校验 `0x55aa` 签名并解析第 1 主分区的起始扇区与大小，调用 `blk_pread()` 读入内核 ELF 映像完成段装载；
- 在 `system/vl.c` 中允许 `-machine virt` 在未指定 `-kernel` 的磁盘自举路径下通过 `-append` 向 FDT `/chosen/bootargs` 注入启动参数。

### 2.2 第 31 阶段 `scripts/lfs/stages/chapter11-diskboot.sh`
1. **固件能力探测**：执行无盘无 `-kernel` 探测并将输出归档至 `logs/targets/linx64/lfs/chapter11-diskboot-firmware.log`；
2. **双分区 MBR 启动盘封装**（`build/targets/linx64/lfs-build/chapter11-diskboot/lfs-linx-disk.img`）：
   - **分区 1（LBA 2048，64 MiB，type `0xea`）**：写入剥离调试符号后的 `vmlinux-6.18.8-linx` 裸 ELF 内核；
   - **分区 2（LBA 133120，4 GiB，type `0x83`）**：复制第 10 章 `lfs-linx.img` 根文件系统，使用 `debugfs` 将 `/etc/fstab` 根挂载项更新为 `/dev/vda2 / ext4 defaults 0 0` 并运行 `e2fsck -fn` 完整性校验；
   - 逐项校验 MBR `0x55aa` 魔数、分区 1 `\x7fELF` 魔数与分区 2 `ext4` 超级块魔数 `0xef53`。
3. **无 `-kernel` 冷启动闭环验证**：
   - QEMU 仅挂载 `vd0` 虚拟磁盘，串口等待 `linx login:` 后以 `root` / `linx` 真实登录；
   - 在客户机内逐项断言 `/proc/cmdline` 含 `root=/dev/vda2`、`findmnt -n -o SOURCE /` 为 `/dev/vda2`（`ext4`）、`systemctl is-system-running` 为 `running`、`/proc/partitions` 含 `vda2`、全程无 `Oops` / `LINX_DIE` / `Kernel panic`，执行 `systemctl poweroff` 后 QEMU 以退出码 `0` 干净停机；
   - 生成 `build/targets/linx64/L4.done`、`build/targets/linx64/lfs-stamps/chapter11-diskboot.done` 及软链 `images/targets/linx64/lfs-linx-disk.img`。

---

## 3. 限制与演进方向

- 当前 `linx64` L4 采用 QEMU `virt` 内置 MBR 磁盘引导 ROM 在无物理板卡阶段验证了完整的分区表 + 独立根分区启动闭环；后续面向真实 Linx SoC 板卡时，需结合板级 BootROM / OpenSBI 类固件或 UEFI + Linux `arch/linx` EFI stub 演进为标准硬件固件引导链。
