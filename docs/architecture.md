<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 项目组件体系与代码架构（V1.2.0）

- **适用版本**：[`V1.2.0`](../VERSION)
- **范围**：`$WORKSPACE` 仓库工程本体、只读纯源码引导基线、五指令集构建编排、核心移植模块、24 套回归验证与双层发布体系
- **配套调用树**：完整重编译与全量测试调用关系详见 [`rebuild-test-process.md`](rebuild-test-process.md)

本文从“组件体系”和“代码架构”两个视角描述项目：前者回答系统由哪些组件组成、边界和依赖是什么；后者回答代码如何组织、构建/生成/测试/发布链路如何协作。

---

## 1. 总体架构

### 1.1 分层视图

```text
┌──────────────────────────────────────────────────────────────────────┐
│  发布与运维层                                                        │
│  V1.2.0 双层路径中性归档（make release-deps / make release）与 L4 证据 │
├──────────────────────────────────────────────────────────────────────┤
│  验证与 CI 层                                                        │
│  tests/test-*.sh（24 套） scripts/ci.sh  scripts/conformance-matrix.sh│
│  五目标回归 / 系统启动 / 调试链路 / L4 根盘 / 773 指令形式差分        │
├──────────────────────────────────────────────────────────────────────┤
│  构建产物层（五目标隔离）                                            │
│  build/targets/<t>/{lfs,lfs-build,lfs-stamps,host}                   │
│  out/targets/<t>/、images/targets/<t>/lfs-<t>{,-disk}.img            │
├──────────────────────────────────────────────────────────────────────┤
│  构建编排与生成层                                                    │
│  scripts/lfs/run-lfs.sh + 32 个阶段脚本（31 阶段 + UEFI 分派）       │
│  scripts/build-*.sh  tools/gen_linx_*.py  tools/isa_form_diff.py     │
├──────────────────────────────────────────────────────────────────────┤
│  移植与补丁层                                                        │
│  patches/{bootstrap,common,targets/<t>}/（共 37 个标准补丁）          │
│  src/targets/<t>/{binutils,gcc,glibc,gdb,linux,qemu-11.2.0}            │
├──────────────────────────────────────────────────────────────────────┤
│  只读基线与源码池层（由 ./bootstrap.sh 纯源码构建或 Release 初始化） │
│  vendor/lfs13.1sd/（76 个官方纯源码包，含 GRUB 2.14 / GDB 18.1）      │
│  vendor/firmware/（纯源码构建的 SeaBIOS / OpenSBI v1.8.1 / EDK2 UEFI）  │
│  vendor/{llvm,qemu,kernel,isa,musl,hello}                            │
└──────────────────────────────────────────────────────────────────────┘
```

### 1.2 核心设计原则

1. **上游源码 + 补丁叠加**：GNU binutils/GCC/glibc、GDB、QEMU、内核均以只读源码包/基线为输入，Linx 支持集中在 `patches/`，不 fork 上游文件树。
2. **只读基线不可改**：`vendor/` 与 `vendor/lfs13.1sd/` 只作为输入；需要修改时复制到 `src/` 或 `build/` 工作树。
3. **机器可读 ISA 目录驱动**：`vendor/isa/linxisa-v0.58.json` 是 opcode 表、反汇编器、汇编模板和形式差分测试的统一数据源。
4. **GNU 与 LLVM 双轨**：GNU 工具链是核心交付主体；`vendor/llvm` 作为指令编码、反汇编、ABI 和链接行为的对照基准（oracle）。
5. **幂等阶段构建**：LFS 阶段按 stamp 跳过已完成步骤；每个包/阶段脚本可重复执行、失败可定位。
6. **强约束环境护栏**：工作区边界隔离、联网源码 SHA-256/Commit 锁定且严禁二进制包、官方纯源码叠加补丁、自适应受控并发与 `$WORKSPACE/tmp` 临时目录隔离，通过 `config/versions.env`、`scripts/00-env.sh` 与 `scripts/check-policy.sh` 强制校验。
7. **以 QEMU 为当前验证平台**：用户态与系统态均在 QEMU Linx 上运行；kernel/image/debug 链路围绕 QEMU `virt` 机器建模。

### 1.3 组件依赖关系

```text
linxisa-v0.58.json
   │
   ├── tools/gen_linx_isa.py ──► out/linx-isa-summary.json / linx-opcodes.json
   │
   ├── tools/gen_linx_binutils.py ──► binutils 生成表（opc/dis/asm/note）
   │        │
   │        ▼
   │   scripts/build-binutils.sh ──► out/targets/linx64/binutils/bin/linx64-*-{as,ld,objdump,...}
   │
   └── tools/isa_form_diff.py ──► 773 指令形式 GNU / LLVM 逐条编码反汇编差分

lfs13.1sd/*.tar.* + patches/{common,targets/<t>}/gcc/*.patch
   │
   ▼
chapter05-gcc-pass1 → chapter06-gcc-pass2 → build/targets/<t>/lfs/tools/bin/<t>-gcc
   │                              │
   │                              └──► build/targets/<t>/lfs/tools/bin/<t>-g++ / libstdc++

lfs13.1sd/glibc-2.44.tar.xz + patches/{common,targets/<t>}/glibc/*.patch
   │
   ▼
chapter05-glibc (static) → chapter06-glibc-shared (shared + static-pie)
   │
   ▼
build/targets/<t>/lfs/lib/{libc.so.6,ld-*.so.1} + crt*.o
   │
   ▼
chapter08-system (systemd/dbus/network/login/vim/psmisc + 15 个生态包)
   │
   ▼
chapter10-kernel (五架构统一 Linux 7.1.8；linx64: 7.1.8-linx + patches/targets/linx64/kernel-7.1.8/*)
   │
   ▼
chapter10-image → chapter11-diskboot (L4 独立根盘启动)
   │
   ▼
images/targets/<t>/lfs-<t>.img & images/targets/<t>/lfs-<t>-disk.img

vendor/qemu + patches/targets/linx64/qemu/*.patch
   │
   ▼
build/targets/linx64/host/qemu-static/qemu-linx64 & qemu-system-gtk/qemu-system-linx64
   │
   ├── QEMU user: qemu -L build/targets/<t>/lfs <target-bin>
   └── QEMU system: -kernel vmlinux + virtio-blk root image
```

---

## 2. 组件体系

