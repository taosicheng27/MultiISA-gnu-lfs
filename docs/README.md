<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 技术文档分层总索引（`docs/`，V1.2.0）

本目录收录 **MultiISA-gnu-lfs**（[`V1.2.0`](../VERSION)）的全部 **36 篇工程规范、移植技术笔记、符合性报告与源码级体系结构深度剖析文档**，按职责划分为以下 6 个主题层次：

---

## 1. 工程架构、双模式引导、构建运维与发布治理（8 篇）

| 文档 | 核心内容 |
|---|---|
| [`architecture.md`](architecture.md) | 五指令集整体组件体系、声明式 ISA 配置、工具链/标准库/内核/统一 QEMU 11.2.0/GDB 代码模块与数据流架构 |
| [`bootstrap-dependencies.md`](bootstrap-dependencies.md) | `./bootstrap.sh --from-source \| --from-release` 双模式零二进制引导与 6 仓库 + 76 源码包构建矩阵 |
| [`building.md`](building.md) | 宿主机前置依赖、双模式初始化、31 阶段 LFS 构建、统一 QEMU 11.2.0 启动与回归验证实操指南 |
| [`rebuild-test-process.md`](rebuild-test-process.md) | 从零引导至五目标 L4 的脚本职责树、31 阶段调度时序与 24 套自动化测试调用树 |
| [`directory-governance.md`](directory-governance.md) | 五指令集（`linx64`/`x86_64`/`aarch64`/`riscv64`/`loongarch64`）对称隔离目录模型、`config/isa/` 与环境契约变量 |
| [`workspace-layout.md`](workspace-layout.md) | 扁平单仓目录保留级别（A/B/C 级）、`make clean-target` 瘦身边界与磁盘预算检查 |
| [`manual-development.md`](manual-development.md) | `MANUAL_DEV=1` 增量源码调试工作流与收敛回标准 `git format-patch`（`MANUAL_DEV=0`）的闭环规范 |
| [`release.md`](release.md) | GitHub Release 5+1 模块化引导依赖包（`make release-deps`）与本地离线分卷归档（`make release`）规范 |

---

## 2. 技术状态、符合性矩阵、生态完整度与路线图（6 篇）

| 文档 | 核心内容 |
|---|---|
| [`status.md`](status.md) | `V1.2.0` 十大核心子系统闭环状态与量化验证指标总表 |
| [`completeness-and-roadmap.md`](completeness-and-roadmap.md) | 工程完成度量化评估、技术边界与后续演进路线图（GD/LD TLS、SMP、硬件固件、PTO 互操作） |
| [`conformance-matrix.md`](conformance-matrix.md) | 由 `scripts/conformance-matrix.sh` 自动生成校验的 **5 目标 × L0–L4** 符合性矩阵（**5×L4**） |
| [`ci-evidence.md`](ci-evidence.md) | 多目标矩阵 CI 编排（`scripts/ci.sh`）与 `scripts/verify-evidence.py` 7 类密码学证据链不变式 |
| [`lfs-ecosystem.md`](lfs-ecosystem.md) | LFS 13.1-systemd 全生态闭环（20 个扩展包、`libffi` `linx64` 后端、交叉 Perl/Python `_ctypes`、autotools、Python 打包栈与标准 `/etc`） |
| [`lfs-completeness.md`](lfs-completeness.md) | 由 `scripts/lfs-completeness.py` 自动审计生成的 LFS 13.1-systemd 87 包完整度矩阵（73/87，有效覆盖率 **100.0%**） |

---

## 3. `linx64` ABI 规范、子系统移植与五架构 L4 引导专题（7 篇）

| 文档 | 核心内容 |
|---|---|
| [`psabi/linx64-elf-abi.md`](psabi/linx64-elf-abi.md) | LinxISA 64-bit ELF psABI 工程规范（寄存器、块控制流、重定位、24B PLT、SSR 0 TLS、184B `.note.pto.isa`） |
| [`binutils-port-notes.md`](binutils-port-notes.md) | GNU Binutils 2.47 `linx64` 移植机制（773 反汇编 + 764 汇编模板派生、PTO Note 折叠、PLT 契约） |
| [`chroot-binfmt-notes.md`](chroot-binfmt-notes.md) | 无特权命名空间 `binfmt_misc + chroot` 动态透明执行环境与 QEMU `linux-user` `sigtramp` `a7` 机制 |
| [`kernel-intc-notes.md`](kernel-intc-notes.md) | Linux `CONFIG_LINX_INTC=n` 标准 `initcall` 毕业、Clang `MachineSink` 规避与 32 位负返回符号扩展排障笔记 |
| [`stability-kernel-runtime.md`](stability-kernel-runtime.md) | 块层 `attempt_merge` 写回合并 Oops 修复、统一 QEMU 11.2.0 路径与 `0008` 原子中断加固、有界冷启动重试及能力探针报告 |
| [`multi-target-l4-linx64.md`](multi-target-l4-linx64.md) | `linx64` L4 独立磁盘引导设计（MBR 分区 1 裸 ELF 内核 + QEMU `virt` 内置磁盘引导 ROM） |
| [`multi-target-l4-mainstream.md`](multi-target-l4-mainstream.md) | 主流四架构（`x86_64`/`aarch64`/`riscv64`/`loongarch64`）纯源码 EDK2 / OpenSBI `v1.8.1` + 纯源码 GRUB 2.14 L4 根盘启动 |

