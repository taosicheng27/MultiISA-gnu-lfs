<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 内核 `CONFIG_LINX_INTC` 毕业与标准 `initcall` 适配技术笔记

目标：让 Linux `6.18.8-linx` 内核走 `do_basic_setup()` 正常 `initcall` 驱动初始化路径，摆脱早期 bring-up 阶段 `CONFIG_LINX_INTC=y` 的手工初始化旁路，从而支撑 `systemd 261.2` 与完整 LFS 用户态运行。

> 说明：本文归档早期 `6.18.8-linx` bring-up 阶段 `CONFIG_LINX_INTC=n` 毕业过程中的编译/启动排障根因与补丁设计（该系列修复在 `V1.2.0` 中已完整整合进基于官方 `linux-7.1.8.tar.xz` 的 `patches/targets/linx64/kernel-7.1.8/0001..0005-*.patch`，当前工作树为 `src/targets/linx64/linux-7.1.8-linx`、内核映像为 `build/targets/linx64/lfs/boot/vmlinux-7.1.8-linx`）；统一多目标构建入口见 [`building.md`](building.md) 与 `scripts/lfs/stages/chapter10-kernel.sh`。

## 环境

- 基线内核：`vendor/kernel/vmlinux`（轻量级基线内核）与 `src/targets/linx64/linux-7.1.8-linx`（`V1.2.0` 统一可写工作树；本技术笔记记录最初在早期 bring-up 基线上定位 `CONFIG_LINX_INTC=n` 问题的排障过程，所有修复现已整合入 `patches/targets/linx64/kernel-7.1.8/0001..0005-*.patch`）
- 配置：复制 `config/kernel/config-linx-fixed`，把 `CONFIG_LINX_INTC=y` 改为
  `# CONFIG_LINX_INTC is not set`
- 构建：早期使用独立验证脚本 `scripts/kernel-intc-off.sh`（现已退役，统一由 `scripts/lfs/stages/chapter10-kernel.sh` 使用 `vendor/llvm/bin/clang` 23 + `ld.lld` 承载）
- 启动：`qemu-system-linx64 -machine virt -kernel vmlinux -initrd proof-initrd`
- 成功判据：串口出现 `linx_pc_watch: pc=0x10000` 和 `pc=0x10002`

## 第 1 次：编译失败（UART 重定义）

日志：`$LOGS_ROOT/kernel-intc-off-build.log`

```text
drivers/tty/serial/linx_virt_uart.c:63:6: error: redefinition of 'linx_vuart_debug_putc'
drivers/tty/serial/linx_virt_uart.c:123:6: error: redefinition of 'linx_vuart_tty_is_active'
drivers/tty/serial/linx_virt_uart.c:139:5: error: redefinition of 'linx_vuart_read_tty_char'
drivers/tty/serial/linx_virt_uart.c:170:14: error: redefinition of 'linx_vuart_poll_tty_rx'
```

根因：

- `include/linux/linx_vuart.h` 只在
  `defined(CONFIG_LINX_INTC) && defined(CONFIG_SERIAL_LINX_VIRT_UART)` 时声明
  真实函数；否则提供 `static inline` fallback。
- `drivers/tty/serial/linx_virt_uart.c` 在任何配置下都定义真实函数。
- 因此 `CONFIG_LINX_INTC=n` 时，头文件的 fallback 与 .c 的定义冲突。

修复：

```diff
-#if defined(CONFIG_LINX_INTC) && defined(CONFIG_SERIAL_LINX_VIRT_UART)
+#if defined(CONFIG_SERIAL_LINX_VIRT_UART)
```

归入补丁：`patches/targets/linx64/kernel-7.1.8/0002-linx-drivers.patch`（`include/linux/linx_vuart.h`）

说明：fallback 只在“不构建 UART 驱动”时需要；只要
`CONFIG_SERIAL_LINX_VIRT_UART=y`，就应该使用真实声明，与 INTC 无关。

## 第 2 次：构建基础设施问题（provenance/git）