### 2.1 只读基线与源码池

| 路径 | 内容 | 角色 |
|---|---|---|
| `vendor/lfs13.1sd/` | 76 个官方纯源码压缩包 | GNU/LFS/GRUB/GDB 源码唯一来源；含核心池、20 个扩展生态包、Perl 5.44.0 / Python 3.14.7 全打包栈、Linux 7.1.8、QEMU 11.2.0、GRUB 2.14 与 GDB 18.1 |
| `vendor/llvm/` | 5 后端 LLVM/Clang 23（含 `patches/bootstrap/llvm/0001..0002` 原生 DWARF4 支持） | `LLVM_BIN=$BASELINE/llvm/bin`，构建 QEMU vDSO、Linx 内核与 ISA 差分 oracle |
| `vendor/qemu/` | 10 个纯源码构建的 QEMU 模拟器（5×`softmmu` + 5×`linux-user`）及 `model/linx` | 五架构用户态与系统态执行基线 |
| `vendor/firmware/` | 纯源码构建的 SeaBIOS、OpenSBI `v1.8.1` 与四架构 TianoCore EDK2 UEFI 固件 | 主流四架构系统启动与 L4 独立磁盘 UEFI 引导固件 |
| `vendor/kernel/` | 基线 `vmlinux`、`config-linx-fixed`、initramfs | 内核 ABI 与启动模型参考；发行内核由 `src/targets/linx64/linux-7.1.8-linx` 构建 |
| `vendor/isa/linxisa-v0.58.json` | v0.58.6 机读 ISA 目录（773 forms） | 生成器与形式差分的权威数据源 |
| `vendor/musl/` | musl `libc.a` | 引导阶段静态验证库（主系统使用 glibc 2.44） |
| `vendor/hello/` | `hello-linx64.elf` | 引导冒烟 ELF |

### 2.2 GNU 工具链组件

| 组件 | 版本 | 代码/补丁 | 关键模块 |
|---|---|---|---|
| binutils | 2.47 | `patches/targets/linx64/binutils/0001-linx-port.patch` | BFD `elf64-linx.c`、gas `tc-linx.c`、ld emulation、opcodes 生成表、`config.sub` linx64 |
| GCC | 16.2.0 | `patches/common/gcc/0001` + `patches/targets/linx64/gcc/0001..0003` | `gcc/config/linx/*`、块化 pass、跳转表、local/initial-exec TLS、软浮点 libgcc |
| glibc | 2.44 | `patches/common/glibc/0001` + `patches/targets/linx64/glibc/0001..0004` | `sysdeps/linx/` overlay、动态加载器、TLS、static-pie、PTO note |
| libstdc++ | GCC 16.2.0 | `chapter05-libstdcxx.sh` + GCC 补丁 | 静态 `libstdc++.a`（`-fPIC` 供 static-pie）、C++ 异常/STL |
| GDB | 18.1 | `patches/targets/linx64/gdb/0001..0005` | `gdb/linx-tdep.c`、`gdb/linx-linux-tdep.c`、`gdb/linx-linux-nat.c`、`gdbserver/linux-linx-low.cc` |

#### binutils

- 构建入口：`scripts/build-binutils.sh`。
- 流程：解压源码 → 应用补丁 → 运行 `tools/gen_linx_binutils.py` 生成 opcode/反汇编/汇编表 → configure → 构建 `all-gas all-ld all-binutils all-opcodes all-bfd` → 拷贝到 `out/targets/linx64/binutils/bin/linx64-unknown-linux-gnu-*`。
- `tools/gen_linx_binutils.py` 输出：
  - `include/opcode/linx.h`：结构体与枚举；
  - `gas/config/linx-note.h`：PTO note 身份常量；
  - `opcodes/linx-opc.c`：773 forms 的 mask/match/字段描述；
  - `opcodes/linx-dis.c`：表驱动反汇编；
  - `opcodes/linx-asm.c`：手写 `ASM_TEMPLATES` + 自动派生模板（217 curated + 547 自动派生，最终覆盖 764 forms）。
- `gas/config/tc-linx.c`（补丁内）负责操作数解析/编码、后缀、索引寄存器、`V/W/C/L/N/E/S` 模板、`--profile=0.58|0.59.2` 与 obsolete 拒绝。

#### GCC

- 入口：`scripts/build-gcc.sh`（host `cc1` 回归构建）；完整交叉工具链由 LFS ch5/ch6 阶段构建。
- `gcc/config/linx/` 主要文件职责：

| 文件 | 职责 |
|---|---|
| `linx.h` | 目标宏、寄存器编号 ABI、调用约定、section/TLS/jump-table/specs 定义 |
| `linx.md` | 机器描述、指令模式、prologue/epilogue、调用/返回、跳转表、TLS 模式 |
| `linx.cc` | 地址合法化、常量物化、函数序言/尾声、参数传递、TLS/GOT/PLT、va_arg、section 选择等 |
| `linx-blockify.cc` | `TARGET_MACHINE_DEPENDENT_REORG` pass：按块 ISA 合同插入 `C.BSTART.STD`/`BSTART COND`/`C.BSTART.STD IND` 等块头 |
| `linx.opt` | 目标选项（当前 `msoft-float`，软浮点为唯一模式） |
| `linx-protos.h` | 后端函数声明 |
| `constraints.md` / `predicates.md` | 约束与谓词 |
| `linux.h` | Linux OS ABI 覆盖 |
| `t-linx` | 将 `linx.o`、`linx-blockify.o` 加入构建 |

#### glibc overlay

- 构建入口：`scripts/lfs/stages/chapter05-glibc.sh`（静态）与 `chapter06-glibc-shared.sh`（共享 + static-pie）。
- `sysdeps/linx/` 关键文件：
  - `preconfigure`：`linx64 → machine=linx/linx64`，`base_machine=linx`；
  - `start.c` / `start-pie.c`：C runtime 启动代码，`start-pie.c` 用 hidden `main`/`__libc_start_main` 避免自举前 GOT 引用；
  - `dl-machine.h`/`dl-relocate-ld.h`/`dl-tls.h`/`dl-trampoline.S`：Linx ELF 动态重定位、TLS、PLT trampoline；
  - `nptl/tls.h`、`thread_pointer.h`：TP=SSR 0，`TLS_DTV_AT_TP` 模型；
  - `linx-libc-stubs.c`/`linx-rtld-stubs.c`：早期 libc/rtld 启动桩；
  - `arch-syscall.h`、`bits/*`、`setjmp`/`__longjmp`、string 函数：ABI 与优化例程；
  - `dl-prop.h`：PTO note 身份定义与重定位属性。

