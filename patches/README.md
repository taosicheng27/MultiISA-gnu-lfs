<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 补丁栈分层与规范说明（V1.1.0）

`MultiISA-gnu-lfs` 将所有上游源码扩展补丁按“引导底座 / 目标架构专属 / 跨架构通用”分为三层管理（共 36 个补丁），全部采用标准 `git format-patch` 格式（含 `From:`、`Date:`、`Subject:`、`Signed-off-by:` 与 `---`）。LFS 阶段脚本按 **`patches/targets/<target>/<component>` → `patches/common/<component>`** 顺序幂等应用：

## 1. 引导底座补丁（`patches/bootstrap/`）

- `patches/bootstrap/llvm/`：针对 `LinxISA/llvm-project`（Commit `3d79447f`）的源码补丁：
  - `0001-lld-linx-reloc-fixes.patch`：修复 LLD 对 LinxISA 重定位的处理；
  - `0002-linx-mc-asm-info-dwarf-debug.patch`：在 `LinxISAMCAsmInfo.cpp` 中开启 `SupportsDebugInformation = true`，使源码构建的 `clang-23` 原生支持 `-g -gdwarf-4` 调试段输出（替代二进制后处理）。
- `patches/bootstrap/musl/`：
  - `0001-linx-musl-pto-0.58.6.patch`：对齐 musl `.note.pto.isa` 至 `0.58.6`。

## 2. 五指令集共享构建补丁（`patches/common/`）

面向 `x86_64`、`aarch64`、`riscv64`、`loongarch64`、`linx64` 五架构共用的跨架构构建修正（共 3 个补丁）：
- `patches/common/gcc/0001-libstdcxx-ignore-newlib-on-linux.patch`：防止 Linux 目标的 `libstdc++-v3` 继承 pass1 的 `--with-newlib` 而误选 `os/newlib` 头文件。
- `patches/common/glibc/0001-static-build-headers.patch`：保证第 5 章静态 glibc 2.44 构建期头文件与桩顺序自洽。
- `patches/common/systemd/0001-meson-skip-unused-symbols-test.patch`：离线交叉构建 `systemd 261.2` 时跳过宿主环境不适用符号检查。

## 3. 目标架构专属补丁（`patches/targets/<target>/`）

- `patches/targets/{x86_64,aarch64,riscv64,loongarch64}/`：主流四架构由上游 GNU 工具链与 Linux 7.1.8 原生支持，**0 架构补丁**（仅含说明文档）。
- `patches/targets/linx64/`（共 30 个规范化补丁）：
  - `binutils/0001-linx-port.patch`：Binutils 2.47 `linx64` 移植（773 反汇编规则 + 764 `gas` 汇编模板 + `--profile=0.58|0.59.2` + 184B PTO Note）；
  - `gcc/0001..0003-*.patch`：GCC 16.2.0 `linx64` 后端、`linx-blockify.cc` 块化重组、共享库 `-lc` specs、64 位 PC-relative 块跳转表及 SSR 0 原生 `local-exec`/`initial-exec` TLS；
  - `glibc/0001..0004-*.patch`：glibc 2.44 `sysdeps/linx` 架构层、固定 5 参数 `prctl`、`SA_RESTORER` 信号恢复桩及 `SUPPORT_STATIC_PIE` / `rcrt1.o` 静态 PIE 自重定位；
  - `gdb/0001..0005-*.patch`：GDB 18.1 `linx64` 全栈支持（BFD/opcodes、`linx-tdep`/`linx-linux-tdep`、`gdbserver`、客户机原生 `linx-linux-nat` 及块结构 ISA 软件单步 `get_next_pcs`）；
  - `kernel-7.1.8/0001..0004-*.patch`：基于官方 `linux-7.1.8.tar.xz` 的 LinxISA 64 位架构移植与发行版化（`0001` `arch/linx` 架构层、`linx_lfs_defconfig` DWARF4、25 寄存器 `ptrace` + `NT_LINX_BLOCKSTATE`、禁用 MachineSink；`0002` timer/irqchip/`linx_virt_uart` 驱动与纯源码 `initramfs` 构建源码；`0003` Kconfig/Makefile/UAPI/`EM_LINXISA` 与 `LINX_SEXT_RETURN`；`0004` `.note.pto.isa` `0.58.6` 校验、`blk-merge` `discard_mergable` 缓存及 32 位负返回符号扩展规避）；
  - `qemu/0000..0009-*.patch`：QEMU 10.2.50 `linx64-linux-user` 离线无异构 blob 构建支持、信号蹦床 `a7`、跨页非故障 look-ahead、IRQ `ICALL` 目标保留、任务切换块快照、零大小 TB 防护、`gdbstub`（`0006..0008`）及 `virt` 内置 MBR 分区 1 裸 ELF 内核磁盘引导 ROM（`0009`，支撑 L4 独立磁盘启动）；
  - `libcap/0001-*.patch`、`systemd/0001..0002-*.patch`：`libcap` 2.78 与 `systemd` 261.2 `linx64` 架构定义及 `DT_STRTAB` 偏移修正补丁。