第一次修复后，上游早期 bring-up 辅助脚本要求内核源码树自身是带 `.git` 的仓库（`git rev-parse HEAD`）；本工程从官方源码归档解包的可写源码树不包含 `.git`，否则会报错：

```text
error: git rev-parse HEAD failed for .../src/targets/linx64/linux-7.1.8-linx:
fatal: not a git repository
```

处理：

- 实验脚本改为**直接 `make`**（与 provenance helper 内部最终执行的命令相同），
  避免为了一个实验去初始化 1.7GB 的 git 仓库；
- 官方 gate 仍可使用 `run_linux_vmlinux_build_clean.sh`，但需要一个带 `.git`
  的源码副本（`git init` + commit，或 `git worktree`）。

## 第 3 次：编译通过，启动无输出（超时）

- 构建：单次全量构建约 4m34s，`vmlinux` 13M；
  `include/generated/autoconf.h` 确认 `CONFIG_LINX_INTC` 未启用。
- 启动：300s 启动窗口内 QEMU 被 `timeout` 终止（exit 124）；
  `$LOGS_ROOT/kernel-intc-off-boot.log` 只有 71 字节的 QEMU 终止消息，
  **没有任何 guest 串口输出**，也没有 `linx_pc_watch` 标记。

结论：

- **编译路径已通**：关闭 INTC 后，`do_basic_setup()` 路径可以编译。
- **启动路径未通**：内核在 console/userspace 之前挂起，或某个 initcall
  依赖中断/定时器而永远等待。当前不能直接用于 systemd/LFS。
- 同一 QEMU 命令 + proof initrd 在 baseline（INTC on）内核上可启动，
  因此差异在 init 路径，不是 QEMU/initrd。

下一步（按成本排序）：

1. 查 `arch/linx` 是否有 early UART/`linx_debug_uart_puts`，在
   `do_basic_setup()`/`do_initcalls` 前后打点，定位最后执行的 initcall。
2. 用 `initcall_debug`、`earlycon`（若驱动支持）抓串口。
3. QEMU `-d int,guest_errors -D trace.log` 或 `-s -S` + gdb
   （`vmlinux` 有符号）查看挂起 PC/异常。
4. 对比 `CONFIG_LINX_INTC` 手工初始化列表，找出正常路径缺失的
   irqchip/timer/console 初始化。
5. 必要时用二分法跳过 `do_basic_setup()` 的各个阶段。

## earlycon 诊断

第一次带 `earlycon` 启动仍然没有输出。检查发现：

- 驱动 `linx_virt_uart.c` 有 `OF_EARLYCON_DECLARE(linx_vuart, "linx,virt-uart", ...)`；
- QEMU DT 的 `/chosen/stdout-path = "serial0"`，`serial0` 的 compatible 是
  `linx,virt-uart`；
- 但 `SERIAL_LINX_VIRT_UART_CONSOLE` 只 `select SERIAL_CORE_CONSOLE`，**没有
  `select SERIAL_EARLYCON`**；`SERIAL_EARLYCON` 是隐藏符号，手写
  `.config` 会被 `syncconfig` 丢弃，因此 earlycon 代码根本没编译。

修复（已合入 `patches/targets/linx64/kernel-7.1.8/0003-linx-kconfig-build.patch`）：

```diff
 config SERIAL_LINX_VIRT_UART_CONSOLE
 	bool "Support for console on LinxISA virt UART"
 	depends on SERIAL_LINX_VIRT_UART=y
 	select SERIAL_CORE_CONSOLE
+	select SERIAL_EARLYCON
```

修复后 `include/generated/autoconf.h` 应出现 `CONFIG_SERIAL_EARLYCON 1`；
启动参数使用 `earlycon`（DT stdout-path）或 `earlycon=linx_vuart,0x10000000`。

- 如果 earlycon 有输出：按最后一条打印定位挂起阶段。
- 如果仍无输出：挂起发生在 earlycon 初始化之前（更早的 setup_arch/MMU/timer），
  需要 QEMU `-d int,guest_errors` 或 `-s -S` + gdb。