### 2.3 LFS 用户态与镜像组件

- 阶段清单：`config/targets/<t>/lfs-stages.tsv`，每目标共 31 个阶段（ch5 5 个、ch6 21 个、ch7 1 个、ch8 1 个、ch10 2 个、ch11 diskboot 1 个）。
- ch5：`binutils-pass1`、`gcc-pass1`、`linux-headers`、`glibc`、`libstdcxx`。
- ch6：`glibc-shared` + 15 个基础包（m4/ncurses/bash/coreutils/diffutils/file/findutils/gawk/grep/gzip/make/patch/sed/tar/xz）+ `binutils-pass2`/`gmp`/`mpfr`/`mpc`/`gcc-pass2`。
- ch7：`chapter07-chroot.sh` 构造 chroot skeleton 并在私有 userns/binfmt_misc 中验证动态二进制。
- ch8：`chapter08-system.sh` 构建依赖链与系统包：
  - `zlib`、`libcap`、`expat`、`pcre2`、`libxcrypt`、`util-linux`、`kmod`、`openssl`（静态+共享）、`systemd` 261.2、`dbus`；
  - `attr`、`acl`、`procps-ng`、`psmisc`、`vim` 9.2.1025、`shadow`、`iproute2`、`inetutils`；
  - 每包独立 stamp（`pkg_done/pkg_mark`），可续跑。
- `rootfs-fix.sh`：systemd 账号/组、`/etc/{fstab,machine-id,hostname,hosts,shadow,securetty,nsswitch.conf,resolv.conf,protocols,services}`、`/sbin/init`/`agetty`/`cc`/`vi` 符号链接、serial-getty 真实登录（root/linx）、D-Bus 目录、networkd `10-eth0.network`/`10-lo.network`、resolved stub DNS 配置、mask journal-flush、`.updated`。
- `rootfs-stage.sh`：从 `build/targets/<t>/lfs` 生成 staging rootfs：
  - 裁剪交叉工具链、文档、locale、`.la` 等；
  - 保留目标 gcc/g++/头文件/静态动态库，strip-debug；
  - 安装目标 `gdb`/`gdbserver`；
  - 执行 `rootfs-fix.sh`，生 hwdb，清理易变目录；
  - PTO note 184B 规范化；
  - 断言关键文件与尺寸预算（当前 1536M）；
  - staging bash 冒烟。
- `chapter10-image.sh`：`fakeroot-tcp -- mke2fs -t ext4 -d <stage_dir>` 生成 4 GiB ext4 根镜像 → `e2fsck`/`debugfs` 断言 → 提取 `libc`/`ld.so` 核验 PTO note → QEMU bash-init 启动冒烟（`snapshot=on`）→ 发布 `images/targets/<t>/lfs-<t>.img` 符号链接。
- `images/targets/<t>/lfs-<t>.img` 是裸 ext4 根文件系统（供 `-kernel` L2/L3 验证）；第 31 阶段 `chapter11-diskboot` 在此基础上封装带分区表与引导内核/纯源码 GRUB EFI 的 L4 独立启动盘 `images/targets/<t>/lfs-<t>-disk.img`。

### 2.4 内核组件

- 工作树：`src/targets/linx64/linux-7.1.8-linx/`，由官方 `vendor/lfs13.1sd/linux-7.1.8.tar.xz` 解包并叠加模块化补丁序列 `patches/targets/linx64/kernel-7.1.8/0001..0005`。
- `arch/linx/` 结构：
  - `boot/`：`loader.S`、`loader.lds.S`、`install.sh`、`Makefile`（镜像/loader 辅助）；
  - `configs/`：`linx_lfs_defconfig`（启用 `systemd` 依赖子系统与 `DWARF4` 调试信息）；
  - `kernel/`：`head.S`（启动/relocate/MMU 初始化）、`entry.S`（trap/syscall/块状态返回/用户进入）、`traps.c`、`irq.c`、`time.c`、`signal.c`、`ptrace.c`、`syscall_table.c`、`cpu.c`/`cpu_ops*.c`、`smp*.c`、`vdso.c` 等；
  - `mm/`：`init.c`、`fault.c`、`pageattr.c`、`tlbflush.c`、`context.c`、`extable.c`；
  - `lib/`：`memset.S`、`uaccess.S`、`delay.c`；
  - `include/asm/`：`block-def.h`、`block_head.h`、`syscall.h`、`ptrace.h`、`ssr.h`、`pgtable*.h`、`uaccess.h`、`unistd.h` 等；
  - `include/uapi/asm/`：`elf.h`、`signal.h`、`sigcontext.h`、`ucontext.h`、`ptrace.h`、`unistd.h`。
- 补丁职责分组（`patches/targets/linx64/kernel-7.1.8/`）：
  - `0001-linx-arch.patch`：`arch/linx/` 64 位架构层、`linx_lfs_defconfig`（含 systemd 选项与 `DWARF4`）、vDSO、页表拆分、25 字 GPR + `NT_LINX_BLOCKSTATE` `ptrace`、syscall 块头重启与 Clang `--disable-machine-sink`；
  - `0002-linx-drivers.patch`：`timer-linx`、`irq-linx-{cpu-,}intc`、`linx_virt_uart` 驱动及 `tools/linxisa/initramfs/` 工具集；
  - `0003-linx-kconfig-build.patch`：Kconfig/Makefile 接入（`LINX_INTC_DRIVER` 与 `SERIAL_EARLYCON` 解耦）、`EM_LINXISA`（`233`）与 `LINX_SEXT_RETURN` 宏；
  - `0004-linx-core-workarounds.patch`：`fs/binfmt_elf.c` `.note.pto.isa`（`0.58.6`）校验、`block/blk-merge.c` `attempt_merge` 写回合并 `discard_mergable` 缓存及 `sbitmap`/`af_unix`/`lockref`/`execveat` i32 负返回符号扩展规避。
