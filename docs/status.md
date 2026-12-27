<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 技术状态与五指令集全栈闭环说明（V1.1.0）

> - **工程版本**：[`V1.1.0`](../VERSION)（单一事实来源见 [`../config/components.lock`](../config/components.lock)）
> - **覆盖架构**：`linx64`（默认）、`x86_64`、`aarch64`、`riscv64`、`loongarch64`（五目标全部达成 **31/31 阶段与 L0–L4 独立磁盘引导**，统一基于官方 `Linux 7.1.8`）
> - **引导底座**：100% 零预编译二进制双模式引导（`./bootstrap.sh --from-source` / `--from-release`）

---

## 1. V1.1.0 子系统闭环矩阵

| 子系统 | 状态 | 自动化回归与验证标准 |
|---|---|---|
| 五架构双模式零二进制源码引导 | **完成** | `./bootstrap.sh --from-source \| --from-release`；8 锁定仓库 + 5-ISA LLVM + 10×QEMU + SeaBIOS/OpenSBI/EDK2 + 61 个纯源码包 |
| 静态策略、SPDX 与五目标隔离门禁 | **完成** | `make static-check`、`make targets-check`（36 补丁标准头、零 `.deb`、零宿主路径泄漏） |
| GNU Binutils 2.47 `linx64` 与全形式验证 | **完成** | `make binutils-test` **25/25**；`make isa-forms-test` 773 全形式 GNU 侧 **0 差异**；`make isa-profile-test` **9/9** |
| GCC 16.2.0 `linx64`（含跳转表/TLS/C++ EH） | **完成** | `make gcc-test` **31/31**；`make tls-test` **11/11**；`make cxx-eh-test` **3/3** |
| glibc 2.44 静态 / 共享 / `static-pie` | **完成** | `make dynamic-test` **3/3**；`make static-pie-test` **5/5**；五目标 `make elf-test` 各 **8/8** |
| GNU GDB 18.1 全栈调试链路 | **完成** | `make gdb-test` **10/10**；`make qemu-gdbstub-test` **3/3**；五目标 `make gdbserver-test` **13/13** |
| 五架构统一 Linux 7.1.8 稳定性与 DWARF4 | **完成** | `linx64` `7.1.8-linx` 原生 DWARF4 `.debug_info`；`make attempt-merge-test` **4/4**；`make kernel-selftests-test` **4/4**；`make stability-test` **3/3** |
| LFS 13.1-systemd + 15 生态包（五架构） | **完成** | 五目标 `make systemd-boot-test` **20/20**；`make lfs-ecosystem-test` **26/26**；包完整度有效覆盖率 **76.7%**（56/73） |
| L4 独立虚拟磁盘引导（五架构） | **5×L4** | 主流四架构纯源码 EDK2/OpenSBI + GRUB 2.14 GPT 根盘；`linx64` QEMU `virt` MBR 磁盘引导 ROM；`make matrix` & `make verify-evidence` PASS |