## 第 4 次：earlycon 输出 → "No interrupt controller found"

打开 earlycon 后拿到了完整启动日志，最后是：

```text
NR_IRQS: 64, nr_irqs: 64, preallocated irqs: 0
Kernel panic - not syncing: No interrupt controller found.
```

根因：

- QEMU DT 的 `/cpus/cpu@0/interrupt-controller` compatible 是 `linx,cpu-intc`；
- 驱动的匹配在 `drivers/irqchip/irq-linx-cpu-intc.c`：
  `IRQCHIP_DECLARE(huawei_lxcpuintc, "linx,cpu-intc", linx_intc_init)`；
- 但 `drivers/irqchip/Makefile` 用 `obj-$(CONFIG_LINX_INTC)` 构建
  `irq-linx-cpu-intc.o` / `irq-linx-intc.o`；
- 我们关掉 `CONFIG_LINX_INTC` 时，irqchip 驱动也没编译，`irqchip_init()`
  找不到控制器，于是 panic。

结论：`CONFIG_LINX_INTC` 同时承担了两个职责：
1. `init/main.c` 的 bring-up 旁路；
2. Linx irqchip 驱动的构建开关。

修复（已合入 `patches/targets/linx64/kernel-7.1.8/0003-linx-kconfig-build.patch`）：

- 新增隐藏符号 `CONFIG_LINX_INTC_DRIVER`（`default y`，`depends on RISCV`）；
- `drivers/irqchip/Makefile` 改用 `CONFIG_LINX_INTC_DRIVER`；
- `CONFIG_LINX_INTC` 保留为 bring-up 旁路开关。

实验配置：`CONFIG_LINX_INTC=n`、`CONFIG_LINX_INTC_DRIVER=y`、
`CONFIG_SERIAL_EARLYCON=y`。下一步看 irqchip 注册后是否继续启动到
timer/console/initcall。

## 第 5 次：irqchip 通过，进入正常 init 后 oops

配置：`CONFIG_LINX_INTC=n`、`CONFIG_LINX_INTC_DRIVER=y`、`CONFIG_SERIAL_EARLYCON=y`。

进展（earlycon 日志）：

```text
linx-intc: 64 local interrupts mapped
linx-timer: timer running at 1000000000 Hz
clocksource: linx_clocksource ...
Linx dbg: do_basic_setup after driver_init
Linx dbg: tty_init done
```

说明中断控制器、timer、clocksource、driver_init、tty_init 都已跑起来，
`No interrupt controller found` 已解决。

随后在约 2.10s 出现新的 oops：

```text
Unable to handle kernel paging request at virtual address 1cc8000000000000
Oops [#1]
bpc : string+0x186/0x1ea
ra  : vsnprintf+0x1cc/0x478
...
Kernel panic - not syncing: Attempted to kill init! exitcode=0x0000000b
```

- 没有 `Run /init`、没有 `linx_pc_watch`：尚未到用户态。
- 故障在 `lib/vsprintf.c` 的 `string()`，由 `vsnprintf()` 调用；
  `a2=1cc8000000000000` 是故障地址，看起来像被错误解释的指针/vararg。
- 可能是正常 init 路径新增的 `printk`/驱动打印触发；也可能是
  `%pS/%ps`/varargs 的 ABI/实现问题。
- 下一步：`initcall_debug` 定位最后执行的 initcall；对 vmlinux 符号化；
  检查具体 printk 的格式与参数；必要时单独修驱动/打印路径。

## 第 6 次：sysctl_core_init oops 与布局/时序敏感挂起

- 用 `init/main.c` 的临时 initcall 地址打印（`临时 initcall 地址跟踪探针`）
  定位到 oops 前最后一个 initcall：
  `0xffffffff80622b36` = `sysctl_core_init`（level 5）。
- `sysctl_core_init` 路径上唯一的 `%s` 打印是
  `fs/proc/proc_sysctl.c:1468` 的注册失败 `pr_err("... %s ... %s")`。
  做了 debug 补丁去掉两个 `%s` 参数
  （`临时 sysctl 打印收敛探针`）。