- 构建入口：`scripts/lfs/stages/chapter10-kernel.sh`，直接使用 `vendor/llvm/bin/clang`（已通过源码补丁 `patches/bootstrap/llvm/0002` 原生启用 `MCAsmInfo::SupportsDebugInformation`）和 `ARCH=linx O=$LFS_BUILD/kernel-lfs`，验证 `.debug_info`、QEMU proof initrd 到用户态、安装到 `build/targets/linx64/lfs/boot/` 与 `out/targets/linx64/kernel/`。
- LFS 生态扩展：`scripts/lfs/chapter08-extra-packages.sh` 在 `chapter08-system.sh` 末尾按独立 stamp 构建官方 LFS 13.1-systemd 的 15 个生态包（bc/bison/bzip2/e2fsprogs/flex/gdbm/iana-etc/less/lz4/mpdecimal/pkgconf/readline/sqlite/tzdata/zstd）；完整度矩阵与探针见 `config/lfs13.1-systemd-{packages,probes}.tsv`，审计入口 `scripts/lfs-completeness.py`。

### 2.5 QEMU 组件

- 源码工作树：`src/qemu-11.2.0/`（由锁定上游源码叠加 `patches/bootstrap/qemu-11.2.0/0001..0008`）。
- 关键模块：
  - `target/linx/`：`translate.c`（TCG 翻译，含 lookahead/ICALL/块头处理）、`helper.c`/`helper.h`（语义辅助、MMU/原子/TLS/块状态等）、`cpu.c`/`cpu_user.c`/`cpu-param.h`、`insn16/32/48/64.decode`、`linx_opcode_*_gen.h`、`tile_*.c/h`、`gdbstub.c`；
  - `hw/linx/virt.c`：Linx `virt` 机器模型：
    - UART 基址 `0x10000000`；
    - exit 寄存器 `0x10000004`；
    - `virtio-mmio` 4 个槽，基址 `0x30001000`，IRQ 基址 8；
    - 加载 ELF `-kernel`（`load_base=0x10000`），或在未传 `-kernel` 时通过 `0009-linx-disk-boot.patch` 内置 MBR 磁盘引导 ROM 从 `vd0` 分区 1 加载裸 ELF 内核以支撑 L4 独立磁盘启动；
  - `linux-user/`：用户态 `qemu-linx64`，sigtramp/信号返回路径；
  - `system/`：系统态 `qemu-system-linx64`，`-display gtk`、串口控制台 `-serial vc:...`、`-S` gdbstub 等。
- 补丁职责分组：
  - `0000..0001`：`linx64-linux-user` 离线无 blob 构建支持与 `sigtramp` `a7` 修复；
  - `0002..0005`：TB 翻译/ICALL/IRQ 任务上下文/零大小 TB 修复；
  - `0006..0008`：gdbstub、块头断点、调试恢复 PC 与 ICALL 目标修复；
  - `0009`：`virt` 内置 MBR 分区 1 裸 ELF 内核磁盘引导 ROM。
- 构建入口：`scripts/bootstrap/60-build-qemu.sh`（五架构引导模拟器）、`scripts/build-qemu-static.sh`（用户态静态）与 `scripts/build-qemu-system-gtk.sh`（系统态 GTK/无头）。

### 2.6 GDB 与调试组件

| 组件 | 构建脚本 | 产物 | 说明 |
|---|---|---|---|
| host GDB | `scripts/build-gdb.sh` | `out/targets/linx64/gdb/bin/{gdb-multiarch,gdb,linx64-unknown-linux-gnu-gdb}` | `--enable-targets=all`，离线 ELF/DWARF/反汇编/断点测试 |
| 目标 gdbserver | `scripts/build-gdbserver.sh` | `out/targets/<t>/gdbserver/bin/gdbserver` | 交叉编译，guest 内远程调试 |
| 目标原生 GDB | `scripts/build-gdb-target.sh` | `out/targets/linx64/gdb-target/bin/gdb` | PIE，guest 内本地调试；软件 single-step |
| QEMU gdbstub | QEMU 补丁 0006（0001-linx-target-core.patch） | `qemu-linx64 -g` / `qemu-system-linx64 -S` | 25 寄存器 XML、断点、resume PC 处理 |

调试体系分为三条链路：

1. **host GDB + QEMU gdbstub**：GDB 通过 TCP 连接 QEMU，读取内核/用户 ELF/DWARF 与寄存器；
2. **host GDB / target GDB + gdbserver**：gdbserver 在 guest 内用 `ptrace` 跟踪进程/线程，并通过 `NT_PRSTATUS`/`NT_LINX_BLOCKSTATE` 与 /proc 获取块状态；
3. **目标原生 GDB**：在 guest 内直接运行，`linx-linux-nat.c` 通过 ptrace 读写寄存器，`linx-tdep.c` 软件 single-step 根据 blockstate/BPC 解析下一条指令。

### 2.7 ISA 数据与生成器组件

| 工具 | 输入 | 输出/作用 |
|---|---|---|
| `tools/gen_linx_isa.py` | `vendor/isa/linxisa-v0.58.json` | `out/linx-isa-summary.json`、`out/linx-opcodes.json`，校验 JSON 结构/重复 ID/必填字段 |
| `tools/gen_linx_binutils.py` | ISA JSON | binutils `linx.h`、`linx-opc.c`、`linx-dis.c`、`linx-asm.c`、`linx-note.h` |
| `tools/isa_form_diff.py` | ISA JSON + GNU as/objdump + vendor LLVM | 773 forms 合成编码、反汇编/汇编差分、`logs/isa-forms-diff/{summary.json,isa-forms-report.tsv}` |

`isa_form_diff.py` 的分类维度包括 `missing_asm_form`、`disasm_diff`、`asm_diff`、`llvm_asm_fail`、`llvm_decode_fail`、`operand_count/operand_value` 等，回归阈值由 `tests/test-isa-forms.sh` 校验。

### 2.8 质量保障、发布与运维组件

