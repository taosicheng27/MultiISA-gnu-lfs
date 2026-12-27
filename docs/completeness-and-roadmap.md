<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 项目完成度评估与后续技术演进路线图（V1.1.0）

- **评估基线**：[`V1.1.0`](../VERSION)（五指令集统一目录治理 + 五架构统一官方 Linux 7.1.8 内核基线 + 5×L4 独立磁盘引导 + 100% 零二进制纯源码双模式引导 + GDB 18.1 全栈调试 + 15 个 LFS 生态包扩展）
- **配套参考**：[技术状态矩阵](status.md)、[符合性矩阵](conformance-matrix.md)、[LFS 87 包完整度审计](lfs-completeness.md)、[内核与运行时稳定性](stability-kernel-runtime.md)

---

## 1. 总体完成度评估

| 评估维度 | 当前达成度 | 核心证据与边界说明 |
|---|---:|---|
| **五指令集 GNU 工具链 + LFS 13.1-systemd 全栈目标** | **96%–98%** | `linx64`/`x86_64`/`aarch64`/`riscv64`/`loongarch64` 全部完成 31/31 阶段、达成 **5×L4**；五目标 `systemd-boot` **20/20**、`gdbserver` **13/13**；双模式 100% 纯源码引导闭环 |
| **LinxISA `v0.58.6` 标量 Linux 软件栈** | **92%–96%** | 773 指令形式 JSON 生成器与全形式 GNU/LLVM 差分（GNU 侧 0 差异）、块化重组、跳转表、SSR 0 TLS、`static-pie`、C++17 异常展开、GDB 软件单步与内核 DWARF4 全部闭环 |
| **LinxISA 全架构扩展生态（Vector / Tile / PTO / `v0.59.2`）** | **45%–55%** | `gas` 已支持 `--profile=0.59.2` 拒绝全部 193 个废弃形式（**9/9**）；但 GCC 尚聚焦标量软浮点 Linux ABI，未生成 Vector/Tile/PTO 指令，`v0.59.2` 全链路 ELF Note 迁移留作后续演进 |
| **物理板卡与真实硬件 BSP 适配** | **35%–45%** | 当前五目标 L4 均在 QEMU 系统模拟器（纯源码 EDK2/OpenSBI UEFI 或 `virt` 磁盘引导 ROM）上完成验证，尚未在物理开发板上完成板级 BSP 与外设驱动实测 |

---

## 2. 子系统分项成熟度

| 子系统 | 当前状态 | 量化验证指标 | 成熟度 |
|---|---|---|---|
| 双模式零二进制纯源码引导 | 8 个锁定 Commit 仓库 + 61 个 SHA-256 纯源码包 | 5-ISA LLVM + 10×QEMU + SeaBIOS/OpenSBI/EDK2 + GRUB 2.14 全源码构建；`make static-check` 0 警告 | **100%** |
| LinxISA `v0.58.6` 编码与 Binutils 2.47 | 773 反汇编 + 764 汇编模板 + 184B PTO Note | `make binutils-test` **25/25**；`make isa-forms-test` 769/773 反汇编匹配（0 GNU diff）；`make isa-profile-test` **9/9** | **96%–98%** |
| GCC 16.2.0 `linx64` C/C++ 后端 | 块化 pass、64 位块跳转表、TLS、DWARF EH | `make gcc-test` **31/31**；`make tls-test` **11/11**；`make cxx-eh-test` **3/3** | **88%–92%** |
| glibc 2.44 `linx64` 标准库与加载器 | 静态、共享、PIE、`rcrt1.o` `static-pie`、TLS | `make dynamic-test` **3/3**；`make static-pie-test` **5/5**；`make pto-note-test` **26/26** | **90%–95%** |
| GDB 18.1 + QEMU `gdbstub` 调试栈 | 宿主机 `gdb-multiarch`、`gdbserver`、客户机原生 `gdb` | `make gdb-test` **10/10**；`make qemu-gdbstub-test` **3/3**；五目标 `make gdbserver-test` **13/13** | **88%–92%** |
| Linux 内核与系统运行时稳定性 | 五架构统一官方 `Linux 7.1.8`（`linx64`：`7.1.8-linx` 含 `attempt_merge` 修复） | `make kernel-selftests-test` **4/4**；`make attempt-merge-test` **4/4**；`make stability-test` **3/3** | **92%–95%** |
| LFS 13.1-systemd 系统与生态完整度 | 56/87 官方包已安装（有效覆盖率 **76.7%**，56/73） | 五目标 `make systemd-boot-test` **20/20**；`make lfs-ecosystem-test` **26/26**；`make verify-evidence` PASS | **77%–85%** |

---

## 3. 已知技术缺口与后续研究路线

### 3.1 近期演进（工具链与包完整度）
1. **交叉构建 Python 3.14 / Perl 5.44 与 `libffi` `linx64` 移植**：
   - 为 `libffi 3.8.0` 实现 `linx64` `ffi_call` / `ffi_closure` 汇编与 ABI 层，并在引导底座中提供宿主机同版本构建 Python/Perl，从而解锁剩余 13 个 `blocked` 的 LFS Python/Perl 生态包（可将 LFS 有效覆盖率从 76.7% 提升至 94%+）。
2. **`linx64` 动态库 General-Dynamic / Local-Dynamic TLS 与硬浮点扩展**：
   - 在现有 `local-exec` / `initial-exec` TLS 基础上补齐 `__tls_get_addr` GD/LD 重定位模型及 `fenv` / IEEE 硬浮点寄存器调用约定。
3. **LinxISA `v0.59.2` 全链路 Profile 切换**：
   - 将当前 `gas --profile=0.59.2` 扩展为贯穿 `gas` / `ld` `.note.pto.isa` / `glibc` `dl-prop.h` / Linux 内核 `binfmt_elf` 的双版本可选 Profile。

### 3.2 中长期演进（多核、硬件固件与异构计算）
1. **`linx64` SMP 多核与 IPI 中断模型**：
   - 在 QEMU `hw/linx/virt.c` 中完善多核 FDT `cpu@N` 描述与核间中断（IPI）控制器建模，打通 Linux `arch/linx` `CONFIG_SMP=y` 多核调度与 KGDB 多核联调（当前单核能力评估详见 [`stability-kernel-runtime.md`](stability-kernel-runtime.md)）。
2. **LinxISA UEFI / OpenSBI 类引导固件与物理板卡 BSP**：
   - 为 `arch/linx` 增加 PE/COFF EFI stub 与 `CONFIG_EFI=y`，探索 OpenSBI / EDK2 或 U-Boot 的 `linx64` 架构移植，并与真实 FPGA / SoC 开发板外设驱动对接。
3. **Vector / Tile / PTO 协处理生态互操作**：
   - 建立 GNU 标量 Linux 用户态运行时与 LLVM/PTO 向量及张量内核之间的 ABI 互操作测试集与自动化回归看板。