- 但重编后的 `#5` 内核在**更早**的位置挂起：
  - 一次停在 `linx-intc: 64 local interrupts mapped` 之后；
  - 直接重跑又只到 `earlycon: ... enabled` 之后；
  - 没有到达 `sysctl_core_init`，也没有 oops。
- 说明：`sysctl` 打印假设**尚未证实**；当前存在布局/时序敏感的早期挂起
  （earlycon / INTC / timer 路径之一），或 QEMU/TCG 下的 flaky 行为。
- 下一步：
  1. 回退两个 debug 补丁，回到能稳定到达 `sysctl_core_init` oops 的基线；
  2. 用 `nokaslr`、不同内存大小、单次 QEMU `-d int,guest_errors` 复测早期挂起；
  3. 稳定后再验证 sysctl 失败打印假设（no-arg / `%px`）；
  4. 若 sysctl 注册成功，则在 `lib/vsprintf.c:string()` 加最小 raw-UART 探针，
     打印 format 指针和 `%s` 参数指针，定位坏指针来源。

## 第 7 次：定位修正 —— net/core 的 sysctl_core_init，且 varargs 正常

1. **varargs 测试通过**：在 `do_basic_setup()` 开头临时加了
   `pr_err("VARARGS1 %lx", ...)` / `%s` / `%d/%lx/%s` / `%d/%d/%d`
   四组打印，输出全部正确。因此 **printk 的 varargs/格式化本身没有普遍性 bug**。
2. **initcall 表扫描**：解析 vmlinux 中全部 201 个 `__initcall_*` 表项，
   每个函数指针都等于对应函数符号的起点，**没有发现坏指针**。
3. **定位修正**：之前把 `0xffffffff80622b36` 归到 `kernel/sysctl.c` 的
   `sysctl_init_bases` 是错的。initcall 入口名是
   `__initcall__kmod_sysctl_net_core__731_788_sysctl_core_init5`，
   对应 **`net/core/sysctl_net_core.c`** 的 `sysctl_core_init()`：
   ```c
   static __init int sysctl_core_init(void)
   {
       register_net_sysctl(&init_net, "net/core", net_core_table);
       return register_pernet_subsys(&sysctl_core_ops);
   }
   fs_initcall(sysctl_core_init);
   ```
   这解释了为什么跳过 `kernel/sysctl.c` 的 `sysctl_init_bases` 没有效果。
4. **下一步**：用 `initcall_blacklist=sysctl_core_init` 跳过该 initcall，
   验证 oops 是否消失、内核能否继续到 `Run /init`/`pc_watch`。

## 第 8 次：blacklist 后 oops 后移，确认不是单点问题

用 `initcall_blacklist=sysctl_core_init` 跳过 net/core 的 sysctl 注册后：

- 内核继续跑了更久（约 5.1s，日志从 211 行增到 330 行）；
- 但仍在 `string+0x188` / `vsnprintf` 发生 paging request；
- 故障地址从 `1cc8000000000000` 变成 `001f000100000100`，说明是**另一处** `%s` 参数为坏指针。

结论：

- 不是 `sysctl_core_init` 单点问题，也不是通用 printk varargs 问题
  （VARARGS 测试全部正确）；
- 正常 initcall 路径里存在**多处未初始化/损坏的字符串指针**，被不同的
  `pr_*("%s")` 打印到；这更像内核 bring-up 阶段的初始化/内存问题，
  不是一条补丁能解决的。
- 在拿到 LinxISA 团队的内核支持或更多时间前，建议把内核毕业作为
  **独立工作流**，不阻塞 GNU 工具链移植。

## 第 9 次：根因定位（MachineSink 拆散 ADDTPC/ADDI 对）与 INTC 毕业

**根因**（LLVM 23 `MachineSink` + LLD `R_LINX_PCREL_HI20/LO12` 配对）：

- 在 `sysctl_core_net_init()`（`net/core/sysctl_net_core.c`）中，clang 为
  `netns_core_table` 生成 `ADDTPC netns_core_table, ->reg`（HI20）+
  `ADDI reg, netns_core_table, ->reg`（LO12）地址对。