- **测试脚本**：`tests/test-*.sh`（共 24 套），覆盖静态引导等价性、binutils、ISA 全形式/差异、profile、cc1、C++ EH、dynamic、static-pie、TLS、ELF64 自解析、chroot、PTO note、GDB、QEMU gdbstub、gdbserver、系统启动、LFS 生态、内核 selftests、`attempt_merge` 与冷启动稳定性。
- **CI**：`scripts/ci.sh`（`make ci` / `make ci-quick` / `make ci-matrix`），串联策略、五目标冒烟、工具链/用户态/GDB 回归、五目标系统启动与 L4 独立磁盘阶段、`verify-evidence.py`、`lfs-completeness.py` 与 5×L0–L4 符合性矩阵。
- **版本/发布**：当前 `PROJECT_VERSION=V1.2.0`；由 `scripts/make-release.sh` 提供模块化引导依赖归档包（`make release-deps`）与 95 MiB 分卷 `repro` / `target-<arch>` 发布包（`make release`、`make release-verify`，详见 [`release.md`](release.md)）。
- **日志/清理**：`scripts/archive-logs.sh`、`scripts/clean-target.sh`、`scripts/clean-tmp.sh`、`scripts/check-disk-usage.sh`；`scripts/normalize-pto-note.py` / `check-note-identity.py` / `fix-glibc-note.py` 保障 note 一致性。

---

## 3. 代码架构

### 3.1 目录结构与职责

```text
$WORKSPACE/
├── Makefile                  # 顶层统一入口：策略/引导/生成/构建/测试/CI/发布
├── bootstrap.sh              # 双模式零二进制纯源码引导入口
├── config/
│   ├── versions.env          # 版本、相对路径推导、自适应并发、TMP/LOGS 全局变量
│   ├── components.lock       # 全局版本与 6 个上游仓库 40 位 Commit 锁
│   ├── upstream-repos.tsv    # 6 个锁定 Commit 上游 Git 仓库（含 SeaBIOS/OpenSBI/EDK2）
│   ├── external-sources.tsv  # 76 个官方纯源码压缩包 HTTPS + SHA-256 登记表
│   ├── targets/<t>/          # 五目标 target.env / components.lock / lfs-stages.tsv（31 阶段）
│   ├── lfs13.1-systemd-packages.tsv # LFS 13.1-systemd 87 包完整度矩阵
│   ├── lfs13.1-systemd-probes.tsv   # 已安装包 artifact 探针
│   └── other-projects.deny   # 外部目录隔离附加禁止词表
├── patches/                  # bootstrap/ + common/ + targets/<t>/ 三层规范化补丁
├── scripts/
│   ├── 00-env.sh             # 顶层通用环境与工作区隔离护栏
│   ├── bootstrap/*.sh        # 纯源码引导分步构建脚本
│   ├── check-{policy,assets,targets,disk-usage}.sh
│   ├── build-*.sh            # binutils/GCC/QEMU/GDB/GRUB/EDK2 构建脚本
│   ├── lfs/
│   │   ├── 00-env.sh         # LFS 隔离构建环境 + 工具函数
│   │   ├── run-lfs.sh        # 31 阶段幂等调度器
│   │   ├── stages/*.sh       # 32 个阶段脚本（31 阶段 + chapter11-diskboot-uefi.sh）
│   │   ├── chapter08-extra-packages.sh
│   │   ├── rootfs-stage.sh   # staging rootfs 生成
│   │   └── rootfs-fix.sh     # systemd/登录/网络/标准 /etc 文件固化
│   ├── make-release.sh / relocate-workspace.sh
│   └── ci.sh / conformance-matrix.sh / verify-evidence.py / lfs-completeness.py
├── tests/                    # 24 套回归脚本 + ELF64 解析器 + corpus/fixtures
├── tools/                    # ISA/opcodes 生成器与 773 形式差分脚本
├── docs/                     # 架构、构建、引导、目录治理、psABI、L4 与稳定性文档
└── examples/                 # 最小 C / C++17 异常展开示例
```

### 3.2 环境与策略层

- `config/versions.env`：按相对路径自动推导 `WORKSPACE`，统一定义 `LFS_PACKAGES`、`LLVM_BIN`、`QEMU_*`、`ISA_*`、自适应 `JOBS/MAX_JOBS`、`TMP_ROOT`、`LOGS_ROOT` 与上游核心版本。
- `scripts/00-env.sh`（宿主侧构建与测试环境）：加载 `versions.env` 与目标 `target.env`，强制 `TMPDIR/TMP/TEMP` 位于 `$WORKSPACE/tmp`，加载 `qemu-test-lock.sh`。
- `scripts/lfs/00-env.sh`（LFS 阶段隔离环境）：导出 `build/targets/<t>/` 对称目录契约，提供 `extract_tarball`、`lfs_use_config_sub`、`lfs_apply_patches`、`lfs_ensure_kernel_source`。
- `scripts/check-policy.sh`：校验工作区路径隔离、零二进制下载源、SHA-256 格式、37 补丁标准头、FSFE REUSE v3.2 版权/许可证全覆盖与零宿主机路径泄漏。
- `scripts/check-assets.sh`：校验引导基线、76 个源码包完整性与 `.note.pto.isa` 身份一致性（`check-note-identity.py`）。

### 3.3 Makefile 与脚本编排

Makefile 作为薄调度层统一映射所有操作（完整树见 [`rebuild-test-process.md`](rebuild-test-process.md)）：

- 静态与环境门禁：`static-check`、`env-check`、`targets-check`、`assets`、`disk-check`、`note-check`；
- 引导与固件：`bootstrap-source`、`bootstrap-release`、`bootstrap-verify`、`firmware`、`grub-efi`；
- 工具链与模拟器构建：`binutils`、`gcc`、`qemu-static`、`qemu-system-gtk`、`gdb`、`gdb-target`、`gdbserver`；
- 自动化回归：`binutils-test`、`isa-forms-test`、`isa-profile-test`、`gcc-test`、`cxx-eh-test`、`dynamic-test`、`static-pie-test`、`tls-test`、`elf-test`、`pto-note-test`、`chroot-test`、`gdb-test`、`qemu-gdbstub-test`、`gdbserver-test`、`systemd-boot-test`、`lfs-ecosystem-test`、`kernel-selftests-test`、`attempt-merge-test`、`stability-test`、`reboot-loop-test`；
- 矩阵与发布：`matrix`、`verify-evidence`、`lfs-completeness`、`ci` / `ci-quick` / `ci-matrix`、`release-deps`、`release`、`release-verify`。

### 3.4 LFS 编排器与阶段脚本架构

`scripts/lfs/run-lfs.sh` 是面向目标架构的线性幂等状态机：

