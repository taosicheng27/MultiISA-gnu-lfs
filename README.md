<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# MultiISA-gnu-lfs

[English Overview](#english-overview) | [中文说明](#项目简介)

## English Overview

**MultiISA-gnu-lfs** (`V1.2.0`) is an independent, reproducible, 100% pure-text open-source toolchain porting and full-system operating system build framework covering **five 64-bit instruction set architectures**: **`linx64` (block-structured LinxISA)**, **`x86_64`**, **`aarch64`**, **`riscv64`**, and **`loongarch64`**.

Built strictly from official upstream source tarballs and pinned git commits, it brings **GNU Binutils 2.47**, **GCC 16.2.0** (C/C++, TLS, static-PIE, jump tables), **glibc 2.44**, **GDB 18.1** (`gdb-multiarch`, `gdbserver`, native `gdb`), **unified Linux 7.1.8** (`7.1.8-linx` on `linx64`), **unified QEMU 11.2.0** (5×`softmmu` + 5×`linux-user` + 5×static user), and **Linux From Scratch (LFS) 13.1-systemd** (31 build stages, **73/87 official packages installed — 100% effective completeness** including cross `libffi 3.8.0`, `Perl 5.44.0`, `Python 3.14.7` with `_ctypes`, autotools, and the Python packaging stack) to full **L0–L4 standalone disk-boot parity** across all five architectures.

- **100% Zero Prebuilt Binaries & Dual-Mode Bootstrap**: Git tracks strictly pure-text scripts, 37 standardized `git format-patch` patches, declarative 5-ISA configuration modules (`config/isa/`), and 24 automated regression suites. [`bootstrap.sh`](bootstrap.sh) supports both `--from-source` (compiling 5-ISA LLVM/Clang with native Linx DWARF4 support, unified QEMU 11.2.0 user/system emulators with pure-source `vdso.S`, SeaBIOS, OpenSBI v1.8.1, EDK2 UEFI firmware, and Linx 7.1.8 baseline from 6 pinned git repositories & 76 SHA-256 verified source tarballs) and `--from-release` (unpacking 5 path-neutral modular `.tar.zst` archives from GitHub Releases).
- **Five-ISA Unified Linux 7.1.8, Declarative ISA Config & L0–L4 Conformance Matrix**: All five architectures are governed by machine-validated ISA contracts (`make isa-config-check` / `make isa-coverage` 100%) and build from the official `linux-7.1.8.tar.xz` source tarball — mainstream targets (`x86_64`, `aarch64`, `riscv64`, `loongarch64`) boot Linux 7.1.8 via pure-source EDK2 / OpenSBI v1.8.1 UEFI + pure-source GNU GRUB 2.14 GPT disks; `linx64` boots Linux 7.1.8-linx via QEMU 11.2.0 `virt` MBR disk boot ROM (`p1` ELF kernel + `p2` ext4 rootfs) into multi-user `systemd 261.2` with `systemd-resolved`, native GCC 16.2.0, native GDB 18.1, Perl 5.44.0, Python 3.14.7, and Vim 9.2.

---

## 项目简介

**MultiISA-gnu-lfs**（当前版本：`V1.2.0`）是一个**面向五大 64 位指令集（`linx64`、`x86_64`、`aarch64`、`riscv64`、`loongarch64`）** 的 GNU 工具链移植与 **LFS 13.1-systemd** 操作系统全栈构建工程。

### 核心特性

1. **五指令集声明式配置治理与 5×L4 独立根盘引导**：
   - 采用统一的 `config/isa/<isa>/`、`config/targets/<t>/`、`patches/{bootstrap,common,targets/<t>}/`、`build/targets/<t>/` 隔离目录模型（默认 `TARGET=linx64`），提供五架构配置表、指令清单与 L0–L4 覆盖度 100% 自动审计（`make isa-config-check`、`make isa-coverage`）；
   - 五大架构全部走通 **31/31 个 LFS 阶段**，达成 **L0（交叉工具链）→ L1（chroot 用户态）→ L2（systemd 多用户与网络启动）→ L3（目标机原生 GCC/GDB/Perl/Python 自举开发）→ L4（无 `-kernel` 独立虚拟磁盘引导）**。
2. **`linx64` 生产级工具链、统一 QEMU 11.2.0 与 LFS 有效包 100% 全闭环**：
   - **Binutils 2.47**：基于 [`config/isa/linxisa-v0.58.json`](config/isa/linxisa-v0.58.json) 派生 773 条反汇编与 764 条汇编规则，通过全 773 形式 GNU/LLVM 逐条差分回归（GNU 侧 0 差异）并支持 `--profile=0.58|0.59.2`；
   - **GCC 16.2.0、glibc 2.44 & libffi 3.8.0**：完整支持块化重组 pass、64 位 PC-relative `switch` 块跳转表、SSR 0 原生 `local-exec`/`initial-exec` 多线程 TLS、C/C++ `-static-pie` 自重定位、DWARF 异常展开及 `linx64` `ffi_call`/`ffi_closure` 48B 闭包 trampoline；
   - **GDB 18.1 & 统一 QEMU 11.2.0**：统一从官方 `qemu-11.2.0.tar.xz` 叠加 `qemu-11.2.0/0001..0008` 构建五架构 10 个动态模拟器与 5 个静态用户态模拟器（含窄位宽 `CLZ` 修正与 `LINX_SSR_IPENDING` 原子中断同步），全面支持宿主机 `gdb-multiarch`、QEMU `gdbstub`、目标端 `gdbserver` 与客户机原生 `gdb` 块结构单步调试；
   - **五架构统一 Linux 7.1.8（`7.1.8-linx`）& LFS 生态 100% 有效覆盖**：五目标统一采用官方 `linux-7.1.8.tar.xz`（`linx64` 叠加 `kernel-7.1.8/0001..0005` 标准补丁），并完成交叉 `Perl 5.44.0`、`Python 3.14.7`（含 `_ctypes`）、`autoconf`/`automake`/`libtool`、Python 打包栈与 19 个扩展生态包集成——LFS 官方包安装达 **73/87（总体 83.9%，有效完整度 100.0%，73/73，`blocked=0`，`missing=0`）**。
3. **100% 零预编译二进制双模式引导（`./bootstrap.sh`）**：
   - **`--from-source`**：按 [`config/upstream-repos.tsv`](config/upstream-repos.tsv) 锁定的 6 个官方仓库 40 位 Commit 与 [`config/external-sources.tsv`](config/external-sources.tsv) 登记的 76 个官方纯源码包（零 `.deb` 二进制包、零预编译固件/vDSO blob），从源码全量编译 5 后端 LLVM/Clang、统一 QEMU 11.2.0 模拟器（含 `vdso.S` 汇编构建）、SeaBIOS、OpenSBI `v1.8.1`、EDK2 UEFI 固件及 Linx 7.1.8 基线；
   - **`--from-release`**：从 GitHub Release 下载经路径中性二进制泄漏审计与 SHA-256 校验的 5 个模块化 `.tar.zst` 依赖归档包，开箱即用。

---

## 五指令集完成度总览

| 目标架构 | 目标三元组 | 内核与 L4 独立磁盘引导方案 | 阶段进度 | 有效包完整度 | 等级 |
|---|---|---|---|---|---|
| `linx64`（默认） | `linx64-unknown-linux-gnu` | Linux 7.1.8-linx + QEMU 11.2.0 `virt` 内置 MBR 磁盘引导 ROM（p1 ELF 内核 + p2 ext4） | 31/31 | 73/73 (100%) | **L4** |
| `x86_64` | `x86_64-lfs-linux-gnu` | Linux 7.1.8 (`bzImage`) + 纯源码 EDK2 OVMF + 纯源码 GRUB 2.14 (`x86_64-efi`) | 31/31 | 73/73 (100%) | **L4** |
| `aarch64` | `aarch64-unknown-linux-gnu` | Linux 7.1.8 (`Image`) + 纯源码 EDK2 AAVMF + 纯源码 GRUB 2.14 (`arm64-efi`) | 31/31 | 73/73 (100%) | **L4** |
| `riscv64` | `riscv64-unknown-linux-gnu` | Linux 7.1.8 (`Image`) + 纯源码 OpenSBI v1.8.1 + RISC-V EDK2 + GRUB 2.14 (`riscv64-efi`) | 31/31 | 73/73 (100%) | **L4** |
| `loongarch64` | `loongarch64-unknown-linux-gnu` | Linux 7.1.8 (`vmlinux.efi`) + 纯源码 EDK2 LoongArchVirt + GRUB 2.14 (`loongarch64-efi`) | 31/31 | 73/73 (100%) | **L4** |

---

## 快速开始

### 1. 离线静态合规门禁与基础依赖引导

```bash
git clone https://github.com/taosicheng27/MultiISA-gnu-lfs.git
cd MultiISA-gnu-lfs

# 无需任何外部缓存，验证 37 个补丁头、FSFE REUSE v3.2、五目标隔离、五架构 ISA 配置与零宿主机路径泄漏
make static-check

# 方式 A：100% 从官方锁定源码全量构建五架构引导依赖、QEMU 11.2.0 与虚拟固件
./bootstrap.sh --from-source

# 方式 B：从 GitHub Release 下载并校验 5 个模块化预构建依赖归档包
./bootstrap.sh --from-release
```

### 2. 按目标构建 31 阶段 LFS 13.1-systemd 系统

```bash
# 默认构建 linx64 全 31 阶段（L0 -> L4）
make lfs

# 构建任意指定架构（x86_64 / aarch64 / riscv64 / loongarch64 / linx64）
make lfs TARGET=riscv64

# 仅运行单个阶段（如 L4 独立磁盘引导）
make lfs TARGET=x86_64 RUN_LFS_ARGS="--only chapter11-diskboot"
```

### 3. 运行回归测试、ISA 覆盖度与符合性矩阵

```bash
# linx64 工具链与 ABI 核心回归（binutils / 773 形式差分 / profile / GCC / C++ EH / TLS / static-pie）
make check

# GDB / gdbstub / gdbserver 调试链路与 QEMU 路径规范回归
make gdb-test
make qemu-gdbstub-test
make gdbserver-test TARGET=linx64
make qemu-paths-test

# QEMU systemd 完整启动（20 项）与 LFS 全生态包验证（50 项，含 libffi / Perl / Python ctypes）
make systemd-boot-test TARGET=linx64
make lfs-ecosystem-test TARGET=linx64

# 生成并校验五架构 ISA 覆盖度（100%）、LFS 87 包完整度（73/73 有效）、5×L4 符合性矩阵与证据链
make isa-coverage
make lfs-completeness TARGET=linx64
make matrix
make verify-evidence
```

### 4. 生成模块化依赖包与离线归档

```bash
# 生成供 ./bootstrap.sh --from-release 使用的 5 个路径中性模块化依赖包（唯一上传至 GitHub Release 的资产）
make release-deps
make release-verify

# （可选，仅供本地离线存档/实验室跨机器交付，不上传至 GitHub Release）生成完整 repro 与各目标 L4 镜像分卷包
make release TARGETS="linx64 x86_64 aarch64 riscv64 loongarch64"
```

---

## 文档导航

完整分类总目录见 [`docs/README.md`](docs/README.md)（共 36 篇专题文档，脚本分层索引见 [`scripts/README.md`](scripts/README.md)）：

- 双模式纯源码引导与发布归档：[`docs/bootstrap-dependencies.md`](docs/bootstrap-dependencies.md)、[`docs/release.md`](docs/release.md)
- 技术状态、演进路线图与五目标符合性矩阵：[`docs/status.md`](docs/status.md)、[`docs/completeness-and-roadmap.md`](docs/completeness-and-roadmap.md)、[`docs/conformance-matrix.md`](docs/conformance-matrix.md)、[`docs/ci-evidence.md`](docs/ci-evidence.md)
- 五指令集目录治理与工作区清理：[`docs/directory-governance.md`](docs/directory-governance.md)、[`docs/workspace-layout.md`](docs/workspace-layout.md)
- 系统架构、宿主机前置依赖、构建指南与全流程调用时序树：[`docs/architecture.md`](docs/architecture.md)、[`docs/building.md`](docs/building.md)、[`docs/rebuild-test-process.md`](docs/rebuild-test-process.md)、[`docs/manual-development.md`](docs/manual-development.md)
- `linx64` ELF64 psABI 与核心子系统移植技术说明：[`docs/psabi/linx64-elf-abi.md`](docs/psabi/linx64-elf-abi.md)、[`docs/binutils-port-notes.md`](docs/binutils-port-notes.md)、[`docs/chroot-binfmt-notes.md`](docs/chroot-binfmt-notes.md)、[`docs/kernel-intc-notes.md`](docs/kernel-intc-notes.md)
- 五架构 L4 独立磁盘引导与稳定性报告：[`docs/multi-target-l4-linx64.md`](docs/multi-target-l4-linx64.md)、[`docs/multi-target-l4-mainstream.md`](docs/multi-target-l4-mainstream.md)、[`docs/stability-kernel-runtime.md`](docs/stability-kernel-runtime.md)
- LFS 13.1-systemd 生态扩展与 87 包完整度审计：[`docs/lfs-ecosystem.md`](docs/lfs-ecosystem.md)、[`docs/lfs-completeness.md`](docs/lfs-completeness.md)
- 五架构 L4 磁盘引导全链路源码剖析（5 篇）：[`docs/qemu-linx64-mbr-disk-boot.md`](docs/qemu-linx64-mbr-disk-boot.md)、[`docs/qemu-x86_64-ovmf-grub-boot.md`](docs/qemu-x86_64-ovmf-grub-boot.md)、[`docs/qemu-aarch64-aavmf-grub-boot.md`](docs/qemu-aarch64-aavmf-grub-boot.md)、[`docs/qemu-riscv64-opensbi-uefi-grub-boot.md`](docs/qemu-riscv64-opensbi-uefi-grub-boot.md)、[`docs/qemu-loongarch64-edk2-grub-efistub-boot.md`](docs/qemu-loongarch64-edk2-grub-efistub-boot.md)
- 五架构 QEMU 场景设备可编程数据结构详解（5 篇）：[`docs/qemu-linx64-device-programmable-structures.md`](docs/qemu-linx64-device-programmable-structures.md)、[`docs/qemu-x86_64-device-programmable-structures.md`](docs/qemu-x86_64-device-programmable-structures.md)、[`docs/qemu-aarch64-device-programmable-structures.md`](docs/qemu-aarch64-device-programmable-structures.md)、[`docs/qemu-riscv64-device-programmable-structures.md`](docs/qemu-riscv64-device-programmable-structures.md)、[`docs/qemu-loongarch64-device-programmable-structures.md`](docs/qemu-loongarch64-device-programmable-structures.md)
- 模拟器、指令集与 GNU 工具链架构设计哲学对比（5 篇）：[`docs/qemu-architecture.md`](docs/qemu-architecture.md)、[`docs/five-isa-design-philosophy.md`](docs/five-isa-design-philosophy.md)、[`docs/gnu-toolchain-design-philosophy.md`](docs/gnu-toolchain-design-philosophy.md)、[`docs/qemu-bochs-gem5-design-philosophy.md`](docs/qemu-bochs-gem5-design-philosophy.md)、[`docs/qemu-bochs-gem5-oop-architecture.md`](docs/qemu-bochs-gem5-oop-architecture.md)

---

## 开源许可与独立声明

本仓库采用遵循 **FSFE REUSE v3.2** 规范的分层许可证治理：原创构建脚本、代码生成器、构建配置、回归测试与文档采用 **BSD-3-Clause** 许可证（见 [`LICENSE`](LICENSE)）；针对各上游开源组件的补丁以及派生自上游的内核配置、ISA 规范表与独立测试夹具（如 [`tests/fixtures/myrelf/`](tests/fixtures/myrelf/README.md)）严格遵循对应上游许可证（机器可读映射见 [`REUSE.toml`](REUSE.toml)，13 套许可证全文位于 [`LICENSES/`](LICENSES/)，第三方归属声明见 [`NOTICE`](NOTICE)）。本项目为独立开源研究与教学工程，非任何商业公司或上游基金会的官方产品。
