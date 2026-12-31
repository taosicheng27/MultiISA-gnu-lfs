<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 项目完成度评估与后续技术演进路线图（V1.2.0）

- **评估基线**：[`V1.2.0`](../VERSION)（五指令集声明式 ISA 配置管理 + 统一官方 Linux 7.1.8 & QEMU 11.2.0 + 5×L4 独立磁盘引导 + 100% 零二进制纯源码双模式引导 + GDB 18.1 全栈调试 + LFS 13.1-systemd 有效软件包 **100% 全闭环**）
- **配套参考**：[技术状态矩阵](status.md)、[符合性矩阵](conformance-matrix.md)、[LFS 87 包完整度审计](lfs-completeness.md)、[内核与运行时稳定性](stability-kernel-runtime.md)

---

## 1. 总体完成度评估

| 评估维度 | 当前达成度 | 核心证据与边界说明 |
|---|---:|---|
| **五指令集 GNU 工具链 + LFS 13.1-systemd 全栈目标** | **98%–99%** | `linx64`/`x86_64`/`aarch64`/`riscv64`/`loongarch64` 全部完成 31/31 阶段、达成 **5×L4**、L0–L4 ISA 覆盖度 **100%**；有效 LFS 官方包 **73/73（100%）**；五目标 `systemd-boot` **20/20**、`lfs-ecosystem` **50/50**、`gdbserver` **13/13** |
| **LinxISA `v0.58.6` 标量 Linux 软件栈** | **95%–98%** | 773 指令形式 JSON 生成器与全形式 GNU/LLVM 差分（GNU 侧 0 差异）、块化重组、跳转表、SSR 0 TLS、`static-pie`、C++17 异常展开、`libffi` 闭包、Perl/Python `_ctypes`、GDB 单步与内核 DWARF4 全部闭环 |
| **LinxISA 全架构扩展生态（Vector / Tile / PTO / `v0.59.2`）** | **45%–55%** | `gas` 已支持 `--profile=0.59.2` 拒绝全部 193 个废弃形式（**9/9**）；GCC 当前聚焦标量软浮点 Linux ABI，尚未生成 Vector/Tile/PTO 指令，`v0.59.2` 全链路 ELF Note 迁移留作后续演进 |
| **物理板卡与真实硬件 BSP 适配** | **35%–45%** | 当前五目标 L4 均在统一 QEMU 11.2.0 系统模拟器（纯源码 EDK2 / OpenSBI `v1.8.1` UEFI 或 `virt` 磁盘引导 ROM）上完成验证，尚未在物理开发板上完成板级 BSP 与外设驱动实测 |

---

## 2. 子系统分项成熟度

| 子系统 | 当前状态 | 量化验证指标 | 成熟度 |
|---|---|---|---|
| 双模式零二进制纯源码引导 | 6 个锁定 Commit 仓库 + 76 个 SHA-256 纯源码包 | 5-ISA LLVM + 统一 QEMU 11.2.0 + SeaBIOS/OpenSBI 1.8.1/EDK2 + GRUB 2.14 全源码构建；`make static-check` 0 警告 | **100%** |
| 五架构声明式 ISA 配置管理 | `config/isa/<isa>/` 模块化 TOML + 指令/评估 TSV | `make isa-config-check` 0 警告；`make isa-coverage` 五架构 L0–L4 覆盖率 **100%** | **100%** |
| LinxISA `v0.58.6` 编码与 Binutils 2.47 | 773 反汇编 + 764 汇编模板 + 184B PTO Note | `make binutils-test` **25/25**；`make isa-forms-test` 769/773 反汇编匹配（0 GNU diff）；`make isa-profile-test` **9/9** | **96%–98%** |
| GCC 16.2.0 `linx64` C/C++ 后端 | 块化 pass、64 位块跳转表、TLS、DWARF EH | `make gcc-test` **31/31**；`make tls-test` **11/11**；`make cxx-eh-test` **3/3** | **88%–92%** |
| glibc 2.44 & `libffi 3.8.0` `linx64` | 静态、共享、PIE、`rcrt1.o` `static-pie`、TLS、`ffi_closure` | `make dynamic-test` **3/3**；`make static-pie-test` **7/7**；`make pto-note-test` **26/26**；`make chroot-test` **9/9** | **92%–96%** |
| GDB 18.1 + 统一 QEMU 11.2.0 调试与模拟 | 宿主机 `gdb-multiarch`、`gdbserver`、客户机原生 `gdb`、`0001..0008` | `make gdb-test` **10/10**；`make qemu-gdbstub-test` **3/3**；五目标 `make gdbserver-test` **13/13**；`make qemu-paths-test` **4/4** | **90%–95%** |
| Linux 内核与系统运行时稳定性 | 五架构统一官方 `Linux 7.1.8`（`linx64`：`7.1.8-linx` `0001..0005`） | `make kernel-selftests-test` **4/4**；`make attempt-merge-test` **4/4**；`make stability-test` **3/3** | **92%–95%** |
| LFS 13.1-systemd 系统与生态完整度 | **73/87** 官方包已安装（有效覆盖率 **100.0%**，73/73，`blocked=0`，`missing=0`） | 五目标 `make systemd-boot-test` **20/20**；`make lfs-ecosystem-test` **50/50**；`make verify-evidence` PASS | **100%（有效集）** |

---

## 3. 已知技术缺口与后续研究路线

### 3.1 近期演进（工具链 ABI 深化与多版本 Profile）
1. **`linx64` 动态库 General-Dynamic / Local-Dynamic TLS 与硬浮点扩展**：
   - 在现有 `local-exec` / `initial-exec` TLS 基础上补齐 `__tls_get_addr` GD/LD 重定位模型及 `fenv` / IEEE 硬浮点寄存器调用约定、16B `long double` 支持。
2. **LinxISA `v0.59.2` 全链路 Profile 切换**：
   - 将当前 `gas --profile=0.59.2` 扩展为贯穿 `gas` / `ld` `.note.pto.isa` / `glibc` `dl-prop.h` / Linux 内核 `binfmt_elf` 的双版本可选 Profile。
3. **Linx 内核与 QEMU 冷启动长稳深挖**：
   - 在 `0008-linx-irq-ipending-atomic.patch` 与 `qemu-boot-retry.sh` 有界重试治理基础上，继续排查偶发冷启动早期停顿与 `kmem_cache_free` 间歇性内核路径。

### 3.2 中长期演进（多核、硬件固件与异构计算）
1. **`linx64` SMP 多核与 IPI 中断模型**：
   - 在 QEMU `hw/linx/virt.c` 中完善多核 FDT `cpu@N` 描述与核间中断（IPI）控制器建模，打通 Linux `arch/linx` `CONFIG_SMP=y` 多核调度与 KGDB 多核联调（详见 [`stability-kernel-runtime.md`](stability-kernel-runtime.md)）。
2. **LinxISA UEFI / OpenSBI 类引导固件与物理板卡 BSP**：
   - 为 `arch/linx` 增加 PE/COFF EFI stub 与 `CONFIG_EFI=y`，探索 OpenSBI / EDK2 或 U-Boot 的 `linx64` 架构移植，并与真实 FPGA / SoC 开发板外设驱动对接。
3. **Vector / Tile / PTO 协处理生态互操作**：
   - 建立 GNU 标量 Linux 用户态运行时与 LLVM/PTO 向量及张量内核之间的 ABI 互操作测试集与自动化回归看板。