```text
config/targets/<t>/lfs-stages.tsv
   │ 每行: stage chapter packages status notes
   ▼
run-lfs.sh --target <t> [--list|--plan|--only|--start-at|--stop-after]
   │
   ├─ 找到 scripts/lfs/stages/<stage>.sh
   ├─ 以 </dev/null 执行，stdout/stderr 重定向到 logs/targets/<t>/lfs/<stage>.log
   ├─ 记录 pass/fail + 秒数 到 logs/targets/<t>/lfs/results.tsv
   └─ 任一失败则停止退出
```

阶段脚本契约（见 `scripts/lfs/stages/README.md`）：

1. `set -euo pipefail`，source `scripts/lfs/00-env.sh`；
2. 用 `$LFS_STAMPS/<stage>.done` 或 package stamp 做幂等；
3. 只使用 `$LFS`、`$LFS_BUILD`、`$LFS_STAMPS` 等环境变量；
4. 不修改只读 `vendor/`；
5. 失败非零退出，日志交给调度器；
6. 关键产物做断言，避免“命令成功但产物缺失”。

典型阶段内部结构（如 `chapter05-binutils-pass1.sh`）：

```text
extract_tarball → 依序应用 patches/<component>/*.patch（正/反向 dry-run 判重）
→ configure（--target=linx64-unknown-linux-gnu）
→ make -j$JOBS → install 到 $LFS/$LFS_TOOLS
→ touch $LFS_STAMPS/<stage>.done
```

### 3.5 补丁序列管理架构

- 目录约定：`patches/<component>/<NNNN>-<slug>.patch`。
- 应用策略：
  - binutils/gcc/glibc/kernel/qemu/gdb 等脚本统一先 `patch --dry-run`，若可正向应用则应用；若可反向应用则视为已应用；否则报错；
  - 部分脚本使用标记文件/特征字符串（如 binutils 检查 `linx64*`，QEMU 使用 `.linx-qemu-patches-applied` 标记 + 对 0006–0008 的特征检查）；
  - 补丁都基于指定上游 tarball 基线，避免依赖网络或本地其它目录。
- 设计目的：既支持“从干净源码一次构建”，也支持“工作树已打过补丁后续增量构建”。

### 3.6 ISA 生成器管线

```text
linxisa-v0.58.json
   │  instructions[]: id/uid/mnemonic/asm/encoding(parts/fields/constraints)/length_bits
   ▼
gen_linx_binutils.py
   ├─ part_info / field 解析（多 part mask/match、跨 part 字段）
   ├─ ASM_TEMPLATES（curated）+ auto_asm_templates/derive_asm_template（自动派生）
   ├─ emit_header   → include/opcode/linx.h
   ├─ emit_note_header → gas/config/linx-note.h
   ├─ emit_opc      → opcodes/linx-opc.c
   ├─ emit_dis      → opcodes/linx-dis.c
   └─ emit_asm      → opcodes/linx-asm.c
   ▼
binutils 构建（BFD/gas/ld/opcodes）
   ▼
isa_form_diff.py：合成每个 form 合法编码
   ├─ GNU objdump vs LLVM llvm-objdump → disasm 差异/根因
   └─ LLVM 反汇编文本 → GNU as / LLVM clang 汇编 → asm 差异/根因
   ▼
tests/test-isa-forms.sh 阈值回归；tests/test-isa-profile.sh 验证 profile 拒绝
```

`gen_linx_binutils.py` 的关键抽象：
- `part_info`：合并多 part 的 mask/match/字段；
- `describe_operands`/`_split_operands`/`_resolve_field`：把目录模板映射到编码字段和寄存器/立即数/selector；
- `suffix_info`：浮点/转换/预取/原子后缀渲染；
- `auto_asm_templates`：为未手写 form 派生 gas 模板；
- 支持 selector（DataType/Mode）、LB 选择器、列表/隐式操作数、向量 lc0 访存等特殊语法。

### 3.7 GCC 后端内部结构

```text
C/C++ frontend
   ▼
GIMPLE → RTL
   ▼
target hooks (linx.cc):
   - 合法地址/常量物化（LUI/LDI/PC-relative）
   - prologue/epilogue、参数/返回值、varargs
   - TLS 地址（初始执行/局部执行）、GOT/PLT、EH return
   - 指令模板（linx.md）
   ▼
TARGET_MACHINE_DEPENDENT_REORG:
   linx-blockify.cc
   - 每个代码标签/调用返回点插入 C.BSTART.STD
   - 条件跳转前插入 BSTART COND + setc
   - 间接跳转前插入 C.BSTART.STD IND
   - 退出/返回块由 epilogue 生成
   ▼
assembly text → gas(tc-linx.c) → objdump/ld → qemu
```

- `linx.md` 将 ISA 编码模式映射为 RTL insn，`linx.cc` 处理 ABI/帧/地址/常量/section/TLS；`linx-blockify.cc` 解决块 ISA 的结构约束（块头必须位于块首、条件/间接转移由块头语义提交）。
- `linx.opt` 当前保留 `msoft-float` 占位，软浮点由 `libgcc`/soft-fp 提供。
- `tools/gen_linx_gcc_md.py` 从 ISA JSON 校验 `linx.md` 中的指令 spelling，防止机器描述引用不存在的 ISA form。

### 3.8 glibc overlay 内部结构

- **sysdeps 选择**：`sysdeps/linx/preconfigure` 将 `linx64` 映射到 `linx/linx64`，`Implies` 引入 IEEE754 浮点目录；`Makefile` 关闭自动向量化并声明 static-pie 专用 `start-pie.o` 及早期对象 `-fno-builtin`。
- **启动与运行时**：
  - `start.c`/`start-pie.c` 直接在 Linx 块 ISA 汇编中建立 `C.BSTART.STD`、调用 `__libc_start_main`、用 `C.BSTART.DIRECT` 保持块终止；
  - `dl-machine.h` 定义 Linx ELF 重定位编号与 `elf_machine_rela` 逻辑；
  - `dl-tls.h`/`nptl/tls.h` 定义 TP=SSR 0、DTV/TCB 布局；
  - `linx-libc-stubs.c`/`linx-rtld-stubs.c` 提供自举前无 GOT 依赖的符号桩；
  - `dl-prop.h` 记录 PTO ISA 身份，配合 `normalize-pto-note.py` 保证 184B note。
- **PTO note 规范化**：`scripts/normalize-pto-note.py` 从 `config/components.lock` 派生 JSON payload，规范记录 184B（namesz=4/descsz=165/pad 3），支持 `--check` 与 `objcopy --update-section`；`scripts/check-note-identity.py` 校验 clang 对象、内核 `fs/binfmt_elf.c`、glibc `dl-prop.h` 三处一致。