- `MachineSink` pass 把 LO12 的 `ADDI` 下沉/移动到另一个基本块，而同符号的
  另一条 `ADDTPC` 留在中间；对象里出现“一个 HI20 对应多个/错位 LO12”的形态，
  LLD `getLinxPCRelHi20`/`linxHiFeedsLo` 只按符号/寄存器就近配对，选错了
  HI20，最终把 `netns_core_table` 算成 `netns_core_table - 0x16`
  （`0xffffffff80c8b02a`，正确值 `0xffffffff80c8b040`）。
- `sysctl_check_table()` 于是读到错位的 `ctl_table`（`procname` 变成
  `0x1cc8000000000000`），`string()`/`vsnprintf()` 访问该地址触发
  `Unable to handle kernel paging request at virtual address 1cc8000000000000`。
- 这也解释了第 8 次 blacklist 后 oops 后移：其它函数/全局存在同类
  ADDTPC/LO12 错配，跳过一个 initcall 仍会在别处触发坏 `%s` 指针。

**修复**（已合入 `patches/targets/linx64/kernel-7.1.8/0001-linx-arch.patch` `arch/linx/Makefile`）：

```diff
+ifeq ($(CONFIG_CC_IS_CLANG),y)
+KBUILD_CFLAGS += -mllvm --disable-machine-sink
+endif
```

（放在 `arch/linx/Makefile`；`--disable-machine-sink` 是 LLVM
`TargetPassConfig` 的 `DisableMachineSink` 选项，裸 flag 生效；
`--disable-machine-sink=false` 会报未知参数。GCC 后端 `linx_movdi_sym`
本身不拆地址对，只在 clang 构建时禁用。）

**验证**：
- `llvm-objdump -d build/targets/linx64/lfs/boot/vmlinux-7.1.8-linx` 检查禁用后的
  `sysctl_core_net_init`：`addtpc 2162, ->t; addi t#1, 1584, ->s0` 等地址对
  成对出现在同一块内，不再出现 `netns_core_table - 0x16` 的错配地址。
- 用 proof initrd 启动（`LINX_DEBUG_PC_WATCH=0x10000,0x10002`）：
  - `linx-intc: 64 local interrupts mapped`、`linx-timer: timer running at 1000000000 Hz`
  - `Linx dbg: tty_init after register_sysctl_init`、`do_basic_setup after do_initcalls`
  - `Run /init as init process` → `pc=0x10000` → `pc=0x10002`
  - `LINX_EXIT_INIT code=0x0000000000000005`，无 `Oops` / paging request /
    `sysctl table check failed`；`panic=-1` 后仅 `Attempted to kill init! exitcode=0x5`
    （proof `/init` 故意 exit 5，符合预期）。
  - 本次启动仍可见非致命告警 `blk-mq: failed to allocate request map`（8 行），
    不影响到达用户态；后续镜像/块设备阶段再处理。

**systemd 所需配置**（已合入 `patches/targets/linx64/kernel-7.1.8/0001-linx-arch.patch`）：
新增 `arch/linx/configs/linx_lfs_defconfig`（由实验配置经
`make savedefconfig` 生成，98 行），`make ... linx_lfs_defconfig` 解析后确认：
`CONFIG_LINX_INTC=n`、`CONFIG_LINX_INTC_DRIVER=y`、`CONFIG_SERIAL_EARLYCON=y`；
`CGROUPS/MEMCG/BLK_CGROUP/CGROUP_{SCHED,PIDS,FREEZER,DEVICE,CPUACCT,BPF}`、
`BPF_SYSCALL`、`EPOLL/SIGNALFD/TIMERFD/EVENTFD/AIO/INOTIFY_USER/FANOTIFY`、
`SYSVIPC/POSIX_MQUEUE`、`PID_NS/USER_NS/IPC_NS`、`SECCOMP/SECCOMP_FILTER`、
`EXT4_FS/EXT4_FS_POSIX_ACL`、`UNIX98_PTYS`、`BLK_DEV_LOOP`、`VIRTIO_BLK/NET/MMIO`、
`NET_9P/NET_9P_VIRTIO`、`DEVTMPFS[_MOUNT]`、`TMPFS/9P_FS` 等均为 `=y`。

