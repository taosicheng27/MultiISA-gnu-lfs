<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# patches/targets/linx64

`linx64`（64 位块结构 LinxISA）目标架构专属补丁目录（按组件分目录，共 30 个标准 `git format-patch` 补丁）：
涵盖 `binutils`（1）、`gcc`（3）、`gdb`（5）、`glibc`（4）、`kernel-7.1.8`（4：`0001..0004`）、`libcap`（1）、`qemu`（10：`0000..0009`）与 `systemd`（2）。
补丁应用顺序：`patches/targets/linx64/<component>` -> `patches/common/<component>`。