### 3.9 内核 / QEMU / GDB 运行时架构

#### 启动链

```text
QEMU virt machine
  -kernel build/targets/linx64/lfs/boot/vmlinux-7.1.8-linx (ELF)
  -drive virtio-blk → lfs-linx.img
  -append "console=ttyS0 earlycon ... root=/dev/vda rw init=/sbin/init"
        │
        ▼
linx_load_elf(load_base=0x10000)
  ├─ 写 RAM image
  ├─ 可选 initrd 放入 RAM
  ├─ 生成/加载 FDT → /chosen/bootargs, /memory@0, /cpus, /soc/{uart,timer,virtio}
  └─ 设置 a0=hartid, a1=fdt 后从 entry 启动
        │
        ▼
arch/linx/kernel/head.S:
  relocate / trampoline_pg_dir / MMU / stack / start_kernel
        │
        ▼
Linux init → systemd → serial-getty(ttyS0) → /bin/login → bash
        │
        ▼
virtio-blk 挂载 ext4 root；virtio-net 提供 eth0（systemd-networkd + resolved）
```

#### 块 ISA 运行时状态

- 内核 `entry.S`/`traps.c` 保存/恢复完整 EBARG 组（`SSR_EBARG_*`、BPC/TPC/TPC 等）以及块头信息；
- 内核 `ptrace.c`（`patches/targets/linx64/kernel-7.1.8/0001-linx-arch.patch`）提供 25 字 GPR regset（`[zero,sp,a0..a7,ra,s0..s8,x0..x3,pc]`）和 `NT_LINX_BLOCKSTATE` regset（`bpc/bpcn/ebarg/cstate`）；
- QEMU `target/linx/` 维护 TB 级块状态与调试暂停/恢复逻辑；`gdbstub` 注册 25 寄存器 `linx-core.xml`；
- GDB 侧 `linx-tdep.c`/`linx-linux-nat.c`/`linux-linx-low.cc` 使用块状态实现 ebreak 断点、软件 single-step、ICALL 恢复与 backtrace。

### 3.10 测试与 CI 架构

- **Makefile 层**：单项测试通过 `tests/test-*.sh` 调用，依赖已有构建产物（`out/targets/<t>/`、`build/targets/<t>/`、`images/targets/<t>/`）。
- **CI 层**（`scripts/ci.sh`）：

```text
env-check
 → test-binutils → test-isa-forms → test-isa-profile
 → test-gcc-cc1 → test-cxx-eh → test-dynamic-hello → test-static-pie → test-tls
 → test-gdb → test-qemu-gdbstub → build-gdbserver → test-gdbserver
 → test-pto-note-normalize
 → [CI_CHROOT=1] test-chroot-dynamic
 → release/multiisa-gnu-lfs-*SHA256SUMS 校验
 → [CI_BOOT=1] test-systemd-boot + test-kernel-selftests + test-attempt-merge + test-lfs-ecosystem
 → [CI_L4=1] chapter11-diskboot + verify-evidence + conformance-matrix
 → [CI_REBOOT_LOOPS>0] test-reboot-loop
```

- **测试分层**：
  - 宿主工具/编码层：`test-binutils.sh`、`test-isa-forms.sh`、`test-isa-profile.sh`；
  - 编译器/ABI 层：`test-gcc-cc1.sh`、`test-cxx-eh.sh`、`test-tls.sh`、`test-static-pie.sh`、`test-dynamic-hello.sh`、`test-myrelf.sh`；
  - 运行时/系统层：`test-chroot-dynamic.sh`、`test-systemd-boot.sh`、`test-lfs-ecosystem.sh`、`test-kernel-selftests.sh`、`test-attempt-merge.sh`、`test-reboot-loop.sh`、`test-stability.sh`；
  - 调试层：`test-gdb.sh`、`test-qemu-gdbstub.sh`、`test-gdbserver.sh`、`test-gdbserver-mainstream.sh`；
  - 元数据/发布层：`test-bootstrap-equivalence.sh`、`test-note-tools.sh`、`test-pto-note-normalize.sh`、`make release-verify`。

### 3.11 双层路径中性发布架构

由 [`scripts/make-release.sh`](../scripts/make-release.sh) 统一实现（详见 [`release.md`](release.md)）：

```text
第一层（make release-deps，供 ./bootstrap.sh --from-release 使用）：
  vendor/{llvm,qemu,firmware,isa+kernel+musl+hello,lfs13.1sd} + src/targets/linx64/{qemu-11.2.0,linux-7.1.8-linx}
    ──► 路径中性审计 ──► multiisa-gnu-lfs-V1.2.0-deps-{host-tools,sys-firmware,lfs-toolchain,lfs-kernel-boot,lfs-system}.tar.zst
                      + multiisa-gnu-lfs-V1.2.0-deps.SHA256SUMS

第二层（make release，完整离线复现与各架构 L4 镜像交付）：
  git ls-files + vendor/ ──► multiisa-gnu-lfs-V1.2.0-repro.tar.zst.part-*（95 MiB 分卷）
  各目标 L4 磁盘镜像 + 内核 + L4.done + 印章 ──► multiisa-gnu-lfs-V1.2.0-target-<arch>.tar.zst.part-*
  + multiisa-gnu-lfs-V1.2.0-SHA256SUMS
```

---

## 4. 扩展点与开发约定

### 4.1 新增/修改 ISA form

1. 编辑 `tools/gen_linx_binutils.py` 的模板/映射；
2. 运行 `scripts/build-binutils.sh` 重新生成表并构建；
3. 运行 `tests/test-binutils.sh`、`tests/test-isa-forms.sh`、`tests/test-isa-profile.sh`；
4. 若涉及 GCC，补充 `linx.md`/`linx.cc` 指令模板与约束；
5. 若涉及 glibc/内核 ABI，同步 `docs/psabi/linx64-elf-abi.md` 与相关补丁/测试。

### 4.2 新增 LFS 阶段/包