**阶段脚本**：`scripts/lfs/stages/chapter10-kernel.sh`：
应用 `patches/targets/linx64/kernel-7.1.8/*.patch`（幂等）→ `linx_lfs_defconfig` → 校验配置 →
`KALLSYMS_EXTRA_PASS=128 make -j"$JOBS" vmlinux`（`LLVM=$LLVM_BIN/`，`HOSTCC=cc`
`HOSTCXX=c++`）→ QEMU system + proof initrd 启动烟测（60s，检查无 Oops/
paging request/`sysctl table check failed`，且出现 pc_watch 0x10000/0x10002）
→ 安装 `build/targets/linx64/lfs/boot/vmlinux-7.1.8-linx`、`System.map-7.1.8-linx`、
`config-7.1.8-linx`（并复制到 `out/targets/linx64/kernel/`）→ stamp
`build/targets/linx64/lfs-stamps/chapter10-kernel.done`。

**注意**：`make` 需传 `HOSTCC=cc HOSTCXX=c++`，否则 `LLVM=` 会让
`scripts/basic/fixdep` 等 host 工具用目标 clang 编译，失败于 glibc 的
`__float128`/`__TC__` 模式。

## 构建基础设施说明

- 可写内核源码副本：`src/targets/linx64/linux-7.1.8-linx`（由官方 `vendor/lfs13.1sd/linux-7.1.8.tar.xz` 解包并应用补丁）。
- 补丁：`patches/targets/linx64/kernel-7.1.8/0001..0005-*.patch`（`0001` `arch/linx` 架构层与 `MachineSink`/`linx_lfs_defconfig`/页表拆分；`0002` `timer`/`irqchip`/`virt_uart` 驱动；`0003` Kconfig `LINX_INTC_DRIVER`/`SERIAL_EARLYCON` 与 `LINX_SEXT_RETURN`；`0004` `sbitmap`/`lockref`/`blk-merge`/i32 返回符号扩展规避）。
- 构建目录：`build/targets/linx64/lfs-build/kernel-lfs`（`O=`，由 `chapter10-kernel`
  阶段脚本使用）。
- 配置来源：`arch/linx/configs/linx_lfs_defconfig`（`savedefconfig` 生成），
  `CONFIG_LINX_INTC=n`。
- 启动：`qemu-system-linx64` + proof initrd + `LINX_DEBUG_PC_WATCH` 标记。

## 已知风险

- `CONFIG_LINX_INTC` 在 Kconfig 中没有定义（只在 defconfig/代码里出现），
  `syncconfig` 可能把它当未知符号丢弃；这正好实现“关闭”，但也意味着
  不能用 `make menuconfig` 管理它。后续应把它正式定义到 Kconfig，或彻底移除。
- `smpboot.c` 在 `CONFIG_LINX_INTC && !CONFIG_PCI` 时跳过
  `init_cpu_topology()`；关闭 INTC 后会走正常路径，可能暴露拓扑/中断问题。
- `linx_lfs_defconfig` 已创建并启用 systemd 所需子系统（见第 9 次）；
  systemd 完整启动（D-Bus + `systemd-logind` + serial-getty 登录）已通过真实串口登录（root/linx）与 `tests/test-systemd-boot.sh` 20/20 全项检查（含客户机原生 static-PIE 编译运行验证）。
- MachineSink 与 LLD HI20/LO12 配对的根因在 LLVM/LLD 侧；内核构建目前以
  `-mllvm --disable-machine-sink` 规避，后续应在后端/链接器修复配对逻辑。

## 10. 镜像启动修复：翻译期跨页 look-ahead 不能触发取指故障