---

## 4. 五架构 L4 独立磁盘引导全链路源码剖析（5 篇）

| 文档 | 覆盖架构与启动链路 |
|---|---|
| [`qemu-linx64-mbr-disk-boot.md`](qemu-linx64-mbr-disk-boot.md) | `linx64`：QEMU `hw/linx/virt.c` MBR p1 裸 ELF 引导 ROM → `Linux 7.1.8-linx` `head.S` → `systemd` PID 1 |
| [`qemu-x86_64-ovmf-grub-boot.md`](qemu-x86_64-ovmf-grub-boot.md) | `x86_64`：QEMU `q35` → EDK2 OVMF pflash → GRUB 2.14 `BOOTX64.EFI` → `bzImage-7.1.8` → `systemd` |
| [`qemu-aarch64-aavmf-grub-boot.md`](qemu-aarch64-aavmf-grub-boot.md) | `aarch64`：QEMU `virt` → EDK2 AAVMF → GRUB 2.14 `BOOTAA64.EFI` → `Image-7.1.8` EFI stub → `systemd` |
| [`qemu-riscv64-opensbi-uefi-grub-boot.md`](qemu-riscv64-opensbi-uefi-grub-boot.md) | `riscv64`：QEMU `virt` → OpenSBI `v1.8.1` → RISC-V EDK2 → GRUB 2.14 `BOOTRISCV64.EFI` → `Image-7.1.8` → `systemd` |
| [`qemu-loongarch64-edk2-grub-efistub-boot.md`](qemu-loongarch64-edk2-grub-efistub-boot.md) | `loongarch64`：QEMU `virt` → EDK2 LoongArchVirt → GRUB 2.14 `BOOTLOONGARCH64.EFI` → `vmlinux.efi` → `systemd` |

---

## 5. 五架构 QEMU 场景设备可编程数据结构详解（5 篇）

| 文档 | 核心剖析范围 |
|---|---|
| [`qemu-linx64-device-programmable-structures.md`](qemu-linx64-device-programmable-structures.md) | Linx SSR/ACR 系统寄存器、5 级页表、`linx,cpu-intc`、SSR Timer、`linx,virt-uart`、`virtio-mmio`、FDT 与 MBR/ext4 |
| [`qemu-x86_64-device-programmable-structures.md`](qemu-x86_64-device-programmable-structures.md) | `q35`/ICH9、pflash、fw_cfg、LAPIC/IOAPIC/8259/HPET/PIT/MC146818、16550A、ACPI 表、PCIe ECAM 与 `virtio-pci` |
| [`qemu-aarch64-device-programmable-structures.md`](qemu-aarch64-device-programmable-structures.md) | AArch64 EL1 系统寄存器、GICv2/v3、Generic Timer、PL011/PL031、GPEX PCIe、SMBIOS/ACPI/DTB 与 `virtio-pci` |
| [`qemu-riscv64-device-programmable-structures.md`](qemu-riscv64-device-programmable-structures.md) | RISC-V M/S 态 CSR、OpenSBI `fw_dynamic`（`v1.8.1`）、ACLINT/PLIC、Goldfish RTC、16550A、RHCT/MADT ACPI 与 `virtio-pci` |
| [`qemu-loongarch64-device-programmable-structures.md`](qemu-loongarch64-device-programmable-structures.md) | LoongArch64 CSR/IOCSR、CPUINTC/ExtIOI/PCH-PIC/PCH-MSI、LS7A RTC、GED、GPEX PCIe、FDT/ACPI 与 `virtio-pci` |

---

## 6. 模拟器、五指令集与 GNU 工具链架构设计哲学对比（5 篇）

| 文档 | 核心主题 |
|---|---|
| [`qemu-architecture.md`](qemu-architecture.md) | QEMU 11.2.0 全局系统架构深度剖析（QOM、事件循环、MemoryRegion/AddressSpace、TCG 翻译执行与设备模型） |
| [`five-isa-design-philosophy.md`](five-isa-design-philosophy.md) | `x86_64` / `AArch64` / `RISC-V` / `LoongArch` / `LinxISA` 五种指令集编码、特权态、内存序与软硬件协同设计哲学对比 |
| [`gnu-toolchain-design-philosophy.md`](gnu-toolchain-design-philosophy.md) | GNU 工具链（Binutils / GCC / glibc / GDB）中间表示、后端描述机制、ABI 演进与跨架构可移植性设计哲学 |
| [`qemu-bochs-gem5-design-philosophy.md`](qemu-bochs-gem5-design-philosophy.md) | QEMU（TCG 动态二进制翻译）、Bochs（纯 C++ 解释执行）与 gem5（微架构周期级模拟）设计权衡对比 |
| [`qemu-bochs-gem5-oop-architecture.md`](qemu-bochs-gem5-oop-architecture.md) | QEMU QOM（纯 C 面向对象）与 Bochs / gem5（C++ 类继承、端口连接与参数生成系统）源代码架构对比 |
