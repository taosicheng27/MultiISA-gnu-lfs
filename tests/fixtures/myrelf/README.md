<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->

# Standalone ELF64 / DWARF / CRT Regression Fixture (`myrelf`)

本目录存放独立单文件 ELF64 / DWARF / CRT 构造与析构回归测试夹具 [`myrelf.c`](myrelf.c)，仅供 [`tests/test-myrelf.sh`](../../test-myrelf.sh)（`make elf-test`）在五指令集四种链接模式（`-pie`、`-no-pie`、`-static`、`-static-pie`）下作为**独立测试负载进程**编译并运行验证。

## 分层许可证与隔离边界说明

- **许可证标识**：`GPL-3.0-or-later`
- **第三方溯源与兼容性**：
  - 包含派生自 GNU Binutils（`binutils/dwarf.c`、`include/elf/{external,internal}.h`，`GPL-3.0-or-later`）及 GNU C Library（`<elf.h>`，`LGPL-2.1-or-later`）的 DWARF LEB128 与 ELF Note 结构参考实现（`Copyright (C) Free Software Foundation, Inc.`）；
  - 包含派生自 Android AOSP Dalvik（`libdex/Leb128.h`，`Apache-2.0`）的变长整数解码片段（`Copyright (C) 2008 The Android Open Source Project`），依据 Apache-2.0 与 GPLv3 的单向兼容条款组合分发（标准文本见 [`LICENSES/Apache-2.0.txt`](../../../LICENSES/Apache-2.0.txt) 与 [`LICENSES/GPL-3.0-or-later.txt`](../../../LICENSES/GPL-3.0-or-later.txt)）。
- **隔离边界**：本文件为纯测试输入夹具，不与仓库内任何 `BSD-3-Clause` 构建脚本、代码生成工具发生链接，亦不安装至交付工具链或目标根文件系统镜像中。
