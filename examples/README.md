<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 最小用户态示例（Examples）

本目录提供最小可运行的 C / C++17 用户态验证示例，均采用 `BSD-3-Clause` 许可，不含任何宿主机绝对路径，供快速验证五指令集（默认 `linx64-unknown-linux-gnu`）交叉编译、动静态链接、C++ 跨帧异常展开与 QEMU 用户态执行链路。

## 1. `hello.c`（C 静态与 PIE 动态链接验证）

```bash
LFS_TARGET_NAME=linx64 source scripts/lfs/00-env.sh

# 静态链接（亦可直接运行 make demos TARGET=linx64 生成 out/targets/linx64/demos/hello）
"$LFS_TGT-gcc" -static examples/hello.c -o "$TMP_ROOT/hello-static"
"$QEMU_USER" "$TMP_ROOT/hello-static"

# PIE 动态链接（依赖已构建的共享 glibc 与目标动态加载器）
"$LFS_TGT-gcc" -fPIE -pie examples/hello.c -o "$TMP_ROOT/hello-pie"
"$QEMU_USER" -L "$LFS" "$TMP_ROOT/hello-pie"
```

预期输出：`hello linx`。

## 2. `cxx_eh.cpp`（C++17 STL + RAII + 跨帧异常展开验证）

```bash
LFS_TARGET_NAME=linx64 source scripts/lfs/00-env.sh

# 宿主机交叉编译器静态链接验证
"$LFS_TGT-g++" -static -O2 examples/cxx_eh.cpp -o "$TMP_ROOT/cxx_eh-static"
"$QEMU_USER" "$TMP_ROOT/cxx_eh-static"

# 目标机原生阶段二编译器（/usr/bin/g++，启用 --enable-shared）支持静态与 PIE 动态链接（可在 chroot 或 QEMU 客户机内执行）
# g++ -O2 -fPIE -pie examples/cxx_eh.cpp -o /tmp/cxx_eh-pie && /tmp/cxx_eh-pie
```

预期输出依次包含 `tag:linx`、`guard:inner`、`caught:linx-eh`、`guard:outer` 与 `OK`。
