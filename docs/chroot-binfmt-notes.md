<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# `binfmt_misc` + `chroot` 无特权动态执行环境技术说明（V1.0.0）

- **适用版本**：[`V1.0.0`](../VERSION)
- **核心脚本**：[`scripts/lfs/stages/chapter07-chroot.sh`](../scripts/lfs/stages/chapter07-chroot.sh)、[`scripts/install-binfmt.sh`](../scripts/install-binfmt.sh)、[`scripts/build-qemu-static.sh`](../scripts/build-qemu-static.sh)、[`tests/test-chroot-dynamic.sh`](../tests/test-chroot-dynamic.sh)

本文说明在宿主机 `chroot` 根文件系统环境中，通过 Linux `binfmt_misc` 与纯源码构建的静态用户态模拟器 `qemu-linx64`（`build/targets/linx64/host/qemu-static/qemu-linx64`）透明执行 `linx64` 静态/动态 ELF 二进制、目标端原生 GCC/GDB/Vim 工具及多进程信号控制流的实现机制。

---

## 1. 自动化回归覆盖与双模式权限适配

- **回归测试入口**：`make chroot-test`（执行 `tests/test-chroot-dynamic.sh`，共 **9 项核心断言**）：
  1. `chroot` 内静态 `linx64` ELF 直接透明执行（`rc=0`）；
  2. `chroot` 内动态 PIE 程序执行（`rc=42`，覆盖 `SIGUSR1` 信号处理返回、`fork`、`pipe` 与 `waitpid`）；
  3. `chroot` 内目标架构 `/usr/bin/bash` 执行命令替换与管道（验证子进程信号帧恢复）；
  4. `chroot` 内运行 `ldd` 解析动态共享库依赖（`/lib/libc.so.6` 与 `/lib/ld-linux-linx64.so.1`）；
  5. `chroot` 内目标机原生 `/usr/bin/gcc` / `/usr/bin/g++`（`--sysroot=/`）现场编译并运行 C 与 C++17 动态可执行文件；
  6. `chroot` 内目标机原生 `/usr/bin/gdb --version`、`/usr/bin/vim --version` 等核心开发工具透明运行验证。
- **双模式命名空间适配**（`scripts/install-binfmt.sh`）：
  - **非特权隔离模式（默认推荐）**：在普通用户无 `sudo` 环境下，通过 `unshare -Ur -m -p -f --mount-proc` 创建私有 user / mount / pid namespace 并挂载独立 `binfmt_misc` 实例完成注册与 `chroot` 执行，零宿主机全局状态污染；
  - **系统级全局模式**：在 root 终端下支持向宿主机 `/proc/sys/fs/binfmt_misc/register` 注册全局 `qemu-linx64` 解释器。

---

## 2. 关键技术设计要点

### 2.1 `binfmt_misc` 20 字节 ELF64 Magic 原样写入

Linux 内核 `/proc/sys/fs/binfmt_misc/register` 由内核 `string_unescape_inplace()` 解析 `\xNN` 转义序列。注册脚本使用 `printf '%s\n' "$ENTRY"` 原样写入（避免 `printf '%b'` 在首个 `\x00` 字节处提前截断），确保完整的 20 字节 `linx64` ELF64 小端标识（`e_machine = 0x00e9`）：

```text
7f454c460201010000000000000000000200e900
```

被内核精确匹配，绝不干扰宿主机 `x86_64` 或其余架构 ELF 的正常执行。

### 2.2 QEMU `linux-user` 信号恢复蹦床（`sigtramp`）寄存器契约

LinxISA Linux 系统调用 ABI 规定由 **`a7`** 寄存器传递系统调用号（与内核 `arch/linx/kernel/entry.S` 及 vDSO `__vdso_rt_sigreturn` 一致）。QEMU `linux-user/linx/signal.c:setup_sigtramp()` 构造用户态信号返回蹦床时将 `__NR_rt_sigreturn`（139）写入 `a7`：

```asm
BSTART.SYS
addi  a7, zero, 139   # 编码 0x08b00495：设置 a7 = __NR_rt_sigreturn
acrc  SCT_SYS
C.BSTOP
```

该修正固化于 [`patches/targets/linx64/qemu/0001-linux-user-sigtramp-a7.patch`](../patches/targets/linx64/qemu/0001-linux-user-sigtramp-a7.patch)，由 `scripts/build-qemu-static.sh` 自动应用并构建 `build/targets/linx64/host/qemu-static/qemu-linx64`。

---

## 3. 复现命令

```bash
cd "$WORKSPACE"
make qemu-static
make chroot-test
bash scripts/install-binfmt.sh --install --test
```