1. 在 `config/targets/<t>/lfs-stages.tsv` 增加阶段行（或在 `scripts/lfs/chapter08-extra-packages.sh` 增加扩展包构建函数）；
2. 若为外部源码包，先在 `config/external-sources.tsv` 登记官方 HTTPS URL 与 64 位 SHA-256（严禁 `.deb`/`.rpm` 二进制包）；
3. 运行 `run-lfs.sh --target <t> --only <stage>` 并验证 `build/targets/<t>/lfs-stamps/<stage>.done`。

### 4.3 新增运行时/调试能力

- **内核机制**：在 `patches/targets/linx64/kernel-7.1.8/` 追加标准补丁，重新运行 `chapter10-kernel` + `chapter10-image` + 启动回归。
- **QEMU 行为**：在 `patches/targets/linx64/qemu/` 追加补丁，保持 `scripts/bootstrap/60-build-qemu.sh` 与 `scripts/build-qemu-static.sh` 幂等应用。
- **GDB/gdbserver**：在 `patches/targets/linx64/gdb/` 追加补丁，更新 `test-gdb.sh` / `test-gdbserver.sh` / `test-qemu-gdbstub.sh`。
- **glibc**：在 `patches/targets/linx64/glibc/`（或跨架构 `patches/common/glibc/`）维护补丁；涉及 ABI/note 时同步 `normalize-pto-note.py` 与 `check-note-identity.py`。

### 4.4 新增测试或发布

- 测试放入 `tests/` 并在 `Makefile` 增加目标，接入 `scripts/ci.sh`。
- 发布前运行：`make static-check`、`make env-check`、`make check`、`make ci-matrix`、`make release-verify`。

---

## 5. 当前架构边界与后续演进

1. **`linx64` 硬件固件演进**：当前 `linx64` L4 通过 QEMU `virt` 内置 MBR 磁盘引导 ROM 实现无 `-kernel` 独立磁盘启动；面向物理 SoC 板卡仍需 BootROM / UEFI / OpenSBI 类引导固件与板级驱动。
2. **标量软浮点定位**：当前 GCC `linx64` 聚焦 `msoft-float` 标量 Linux ABI；共享对象 GD/LD TLS、硬浮点 `fenv` 及 Vector/Tile/PTO 协处理代码生成留作后续扩展。
3. **单核模型**：当前 `linx64` 内核 `CONFIG_SMP=n`，多核 FDT/IPI 与 KGDB 评估详见 [`stability-kernel-runtime.md`](stability-kernel-runtime.md)。
4. **ISA `v0.59.2` Profile**：`v0.58` 773 形式 GNU 侧反汇编/汇编差异已全部清零；`v0.59.2` 当前已完成汇编层 193 个废弃形式拒绝门禁。
5. **LFS Python/Perl 交叉扩展**：当前已安装 56/87 官方包（有效覆盖率 76.7%，56/73）；`libffi` `linx64` 端口与宿主机同版本构建 Python/Perl 接入详见 [`lfs-completeness.md`](lfs-completeness.md)。

---

## 6. 文档导航索引

- 快速开始与总览：[`../README.md`](../README.md)
- 技术状态与闭环矩阵：[`status.md`](status.md)、[`conformance-matrix.md`](conformance-matrix.md)
- 双模式纯源码引导说明：[`bootstrap-dependencies.md`](bootstrap-dependencies.md)
- 构建运行指南与全流程调用树：[`building.md`](building.md)、[`rebuild-test-process.md`](rebuild-test-process.md)
- 目录治理与工作区清理：[`directory-governance.md`](directory-governance.md)、[`workspace-layout.md`](workspace-layout.md)
- 发布归档与校验还原：[`release.md`](release.md)
- `linx64` ELF64 psABI 规范：[`psabi/linx64-elf-abi.md`](psabi/linx64-elf-abi.md)
- 工具链、内核与 `chroot` 专题笔记：[`binutils-port-notes.md`](binutils-port-notes.md)、[`kernel-intc-notes.md`](kernel-intc-notes.md)、[`chroot-binfmt-notes.md`](chroot-binfmt-notes.md)、[`manual-development.md`](manual-development.md)
- L4 独立磁盘引导、稳定性与生态扩展：[`multi-target-l4-linx64.md`](multi-target-l4-linx64.md)、[`multi-target-l4-mainstream.md`](multi-target-l4-mainstream.md)、[`stability-kernel-runtime.md`](stability-kernel-runtime.md)、[`lfs-ecosystem.md`](lfs-ecosystem.md)、[`lfs-completeness.md`](lfs-completeness.md)
- 补丁栈与阶段脚本规范：[`../patches/README.md`](../patches/README.md)、[`../scripts/lfs/stages/README.md`](../scripts/lfs/stages/README.md)
- 五架构 L4 磁盘引导全链路源码剖析：[`qemu-linx64-mbr-disk-boot.md`](qemu-linx64-mbr-disk-boot.md)、[`qemu-x86_64-ovmf-grub-boot.md`](qemu-x86_64-ovmf-grub-boot.md)、[`qemu-aarch64-aavmf-grub-boot.md`](qemu-aarch64-aavmf-grub-boot.md)、[`qemu-riscv64-opensbi-uefi-grub-boot.md`](qemu-riscv64-opensbi-uefi-grub-boot.md)、[`qemu-loongarch64-edk2-grub-efistub-boot.md`](qemu-loongarch64-edk2-grub-efistub-boot.md)
- 五架构 QEMU 设备可编程数据结构详解：[`qemu-linx64-device-programmable-structures.md`](qemu-linx64-device-programmable-structures.md)、[`qemu-x86_64-device-programmable-structures.md`](qemu-x86_64-device-programmable-structures.md)、[`qemu-aarch64-device-programmable-structures.md`](qemu-aarch64-device-programmable-structures.md)、[`qemu-riscv64-device-programmable-structures.md`](qemu-riscv64-device-programmable-structures.md)、[`qemu-loongarch64-device-programmable-structures.md`](qemu-loongarch64-device-programmable-structures.md)
- 模拟器、指令集与 GNU 工具链设计哲学对比：[`qemu-architecture.md`](qemu-architecture.md)、[`five-isa-design-philosophy.md`](five-isa-design-philosophy.md)、[`gnu-toolchain-design-philosophy.md`](gnu-toolchain-design-philosophy.md)、[`qemu-bochs-gem5-design-philosophy.md`](qemu-bochs-gem5-design-philosophy.md)、[`qemu-bochs-gem5-oop-architecture.md`](qemu-bochs-gem5-oop-architecture.md)
