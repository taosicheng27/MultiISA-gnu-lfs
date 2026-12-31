<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 技术状态与五指令集全栈闭环说明（V1.2.0）

> - **工程版本**：[`V1.2.0`](../VERSION)（单一事实来源见 [`../config/components.lock`](../config/components.lock) 与 [`../config/isa/`](../config/isa/)）
> - **覆盖架构**：`linx64`（默认）、`x86_64`、`aarch64`、`riscv64`、`loongarch64`（五目标全部达成 **31/31 阶段、有效 LFS 软件包 100% 闭环与 L0–L4 独立磁盘引导**，统一基于官方 `Linux 7.1.8` 与 `QEMU 11.2.0`）
> - **引导底座**：100% 零预编译二进制双模式引导（`./bootstrap.sh --from-source` / `--from-release`）

---

## 1. V1.2.0 子系统闭环矩阵

| 子系统 | 状态 | 自动化回归与验证标准 |
|---|---|---|
| 五架构双模式零二进制源码引导 | **完成** | `./bootstrap.sh --from-source \| --from-release`；6 锁定仓库 + 5-ISA LLVM + 统一 QEMU 11.2.0 + SeaBIOS/OpenSBI 1.8.1/EDK2 + 76 个纯源码包 |
| 静态策略、SPDX、五目标与五架构 ISA 配置门禁 | **完成** | `make static-check`、`make targets-check`、`make isa-config-check`、`make isa-coverage`（37 补丁标准头、5 ISA L0–L4 覆盖度 **100%**、零宿主路径泄漏） |
| 统一 QEMU 11.2.0（动态 10 + 静态 5）与启动重试 | **完成** | `make qemu-paths-check`；`make qemu-paths-test` **4/4**；补丁 `0001..0008`（含 `CLZ` 位宽修正与 `LINX_SSR_IPENDING` 原子中断更新） |
| GNU Binutils 2.47 `linx64` 与全形式验证 | **完成** | `make binutils-test` **25/25**；`make isa-forms-test` 773 全形式 GNU 侧 **0 差异**；`make isa-profile-test` **9/9** |
| GCC 16.2.0 `linx64`（含跳转表/TLS/C++ EH） | **完成** | `make gcc-test` **31/31**；`make tls-test` **11/11**；`make cxx-eh-test` **3/3** |
| glibc 2.44 & `libffi 3.8.0`（含 `linx64` 闭包） | **完成** | `make dynamic-test` **3/3**；`make static-pie-test` **7/7**；五目标 `make elf-test` 各 **8/8**；`make chroot-test` **9/9** |
| GNU GDB 18.1 全栈调试链路 | **完成** | `make gdb-test` **10/10**；`make qemu-gdbstub-test` **3/3**；五目标 `make gdbserver-test` **13/13** |
| 五架构统一 Linux 7.1.8 稳定性与 DWARF4 | **完成** | `linx64` `7.1.8-linx`（`0001..0005`）原生 DWARF4；`make attempt-merge-test` **4/4**；`make kernel-selftests-test` **4/4**；`make stability-test` **3/3** |
| LFS 13.1-systemd 全生态包闭环（五架构） | **100% 有效** | 五目标 `make systemd-boot-test` **20/20**；`make lfs-ecosystem-test` **50/50**；包完整度 **73/87（83.9%，有效覆盖率 100.0%，73/73）** |
| L4 独立虚拟磁盘引导（五架构） | **5×L4** | 主流四架构纯源码 EDK2 / OpenSBI 1.8.1 + GRUB 2.14 GPT 根盘；`linx64` QEMU 11.2.0 `virt` MBR 磁盘引导 ROM；`make matrix` & `make verify-evidence` PASS |