**现象**：ext4 镜像（`/init` 为静态 glibc hello）在用户态 `0x10ffa` 的
`BSTART.ICALL` 处立即收到精确 INSN 页故障（`trapno=0xc000000005000000`），
内核回退后 ICALL 以 `tgt=0` 跳 PC=0 → SIGSEGV → `Attempted to kill init`。

**根因**：`target/linx/translate.c` 的翻译期探查函数
`linx_try_fetch_code_u16()` 在 TB 首条指令位于页尾（`0x10fc6..0x10ffa` 块跨
`0x11000` 页面边界）时，用 `translator_lduw_end()` 偷看相邻的第二页。
`translator_ld()` 在第二页尚未 `get_page_addr_code_hostp()` 时会调用
`cpu_ldw_code_mmu()`，该访问会真实触发 `LINX_EXCP_INST_ACCESS_FAULT`：
QEMU 把该异常记为 `bi=0`、`report_bpc=tpc=0x10ffa`（ICALL 头），并用
`linx_acr_reset_block_state_for_header()` 清空该 ACR 保存的块状态（`tgt` 等）；
内核修复缺页后以 `RRAT_DEFAULT` 返回，ICALL 头的 `BARG.BPCN` 已为 0 → 跳 0。

**修复**：`patches/targets/linx64/qemu/0002-target-linx-nonfaulting-lookahead-peek.patch` ——
`linx_try_fetch_code_u16()` 遇到不属于当前 TB 首页（`!translator_is_same_page()`）
的地址时，先用 `probe_access_flags(..., nonfault=true)` 检查可执行权限；
不可访问则返回 false（look-ahead 失败），把真正的取指故障留给实际解码/执行
时发生（此时内核按 `tpc` 精确处理页，QEMU 不会清零正在执行的 ICALL 头状态）。
`target/linx/cpu.c` 保持基线，不再需要先前的 `0002` IRQ 保留补丁。

**验证**：最小静态用户态 ext4 测试镜像（`/init`=静态 hello）+ 修复后 `vmlinux`
（含 sbitmap/slub 修复）启动输出 `hello linx`，`LINX_EXIT_INIT code=0`，无
`user fault`/SIGSEGV（随后因 init 退出按 `panic=-1` 正常 panic，属预期）。

**内核侧同时固化**（均已收敛进 `patches/targets/linx64/kernel-7.1.8/0004-linx-core-workarounds.patch`）：
- `lib/sbitmap.c`：`sbitmap_init_node` 把 Linx i32 零扩展 ABI 造成的 `shift=0xffffffff` 视为自动哨兵。
- `mm/slub.c`：slub 快速路径判断同时识别编译器目标宏 `__LINX__`。
- `chapter10-kernel.sh` 按 `patches/targets/linx64/kernel-7.1.8/*.patch` 应用补丁并生成 `build/targets/linx64/lfs/boot/vmlinux-7.1.8-linx`。

## 11. i32 负返回值零扩展缺陷与热路径规避

**缺陷机制**：baseline Linx clang（LLVM 23）对 `int` 返回值按 `RetCC_Linx64`
`CCPromoteToType<i64>` 提升，`SelectionDAG::FoldConstantArithmetic` 折叠
`ANY_EXTEND` 常数时按 `isSExtCheaperThanZExt` 默认 false 走 `zextOrTrunc`，导致
`return -errno;`（如 `-EOPNOTSUPP`、`-ENOIOCTLCMD`、`-EINVAL`、`-ENXIO`）在
`a0` 中变成 `0x00000000ffffXXXX`，违反 linx64 符号扩展 ABI。调用方若用原始
`setc.lti/gei/eqi/nei` 比较负数（而不是 `c.sext.w`/`srliw`/`addw` 归一化后），
会把错误值当作正数，导致错误分支丢失。

**已修复热点**：`lockref_put_return()` 改 `long`、`fast_dput()` 的
`ret` 改 `long`（见 `patches/targets/linx64/kernel-7.1.8/0004-linx-core-workarounds.patch`）。

**其余热路径规避**：`patches/targets/linx64/kernel-7.1.8/0003-linx-kconfig-build.patch` 与 `0004-linx-core-workarounds.patch`
在 `include/linux/compiler_types.h` 增加 `LINX_SEXT_RETURN(v)`（`__LINX__ &&
__clang__` 下为 `int __linx_ret=(v); asm volatile("addw %0, zero, -> %0" : "+r"(__linx_ret)); __linx_ret;`，
其它编译器为空操作），并应用到：
- socket：`net/core/sock.c` 全部 `sock_no_*`（11 个 `-EOPNOTSUPP` + `sock_no_mmap -ENODEV`）、
  `net/netlink/af_netlink.c:netlink_ioctl`（`-ENOIOCTLCMD`）、
  `net/socket.c:sockfs_security_xattr_set`（`-EAGAIN`）；
- VFS：`fs/inode.c:no_open`（`-ENXIO`）、`fs/libfs.c:simple_nosetlease/empty_dir_setattr`、
  `fs/anon_inodes.c:anon_inode_setattr`、`fs/bad_inode.c` 全部 18 个 `-EIO` 返回；
- `kernel/sys.c` 5 个 weak `arch_prctl_spec_ctrl_*` / `arch_*_shadow_stack_status`（`-EINVAL`）；
- `kernel/time/alarmtimer.c` 的 `alarm_clock_getres/get_timespec`、`alarm_timer_create`、
  `alarm_timer_nsleep`、`alarmtimer_do_nsleep` 负错误返回；
- `drivers/tty/tty_io.c:hung_up_tty_fasync`、`drivers/base/cacheinfo.c` weak
  `cache_setup_acpi`/`early_cache_level`/`init_cache_level`/`populate_cache_leaves`、
  `drivers/base/platform.c:platform_probe_fail`、`mm/mmap.c:special_mapping_split`、
  `drivers/of/address.c:of_pci_address_to_resource`、`net/ethernet/eth.c:nvmem_get_mac_address`、
  `kernel/cred.c:set_security_override_from_ctx`。

**验证**：基线内核 `patch -Np1 --dry-run` 通过；当前内核树 reverse dry-run 通过；
`net/core/sock.o`、`net/netlink/af_netlink.o`、`fs/inode.o`、`fs/libfs.o`、
`fs/anon_inodes.o`、`net/socket.o`、`fs/bad_inode.o`、`kernel/sys.o`、
`kernel/time/alarmtimer.o`、`drivers/tty/tty_io.o`、`drivers/base/cacheinfo.o`、
`drivers/base/platform.o`、`mm/mmap.o`、`drivers/of/address.o`、`net/ethernet/eth.o`、
`kernel/cred.o` 全部编译通过，抽查各 stub 反汇编均在 `FRET` 前生成
`addw a0, zero, ->a0`。

**评估为低风险/不处理项（记录备查）**：
- `proc_pid_lookup`/`proc_task_lookup`/`do_mount_root`/`__destroy_inode`/`__fput`/
  `filemap_fault` 中的 `addi zero, 32` 经核对为普通 32 位掩码/位运算，不是负常数
  返回零扩展；
- `proc_pid_status` 调用 `arch_prctl_spec_ctrl_get` 前有 `c.sext.w` 归一化；
- `node_reclaim` stub 的返回值经 spill/reload（`swi`/`lwi`）恢复符号；
- `tsk_fork_get_node`（`CONFIG_NUMA=n`）、`CONFIG_IPV6=n` 的 `eafnosupport_*`、
  `CONFIG_IO_URING=n` 的 `io_uring_cmd_sock`、`CONFIG_UNICODE=n` 的
  `generic_ci_d_hash`、`CONFIG_NVMEM=n` 的 `nvmem_*`、`CONFIG_SECURITY=n` 相关
  stub 在当前 defconfig 下不进入关键热路径，暂以基线 clang 已知缺陷登记；
- `sock_ioctl`/`tty_ioctl` 等调用点部分比较已通过 `c.sext.w` 或 `addw` 归一化，且
  0013 已将主要协议默认 stub 返回值改为符号扩展。
