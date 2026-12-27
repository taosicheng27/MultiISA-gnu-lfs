<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU 系统模拟器架构源码分析（QEMU 10.2.50，含 LinxISA 目标与 LFS 五目标场景）

> 版本：V1.1.0（2026-12-26）
> 分析对象：工作区 QEMU 源码树 `src/targets/linx64/qemu-linx/`（`VERSION=10.2.50`），以及 `build/targets/linx64/host/` 下实际构建产物。
> 场景定位：
> - 以 **full-system / softmmu** 模拟为主，覆盖 QEMU 初始化、QOM/qdev、Machine、Memory API、TCG、设备模型、块层、字符/网络、virtio、QAPI/Monitor、迁移、GDB、Trace、构建系统等完整架构链路。
> - 以工作区实际支持的 `linx64-softmmu`（`qemu-system-linx64`）和 `linx64-linux-user`（`qemu-linx64`）为落地实例，并与 LFS 五目标（x86_64/aarch64/riscv64/loongarch64/linx64）的 QEMU 使用方式对应。
>
> 主要源码：
> - 入口/主循环/运行状态：`system/main.c`、`system/vl.c`、`system/runstate.c`、`system/cpus.c`、`util/main-loop.c`、`util/aio-posix.c`、`util/qemu-timer.c`
> - QOM/qdev/Machine/IRQ：`qom/object.c`、`include/qom/object.h`、`hw/core/qdev.c`、`include/hw/core/qdev.h`、`hw/core/machine.c`、`include/hw/core/boards.h`、`hw/core/irq.c`、`include/hw/core/irq.h`
> - 内存：`system/memory.c`、`system/physmem.c`、`include/system/memory.h`、`include/system/ramblock.h`、`include/exec/tlb-common.h`、`include/hw/core/cpu.h`、`accel/tcg/cputlb.c`
> - TCG/CPU：`accel/tcg/cpu-exec.c`、`accel/tcg/translate-all.c`、`accel/tcg/translator.c`、`accel/tcg/tb-maint.c`、`accel/tcg/tb-jmp-cache.h`、`accel/tcg/tcg-accel-ops*.c`、`tcg/tcg.c`、`tcg/region.c`、`include/tcg/tcg.h`、`include/exec/translation-block.h`、`target/linx/translate.c`、`target/linx/cpu.c`、`target/linx/cpu.h`、`target/linx/helper.c`
> - 设备/总线/固件：`hw/core/sysbus.c`、`hw/linx/virt.c`、`include/system/device_tree.h`、`system/device_tree.c`、`hw/virtio/virtio.c`、`include/hw/virtio/virtio.h`、`hw/virtio/virtio-mmio.c`、`include/hw/virtio/virtio-mmio.h`
> - 块层：`block/block-backend.c`、`block/io.c`、`include/block/block_int-common.h`、`include/block/block_int.h`、`block/file-posix.c`、`block/raw-format.c`
> - 字符/网络：`chardev/char.c`、`include/chardev/char.h`、`include/chardev/char-fe.h`、`include/net/net.h`、`net/net.c`、`net/slirp.c`
> - QAPI/Monitor/迁移/调试：`qapi/`、`qobject/`、`monitor/`、`migration/qemu-file.c`、`include/migration/vmstate.h`、`migration/vmstate.c`、`gdbstub/`、`trace/`、`docs/devel/`
> - 构建/目标配置：`configure`、`meson.build`、`configs/targets/linx64-softmmu.mak`、`target/linx/meson.build`、`hw/linx/meson.build`、`hw/linx/Kconfig`
>
> 实测构建与运行证据：
> - `build/targets/linx64/host/qemu-system-gtk/config-host.mak`：`SRC_PATH=.../src/targets/linx64/qemu-linx`、`TARGET_DIRS=linx64-softmmu`
> - `build/targets/linx64/host/qemu-static/config-host.mak`：`TARGET_DIRS=linx64-linux-user`
> - 实际二进制：`build/targets/linx64/host/qemu-system-gtk/qemu-system-linx64`（45,059,056 B，`QEMU emulator version 10.2.50`）、`build/targets/linx64/host/qemu-static/qemu-linx64`（26,341,672 B）
> - QEMU 自身文档：`docs/devel/{qom,qdev-api,memory,tcg,tcg-ops,multi-thread-tcg,reset,migration,tracing}.rst`、`docs/linxisa/{README.md,qemu-usage.md,bringup-plan.md}`
> - 相关既有分析：`docs/qemu-linx64-mbr-disk-boot.md`、`docs/qemu-linx64-device-programmable-structures.md`、四个主流架构的启动与设备结构文档
>
> 说明 1：本文分析的是工作区 QEMU 10.2.50 源码树的**通用架构**，但行号与具体行为以该树（含 LinxISA/PTO 补丁）为准。Linx 目标对 `accel/tcg/cpu-exec.c`、`tcg/tcg.c`、`target/linx/`、`hw/linx/virt.c` 等有定制扩展，文中在对应章节标注“Linx 扩展”或“工作区补丁”。
> 说明 2：QEMU 的上游官方架构文档位于 `docs/devel/`，本文以源码结构树 + 关键函数调用链为主，不复制官方 prose，而是给出“结构体/回调/数据结构/调用路径/实际配置”四位一体的源码级梳理。
> 说明 3：工作区中只有 linx64 目标在 `build/targets/linx64/host/` 下实际构建了 `qemu-system-linx64` 与 `qemu-linx64`；其余四个 LFS 目标通过 `config/targets/<t>/target.env` 的 `TARGET_QEMU_SYSTEM` 调用宿主预装的 `qemu-system-x86_64`/`qemu-system-aarch64`/`qemu-system-riscv64`/`qemu-system-loongarch64`，但同一份 QEMU 源码树中仍包含它们对应的 `configs/targets/*-softmmu.mak`、`target/<arch>/`、`hw/<arch>/` 源码。

## 1. 总体定位、分层架构与源码目录

### 1.1 QEMU 的两类模拟模式

```text
QEMU 可执行程序形态（本工作区 QEMU 10.2.50 树同时具备构建能力）
├── 系统模拟（system emulation / softmmu）
│   ├── 产物命名：qemu-system-<target>（本工作区实际：qemu-system-linx64）
│   ├── 目标配置：configs/targets/linx64-softmmu.mak
│   ├── 核心职责：
│   │   ├── 模拟完整机器（CPU + RAM + 中断控制器 + 定时器 + 总线 + 外设）
│   │   ├── 运行 guest 内核 + guest 用户态（LFS 五目标系统）
│   │   ├── 设备模型（MMIO/PIO/PCI/virtio/块/网络/字符）
│   │   └── 固件/内核装载（BIOS/UEFI/FDT/ELF/内核镜像）
│   ├── 典型使用：LFS 五目标 L4 根盘启动、Linx64 `-machine virt` 裸 ELF/MBR 引导
│   └── 关键目录：system/、hw/、target/、accel/、tcg/、block/、chardev/、net/、migration/
├── 用户态模拟（user-mode emulation / linux-user）
│   ├── 产物命名：qemu-<target>（本工作区实际：qemu-linx64）
│   ├── 目标配置：configs/targets/linx64-linux-user.mak
│   ├── 核心职责：
│   │   ├── 只模拟 CPU 指令与 syscall 翻译（guest Linux ELF -> host Linux syscall）
│   │   ├── 不模拟机器/设备/MMU 页表硬件（由 host kernel 负责）
│   │   └── 依赖 qemu-user 的 ELF loader、syscall 层、信号/线程映射
│   └── 典型使用：`vendor/qemu/bin/qemu-linx64` 直接运行静态/动态 Linx ELF
└── 辅助工具
    ├── qemu-img（磁盘镜像格式转换/检查）
    ├── qemu-nbd（块设备导出）
    ├── qemu-io / qemu-storage-daemon
    └── qemu-system 另有 monitor/QMP、gdbstub、trace、plugin 等运行时接口
```

```text
工作区实际 QEMU 目标与二进制（build/targets/linx64/host + 宿主 QEMU）
目标         LFS 使用的 QEMU 二进制                         构建来源/目标
──────────────────────────────────────────────────────────────────────────────────────────────
linx64       build/targets/linx64/host/qemu-system-gtk/     工作区源码 + linx64-softmmu
             qemu-system-linx64（45,059,056 B，10.2.50）
linx64       build/targets/linx64/host/qemu-static/qemu-linx64  工作区源码 + linx64-linux-user
             （26,341,672 B）
x86_64       $TARGET_QEMU_SYSTEM -> qemu-system-x86_64        宿主系统 QEMU（target.env）
aarch64      $TARGET_QEMU_SYSTEM -> qemu-system-aarch64       宿主系统 QEMU（target.env）
riscv64      $TARGET_QEMU_SYSTEM -> qemu-system-riscv64       宿主系统 QEMU（target.env）
loongarch64  $TARGET_QEMU_SYSTEM -> qemu-system-loongarch64   宿主系统 QEMU（target.env）
```

### 1.2 顶层目录职责树（源码树 `src/targets/linx64/qemu-linx/`）

```text
qemu-linx/（QEMU 10.2.50 源码树；顶层目录按职责划分）
├── 入口与系统生命周期
│   ├── system/main.c               main() / qemu_default_main()
│   ├── system/vl.c                 qemu_init() 参数解析、Machine/设备创建主流程
│   ├── system/cpus.c               vCPU 创建/启动、BQL、vm_stop/vm_start 等
│   ├── system/runstate.c           RunState、qemu_main_loop()、关停/复位请求
│   ├── system/runstate-action.c    关停/复位动作策略（-action）
│   ├── system/cpu-timers.c         虚机时钟/定时器列表（rtc/icount 等）
│   ├── system/rtc.c                墙钟/软 RTC 相关
│   └── replay/（顶层目录）         instruction record/replay
├── 对象模型与设备基础设施
│   ├── qom/object.c                QOM 类型系统、对象/类、属性、接口
│   ├── include/qom/object.h        Object/ObjectClass/TypeInfo 定义与宏
│   ├── hw/core/qdev.c              qdev 设备 realize/unrealize、总线/GPIO/property
│   ├── include/hw/core/qdev.h      DeviceState/DeviceClass/BusState/Property
│   ├── hw/core/machine.c           MachineClass/MachineState 公共逻辑、board init
│   ├── include/hw/core/boards.h    MachineClass/MachineState 结构定义
│   ├── hw/core/irq.c               qemu_irq / IRQState 通用引脚/中断抽象
│   ├── hw/core/sysbus.c            SysBusDevice / sysbus_mmio_map / sysbus_connect_irq
│   └── hw/core/reset.c             Resettable 通用复位框架
├── 内存子系统
│   ├── system/memory.c             MemoryRegion/AddressSpace/FlatView/dispatch
│   ├── system/physmem.c            物理地址空间读写、RAMBlock、TLB 页面映射辅助
│   ├── include/system/memory.h     MemoryRegion/Section/Ops/AddressSpace/FlatView
│   ├── include/system/ramblock.h   RAMBlock/RAMList/RamBlockAttributes
│   ├── system/memory_ldst*.inc     地址空间 load/store 模板
│   └── system/watchpoint.c         观察点/断点辅助
├── CPU 抽象与加速器
│   ├── include/hw/core/cpu.h       CPUState/CPUClass/CPUTLBEntryFull/CPUJumpCache
│   ├── cpu-target.c / cpu-common.c CPU 公共创建/复位/调试接口
│   ├── accel/accel-common.c        AccelClass/AccelOpsClass 公共逻辑
│   ├── accel/tcg/                  TCG 加速器实现（翻译执行、TLB、vCPU 线程）
│   │   ├── cpu-exec.c              cpu_exec()/cpu_exec_loop()/tb_lookup()/中断检查
│   │   ├── translate-all.c         tb_gen_code()/setjmp_gen_code()/代码缓存分配
│   │   ├── translator.c            translator_loop()（前端翻译循环）
│   │   ├── tb-maint.c              TB 哈希表/页关联/失效/flush
│   │   ├── cputlb.c                softmmu TLB fast/slow path、MMIO 分发、原子性
│   │   ├── tcg-accel-ops.c         TCG vCPU 线程策略选择（MTTCG/RR/icount）
│   │   └── tcg-accel-ops-*.c       mttcg / rr / icount 线程模型
│   ├── accel/kvm/（本树未配置 linx KVM 目标）
│   └── tcg/                        TCG IR 优化、寄存器分配、主机后端
│       ├── tcg.c                   TCGContext/TCGOp/优化/寄存器分配/代码生成
│       ├── tcg-op.c                TCGv API 与中间代码生成辅助
│       ├── region.c                代码缓存区分区/分配/查找/刷新
│       ├── x86_64/                 x86_64 主机后端（_tcg-target.c.inc）
│       ├── aarch64/                aarch64 主机后端
│       ├── riscv64/                riscv64 主机后端
│       ├── loongarch64/            loongarch64 主机后端
│       └── tci/ / tci.c            TCI 解释器后端（无 JIT 后端时）
├── 目标架构
│   └── target/
│       ├── linx/                   LinxISA 目标（本工作区定制）
│       │   ├── cpu.c / cpu.h       LinxCPU/CPULinxState/SSR/异常/MMU/TLB
│       │   ├── translate.c         Linx 指令 -> TCG IR（9656 行）
│       │   ├── helper.c            运行时 helper（SSR/FPU/Tile/timer/syscall）
│       │   ├── insn16/32/48/64.decode  decodetree 输入（指令解码）
│       │   ├── linx_opcode_*.h     自动生成 opcode 元数据
│       │   ├── first_use.c/.h      VECTOR/CUBE first-use/ECONFIG 校验
│       │   ├── tile_*.c/.h         Tile/Cube 扩展状态
│       │   ├── gdbstub.c           Linx GDB 寄存器读写
│       │   └── meson.build / Kconfig
│       ├── i386/ arm/ riscv/ loongarch/ ... 其它目标架构源码
│       └── Kconfig / meson.build
├── 硬件设备模型
│   └── hw/
│       ├── core/                   qdev/machine/sysbus/irq/reset/loader 等核心
│       ├── linx/                   Linx virt 机器
│       │   ├── virt.c              LinxVirtMachineState、UART/FDT/virtio/loader/reset/DFX
│       │   └── tile-state-dump.c   Tile 状态转储
│       ├── virtio/                 virtio 核心与传输层（virtio.c/virtio-mmio.c/virtio-pci.c）
│       ├── block/                  virtio-blk、IDE、NVMe 等块设备
│       ├── net/                    virtio-net、e1000、RTL8139 等网卡
│       ├── char/                   16550/PL011/NS16550 等串口
│       ├── intc/ timer/ rtc/ pci/ pci-host/ isa/ i2c/ display/ input/ ...
│       └── Kconfig / meson.build
├── 块设备层（与设备无关）
│   ├── block/                      BlockBackend、BDS 图、协程 I/O、格式/协议驱动
│   │   ├── block-backend.c         设备侧 BlockBackend 封装
│   │   ├── io.c                    bdrv_co_preadv/pwritev、请求切分/补洞
│   │   ├── raw-format.c            raw 格式驱动
│   │   ├── file-posix.c            POSIX 文件协议驱动
│   │   ├── qcow2.c                 qcow2 格式驱动
│   │   └── ...
│   ├── include/block/block*.h      BlockDriver/BlockDriverState/BdrvChild/权限
│   └── blockdev.c                   -drive/-blockdev/QMP 块配置
├── 字符/网络/显示/音频等前端后端
│   ├── chardev/char.c              Chardev 抽象与后端（stdio/socket/file/mux）
│   ├── chardev/char-fe.c           CharFrontend 前后端绑定/回调
│   ├── include/chardev/            char.h / char-fe.h
│   ├── net/net.c                   网络客户端/后端/队列/NetClientState
│   ├── net/slirp.c                 user-mode 网络（slirp）
│   ├── ui/                         GTK/SDL/VNC/console 等显示
│   └── audio/                      音频后端
├── 迁移/调试/监控/可观测性
│   ├── migration/                  migration 状态机、QEMUFile、VMState、postcopy
│   ├── include/migration/vmstate.h VMStateDescription/VMStateField 定义
│   ├── monitor/                    HMP/QMP monitor 实现
│   ├── qapi/                       QAPI schema 生成器与生成代码
│   ├── qobject/                    QObject/QDict/QList/QString 等动态对象
│   ├── gdbstub/                    GDB 远程调试协议（system/user 两侧）
│   ├── trace/                      trace 事件控制与后端（log/simple/ftrace）
│   ├── plugins/                    TCG 插件框架
│   └── replay/                     instruction record/replay
├── 通用工具/抽象
│   ├── util/                       main-loop、AioContext、定时器、QemuOpts、QemuThread...
│   ├── include/qemu/               osdep、timer、aio、thread、queue、log、error...
│   ├── include/system/             system emulation 公共头（memory/vl/runstate...）
│   ├── include/exec/               TCG 公共头（translation-block/tlb/cputlb/...）
│   └── include/hw/                 设备模型公共头（core/virtio/block/char...）
├── 构建系统
│   ├── configure                   shell 配置入口（target list、host/target 编译探测）
│   ├── meson.build / meson_options.txt  Meson 构建描述
│   ├── configs/targets/*.mak       目标默认配置（linx64-softmmu.mak 等）
│   └── scripts/ / python/          构建辅助脚本（decodetree、qapi 生成、mkvenv）
├── 固件/ROM 资产
│   ├── pc-bios/                    x86/ARM/RISC-V/LoongArch 固件/ROM 资产
│   ├── roms/                       固件源码子模块（edk2/seabios/opensbi/grub 等，视配置）
│   └── hw/linx/virt.c               Linx 无外部固件，使用内置 C 引导逻辑
└── 文档/测试
    ├── docs/devel/                  QEMU 内部原理/API 文档
    ├── docs/linxisa/                LinxISA 目标说明与 bring-up 计划
    └── tests/                       qtest/unit/acceptance 测试
```

### 1.3 运行时分层架构（从命令行到 guest 指令）

```text
QEMU 运行时分层（以 qemu-system-linx64 为例）
┌─────────────────────────────────────────────────────────────────────────────┐
│ 0. 命令行与配置层                                                            │
│    argv[] -> qemu_init() -> QemuOpts/QemuOptsList + QDict/keyval 解析        │
│    选项类别：-machine、-cpu、-m、-smp、-accel、-drive、-device、-netdev、    │
│              -chardev、-serial、-display、-append、-kernel、-initrd、-dtb、  │
│              -bios、-monitor、-trace、-s、-S、-no-reboot、-sandbox ...      │
│    产物：MachineState 属性、CPU 类型、设备/后端配置、QemuOpts 列表            │
└─────────────────────────────────────────────────────────────────────────────┘
                                  │
                                  ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│ 1. 全局子系统层（qemu_init_subsystems）                                      │
│    ├── module_call_init(MODULE_INIT_QOM)：执行所有 type_init() 注册类型       │
│    ├── module_call_init(MODULE_INIT_MIGRATION)：注册迁移相关模块             │
│    ├── runstate_init / monitor_init_globals / bdrv_init_with_whitelist      │
│    ├── qemu_init_main_loop：创建主 AioContext + 主循环 GSource               │
│    ├── qemu_init_clocks / cpu_timers_init：初始化 QEMU 时钟与定时器列表      │
│    └── os_setup_signal_handling / signal init（signalfd）                    │
└─────────────────────────────────────────────────────────────────────────────┘
                                  │
                                  ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│ 2. QOM 对象层（qom/object.c + include/qom/object.h）                         │
│    ├── TypeInfo -> TypeImpl -> ObjectClass/Object 实例                      │
│    ├── object_new_with_class() 创建 Machine、CPU、Device、Bus、Chardev 等    │
│    ├── 属性系统：ObjectProperty + PropertyInfo/DEFINE_PROP_*                 │
│    └── 类型安全转换：OBJECT_CHECK / OBJECT_DECLARE_TYPE 宏                   │
└─────────────────────────────────────────────────────────────────────────────┘
                                  │
                                  ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│ 3. Machine/Board 层（hw/core/machine.c + hw/<arch>/*.c）                     │
│    ├── current_machine = object_new_with_class(MachineClass)                │
│    ├── machine_run_board_init() -> machine_class->init(machine)             │
│    │   └── linx_virt_init(): 创建 RAM/CPU/UART/virtio-mmio/loader/FDT/reset  │
│    ├── 创建默认设备/CLI 设备（qemu_create_cli_devices / -device）             │
│    ├── 创建 CPU 对象（CPUClass）并 qemu_init_vcpu() 启动 vCPU 线程            │
│    └── 固件/内核装载（FDT/ACPI/ROM/ELF/linx_load_elf_disk）                   │
└─────────────────────────────────────────────────────────────────────────────┘
                                  │
                                  ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│ 4. 设备模型层（qdev + hw/）                                                  │
│    ├── DeviceState/DeviceClass：realize -> 资源初始化 -> 注册 VMState/Reset  │
│    ├── BusState：SysBus/PCI/virtio-bus/ISA/SCSI 等总线连接                    │
│    ├── MemoryRegion：RAM/ROM/MMIO/PIO/alias/container                        │
│    ├── qemu_irq：GPIO/中断引脚（Linx virtio IRQ 8..11、timer IRQ 4）          │
│    ├── 块设备：virtio-blk -> BlockBackend -> BDS 图                          │
│    ├── 网络设备：virtio-net -> NetClientState -> netdev user                 │
│    └── 字符设备：linx-uart -> CharFrontend -> Chardev(serial_hd(0)/stdio)    │
└─────────────────────────────────────────────────────────────────────────────┘
                                  │
                                  ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│ 5. 内存子系统层（system/memory.c + system/physmem.c + cputlb.c）             │
│    ├── AddressSpace（system_memory / cpu memory / DMA address space）        │
│    ├── MemoryRegion 树 -> FlatView（排序后的 FlatRange 列表 + dispatch）      │
│    ├── CPU TLB fast path（CPUTLBEntry: addr_read/write/code + addend）        │
│    ├── TLB miss -> tcg_ops->tlb_fill -> Linx linx_cpu_tlb_fill -> tlb_set_page│
│    └── MMIO slow path -> address_space_translate -> memory_region_dispatch   │
│        -> MemoryRegionOps->read/write/read_with_attrs/write_with_attrs       │
└─────────────────────────────────────────────────────────────────────────────┘
                                  │
                                  ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│ 6. TCG 翻译与执行层（accel/tcg + tcg/ + target/<arch>/translate.c）          │
│    ├── cpu_exec() -> cpu_exec_loop() -> tb_lookup() / tb_gen_code()          │
│    ├── tb_gen_code(): target translate_code (linx_translate_code)            │
│    │   -> translator_loop() -> TCG IR (TCGOp/TCGTemp)                        │
│    │   -> tcg_gen_code(): 优化/寄存器分配/主机后端编码 -> TranslationBlock   │
│    ├── cpu_loop_exec_tb(): 直接执行主机代码；TB 之间可 patch 直接跳转        │
│    ├── cpu_handle_interrupt(): 检查 CPU_INTERRUPT_HARD/exit_request -> 中断  │
│    └── cpu_handle_exception(): 处理 EXCP_* -> target do_interrupt            │
└─────────────────────────────────────────────────────────────────────────────┘
                                  │
                                  ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│ 7. 主机 OS / 后端层                                                         │
│    ├── Linux 线程（QemuThread/pthread）、事件循环（glib main loop/AioContext）│
│    ├── 文件/块 I/O（pread/pwrite/io_uring/线程池/协程）                       │
│    ├── 网络（slirp/tap/socket）、串口（stdio/socket）、显示（GTK/VNC）        │
│    └── 调试/监控（GDB stub、HMP/QMP、trace 后端、plugin）                     │
└─────────────────────────────────────────────────────────────────────────────┘
```

### 1.4 QEMU 初始化与主循环总流程（源码级）

```text
main(argc, argv)                                   [system/main.c:69]
├── qemu_init(argc, argv)                          [system/vl.c:2845]
│   ├── 注册选项列表（qemu_add_opts / qemu_add_drive_opts）
│   ├── 解析命令行（-machine/-cpu/-m/-smp/-drive/-device/-netdev/-append...）
│   ├── qemu_init_subsystems()                     [system/runstate.c:930；system/vl.c:2901 调用]
│   │   ├── os_set_line_buffering()
│   │   ├── module_call_init(MODULE_INIT_TRACE)
│   │   ├── qemu_init_cpu_list / qemu_init_cpu_loop / bql_lock()
│   │   ├── module_call_init(MODULE_INIT_QOM)      // 触发所有 type_init()
│   │   ├── module_call_init(MODULE_INIT_MIGRATION)
│   │   ├── runstate_init / monitor_init_globals
│   │   ├── bdrv_init_with_whitelist()             // 注册块驱动
│   │   └── socket_init()
│   ├── qemu_init_main_loop(&error_fatal)          [util/main-loop.c:160]
│   │   ├── qemu_init_clocks(qemu_timer_notify_cb)
│   │   ├── qemu_signal_init()（signalfd）
│   │   ├── qemu_aio_context = aio_context_new()
│   │   ├── qemu_notify_bh = qemu_bh_new(notify_event_cb)
│   │   └── 将 aio-context / io-handler 作为 GSource 挂到 glib main context
│   ├── cpu_timers_init()
│   ├── parse_memory_options() -> -m 解析到 MachineState
│   ├── qemu_create_machine(machine_opts_dict)     [system/vl.c:2190]
│   │   ├── select_machine() 选择 MachineClass（linx virt / q35 / virt ...）
│   │   ├── current_machine = object_new_with_class(machine_class)
│   │   ├── object_property_add_child(root, "machine", ...)
│   │   ├── qemu_create_machine_containers()（unattached/peripheral/...）
│   │   └── cpu_exec_init_all()
│   ├── qemu_disable_default_devices / qemu_setup_display / qemu_create_default_devices
│   ├── qemu_apply_machine_options()（设置 -machine 属性）
│   ├── phase_advance(PHASE_MACHINE_CREATED)
│   ├── configure_accelerators(argv[0])            // 选择 TCG/KVM 等
│   ├── phase_advance(PHASE_ACCEL_CREATED)
│   ├── qemu_create_late_backends()
│   ├── phase_advance(PHASE_LATE_BACKENDS_CREATED)
│   ├── qemu_init_board()                          [system/vl.c:2710]
│   │   ├── qemu_plugin_load_list()
│   │   ├── machine_run_board_init(current_machine, mem_path) [hw/core/machine.c:1661]
│   │   │   ├── machine_class->init(machine)       // 例：linx_virt_init()
│   │   │   └── phase_advance(PHASE_MACHINE_INITIALIZED)
│   │   ├── drive_check_orphaned()
│   │   └── realtime_init()
│   ├── qemu_create_cli_devices()                  [system/vl.c:2738]
│   │   ├── fw_cfg 设备创建
│   │   └── 遍历 -device 创建并 realize 设备（device_init_func / qmp_device_add）
│   ├── qemu_machine_creation_done()
│   ├── qmp_x_exit_preconfig()（非 preconfig 路径：启动 VM/loadvm/incoming）
│   ├── qemu_init_displays()
│   └── accel_setup_post / os_setup_post / resume_mux_open
├── qemu_default_main()                            [system/main.c:39]
│   ├── replay_mutex_lock(); bql_lock()
│   ├── status = qemu_main_loop()                  [system/runstate.c:903]
│   │   └── while (!main_loop_should_exit(&status))
│   │           main_loop_wait(false)              [util/main-loop.c:563]
│   │       ├── 收集 poll notifiers / gpollfds
│   │       ├── timeout = min(soonest timer deadline, poll timeout)
│   │       ├── os_host_main_loop_wait(timeout)（ppoll / WaitForMultipleObjects）
│   │       ├── qemu_clock_run_all_timers()
│   │       └── 期间 glib GSource 回调 aio-context/io-handler
│   ├── qemu_cleanup(status)
│   └── exit(status)
└── （macOS 模式 qemu_main 走后台线程；Linux 默认 main 线程进入 qemu_default_main）
```

```text
vCPU 线程与主线程的关系（默认 TCG）
主线程（main）
├── qemu_init() 创建 Machine/Device/CPU
├── qemu_init_vcpu(cpu) -> AccelOpsClass->create_vcpu_thread(cpu)
│   ├── MTTCG 模式：每个 vCPU 一个 QemuThread，入口 mttcg_cpu_thread_fn()
│   │   ├── bql_lock()；current_cpu = cpu；cpu_thread_signal_created()
│   │   ├── loop:
│   │   │   ├── qemu_process_cpu_events(cpu)
│   │   │   ├── if (cpu_can_run(cpu)) { bql_unlock(); tcg_cpu_exec(cpu); bql_lock(); }
│   │   │   └── 处理 EXCP_DEBUG/EXCP_HALTED/EXCP_ATOMIC
│   │   └── 退出时 tcg_cpu_destroy(); bql_unlock(); rcu_unregister_thread()
│   └── 单线程 TCG（RR/icount）：一个 "ALL CPUs/TCG" 线程轮转所有 vCPU
├── qemu_main_loop() 在主线程跑设备 I/O、定时器、QMP、AioContext
└── BQL（Big QEMU Lock）保护设备模型与全局状态；vCPU 在执行 TCG 代码时通常释放 BQL
```

### 1.5 构建系统与目标配置架构

```text
QEMU 构建链路（configure -> meson -> ninja）
1) ./configure
   ├── 解析 --target-list=linx64-softmmu / linx64-linux-user
   ├── 生成 config-host.mak（SRC_PATH、TARGET_DIRS、PYTHON、MESON、NINJA...）
   ├── 生成每个目标目录的 config-target.h / config-devices.h
   └── 调用 meson setup 生成 build.ninja
2) meson.build
   ├── 读取 configs/targets/*-softmmu.mak / *-linux-user.mak
   │   ├── TARGET_ARCH / TARGET_BASE_ARCH / TARGET_LONG_BITS
   │   ├── TARGET_XML_FILES（GDB XML）
   │   └── CONFIG_* 设备/特性宏
   ├── 合并同 TARGET_BASE_ARCH 的目标（target_base_arch）
   ├── 收集 target/<base>/ 源码（target/meson.build）
   ├── 收集 hw/<arch>/ 源码（hw/linx/meson.build -> virt.c、tile-state-dump.c）
   └── 生成可执行目标（target_name = target.split('-')[0]）：
       ├── qemu-system-<target_name>  (softmmu)
       ├── qemu-<target_name>         (linux-user)
       └── qemu-fuzz-<target_name> 等
3) ninja
   ├── 编译 target-specific objects 与通用 objects
   ├── 生成 qemu-system-linx64 / qemu-linx64
   └── 可选测试/工具（tests/unit、qemu-img 等）

实际 linx64 配置（configs/targets/linx64-softmmu.mak）
├── TARGET_ARCH=linx64
├── TARGET_BASE_ARCH=linx
├── TARGET_LONG_BITS=64
├── TARGET_NOT_USING_LEGACY_LDST_PHYS_API=y
└── TARGET_XML_FILES= gdb-xml/linx-core.xml

实际 host 构建配置（build/targets/linx64/host/qemu-system-gtk/config-host.mak）
├── SRC_PATH=$WORKSPACE/src/targets/linx64/qemu-linx
├── TARGET_DIRS=linx64-softmmu
├── GDB=/usr/bin/gdb-multiarch
├── PYTHON=.../pyvenv/bin/python3 -B
├── MESON=.../pyvenv/bin/meson
├── NINJA=/usr/bin/ninja
└── 输出：qemu-system-linx64（45,059,056 B）

实际 user-mode 构建配置（build/targets/linx64/host/qemu-static/config-host.mak）
├── SRC_PATH=同上
├── TARGET_DIRS=linx64-linux-user
└── 输出：qemu-linx64（26,341,672 B）

Linx 可选模型集成（meson.build:78-88）
├── 环境变量 LINX_MODEL_INCLUDE 指定外部 include 目录
├── 否则探测 ../../tools/model/include/linx/model/emulator/minst_record_c.h
└── 命中时给 TARGET_BASE_ARCH=linx 的目标追加 include 路径
    （helper.c 中通过 __has_include("linx/model/emulator/minst_record_c.h") 使用）
```

```text
QEMU 目标配置与代码目录对应（工作区源码树实际包含）
configs/targets/linx64-softmmu.mak   -> target/linx/ + hw/linx/ + 通用 system/
configs/targets/linx64-linux-user.mak -> target/linx/ + linux-user/
configs/targets/x86_64-softmmu.mak   -> target/i386/ + hw/i386/ ...
configs/targets/aarch64-softmmu.mak  -> target/arm/ + hw/arm/ ...
configs/targets/riscv64-softmmu.mak  -> target/riscv/ + hw/riscv/ ...
configs/targets/loongarch64-softmmu.mak -> target/loongarch/ + hw/loongarch/ ...
```

## 2. QOM 对象模型、qdev 设备模型与 Machine 架构

### 2.1 QOM（QEMU Object Model）类型系统

```text
QOM 核心数据结构（include/qom/object.h / qom/object.c）
├── struct Object {
│       ObjectClass *class;      // 首字段：指向该对象运行时类，支持 C 指针强制转换
│       ObjectFree *free;        // 释放函数
│       GHashTable *properties;  // 对象属性表
│       uint32_t ref;            // 引用计数
│       Object *parent;          // 父对象（形成 QOM 树）
│   }
├── struct ObjectClass {
│       Type type;               // 指向 TypeImpl
│       ... 虚函数/接口/属性 ...
│   }
├── struct TypeInfo {            // 静态类型描述（type_register_static 注册）
│       const char *name;        // 类型名（如 "linx-cpu" / "virt" / "virtio-mmio"）
│       const char *parent;      // 父类型名
│       size_t instance_size;    // 实例大小
│       size_t instance_align;
│       void (*instance_init)(Object *obj);
│       void (*instance_post_init)(Object *obj);
│       void (*instance_finalize)(Object *obj);
│       bool abstract;
│       size_t class_size;
│       void (*class_init)(ObjectClass *klass, const void *data);
│       void (*class_base_init)(ObjectClass *klass, const void *data);
│       const void *class_data;
│       const InterfaceInfo *interfaces;
│   }
└── TypeImpl（内部）：name/parent/class/instance_size/interfaces/ref...
```

```text
QOM 继承/初始化机制
├── 所有类型通过 `type_init(register_types)` 或 `OBJECT_DEFINE_TYPE*` 注册：
│   └── module_call_init(MODULE_INIT_QOM) 在 qemu_init_subsystems() 中集中执行
├── 父类字段必须位于子类结构体首部：
│   ├── DeviceState.parent_obj (Object)
│   ├── CPUState.parent_obj (DeviceState)
│   ├── LinxCPU.parent_obj (CPUState)
│   └── 因此 `OBJECT_CHECK`/`OBJECT_GET_CLASS` 可做运行时类型检查
├── 类初始化顺序：递归初始化父类 -> memcpy 父类 class -> 调用子类 class_init
├── 实例初始化顺序：父类 instance_init -> 子类 instance_init -> instance_post_init
├── 引用与销毁：
│   ├── object_new() / object_new_with_class() 分配并初始化实例
│   ├── object_ref()/object_unref() 管理 ref
│   ├── object_property_add_child()/object_property_add_link() 建立树/引用
│   └── object_unparent() 从 QOM 树摘除
└── 类型转换宏：
    ├── OBJECT_DECLARE_TYPE(InstanceType, ClassType, MODULE_OBJ_NAME)
    ├── OBJECT_DECLARE_SIMPLE_TYPE(InstanceType, MODULE_OBJ_NAME)
    ├── OBJECT_CHECK / OBJECT_GET_CLASS / OBJECT_CLASS_CHECK
    └── DECLARE_OBJ_CHECKERS / Y_CPU_TYPE_NAME 等派生宏
```

```text
QOM 属性系统（对象配置的核心）
├── 属性可以是：
│   ├── 普通 C 字段访问器（ObjectPropertyAccessor get/set）
│   ├── child 属性（object_property_add_child）
│   ├── link 属性（object_property_add_link，指向另一 QOM 对象）
│   └── 容器属性（object_property_add_new_container）
├── 访问流程：QMP/QemuOpts -> object_property_set_* -> Visitor -> property->set()
├── qdev 属性映射（include/hw/core/qdev-properties.h）：
│   ├── struct Property { name, info, offset, bitmask, defval, bitnr, ... }
│   ├── struct PropertyInfo { type, description, create, get, set, release, ... }
│   ├── DEFINE_PROP_UINT8/UINT16/UINT32/UINT64/BOOL/BIT/BIT64/STRING/LINK/ARRAY...
│   └── device_class_set_props(dc, props) 注册到 DeviceClass
└── Machine 属性示例：
    ├── -m / -smp / -machine 的属性通过 QDict/keyval 映射到 MachineState 字段
    ├── Linx virt 的 dfx-memwatch-* / cross-model-* 由 object_property_add_* 注册
    └── -device 的属性通过 qdev_prop_set_* / object_property_set_* 设置
```

```text
QOM 层次（以 Linx virt 为例）
/（根对象）
├── machine（TYPE_LINX_VIRT_MACHINE "virt"）
│   ├── unattached（容器）
│   ├── peripheral（容器）
│   ├── peripheral-anon（容器）
│   ├── cpu[0]（TYPE_LINX_CPU_LINX）
│   │   └── interrupt-controller 等属性/接口
│   ├── uart（LinxUARTState 中内嵌 MemoryRegion/CharFrontend；不是独立 QOM child）
│   ├── virtio-mmio[0..3]（SysBusDevice）
│   │   └── virtio-bus -> virtio-blk-device / virtio-net-device
│   └── ram（memory-backend）
├── sysbus（System bus）
├── memory / ioeventfd / ...
└── chardevs / netdevs / objects（由 -object/-chardev/-netdev 创建）
```

### 2.2 qdev 设备模型：DeviceState / BusState / realize 生命周期

```text
qdev 核心数据结构（include/hw/core/qdev.h）
├── struct DeviceClass {
│       ObjectClass parent_class;
│       DECLARE_BITMAP(categories, DEVICE_CATEGORY_MAX);
│       const char *fw_name; const char *desc;
│       const Property *props_; uint16_t props_count_;
│       bool user_creatable; bool hotpluggable;
│       DeviceReset legacy_reset;
│       DeviceRealize realize;       // 设备初始化（分配资源/连接总线）
│       DeviceUnrealize unrealize;   // 反初始化
│       DeviceSyncConfig sync_config;
│       const VMStateDescription *vmsd;  // 迁移状态描述
│       const char *bus_type;       // 设备挂接的总线类型
│   }
├── struct DeviceState {
│       Object parent_obj;
│       char *id;                    // -device id=
│       char *canonical_path;        // QOM 路径
│       bool realized;               // 是否已 realize
│       bool pending_deleted_event;
│       int hotplugged;
│       BusState *parent_bus;        // 所在总线
│       NamedGPIOListHead gpios;     // GPIO/IRQ 列表
│       NamedClockListHead clocks;   // 时钟输入/输出
│       BusStateHead child_bus;      // 子总线
│       ... reset/vmstate/...
│   }
├── struct BusState {
│       Object obj;
│       DeviceState *parent;         // 总线所属设备
│       char *name;
│       HotplugHandler *hotplug_handler;
│       int max_index; bool realized; bool full; int num_children;
│       BusChildHead children;       // 子设备（RCU 保护）
│       BusStateEntry sibling;
│       ResettableState reset;
│   }
└── struct BusClass {
│       ... 虚函数（realize/unrealize/check_address/reset...）...
│   }
```

```text
qdev 对象创建与 realize 路径
qdev_new("virtio-mmio") / qdev_new("virtio-blk-device")
└── object_new(name) -> 得到 DeviceState 派生对象（未 realize）
    ├── qdev_prop_set_bit / qdev_prop_set_uint* / qdev_prop_set_chr / ...
    └── qdev_realize_and_unref(dev, bus, errp)  [hw/core/qdev.c:279]
        └── object_property_set_bool(OBJECT(dev), "realized", true, errp)
            └── device_set_realized(Object *obj, bool value) [hw/core/qdev.c]
                ├── 检查 hotpluggable / migratable
                ├── 挂到 unattached 容器（若无 parent）
                ├── hotplug_handler_pre_plug()
                ├── dc->realize(dev, &local_err)   // 设备自己的 realize 回调
                ├── DEVICE_LISTENER_CALL(realize, Forward, dev)
                ├── 计算 canonical_path
                ├── 注册 VMState（qdev_get_vmsd(dev) 非空时）
                ├── resettable_state_clear(&dev->reset)
                ├── 递归 realize 子总线（child_bus）
                ├── hotplug_handler_plug()
                └── qatomic_store_release(&dev->realized, true)
```

```text
qdev 总线与设备挂接
├── 总线类型举例：
│   ├── System bus（sysbus）：SoC 内部 MMIO 设备（Linx UART/virtio-mmio、ARM virt 等）
│   ├── PCI bus：PCI/PCIe 设备（x86 Q35、virtio-pci 等）
│   ├── virtio-bus：virtio 设备与传输层（virtio-mmio / virtio-pci）
│   ├── ISA bus：传统 x86 外设
│   └── SCSI/IDE/I2C/SPI/USB 等
├── `-device` 创建流程：
│   ├── qemu_opts_foreach(qemu_find_opts("device"), device_init_func, ...)
│   ├── device_init_func -> qdev_device_add_from_qdict()
│   │   ├── 解析 driver=、bus=、id= 等 QDict
│   │   ├── qdev_new(driver) 创建实例
│   │   ├── qdev_set_id() / 属性设置（qdev_prop_set_*）
│   │   └── qdev_realize_and_unref(dev, bus, errp)
│   └── 若设备通过 QMP `device_add` 热插拔：qmp_device_add()
└── SysBus 设备（include/hw/core/sysbus.h）
    ├── struct SysBusDevice {
    │       DeviceState parent_obj;
    │       int num_mmio; struct { hwaddr addr; MemoryRegion *memory; } mmio[32];
    │       int num_pio; uint32_t pio[32];
    │   }
    ├── sysbus_init_mmio(dev, mr) / sysbus_init_irq(dev, &irq)
    ├── sysbus_mmio_map(dev, n, addr) -> memory_region_add_subregion(system_memory, ...)
    ├── sysbus_mmio_map_overlap(dev, n, addr, priority)
    └── sysbus_connect_irq(dev, n, irq) -> 将设备输出 IRQ 连到接收端 qemu_irq
```

```text
Linx virt 设备创建实例（hw/linx/virt.c）
├── 4 × virtio-mmio：
│   ├── vdev = qdev_new(TYPE_VIRTIO_MMIO)
│   ├── qdev_prop_set_bit(vdev, "force-legacy", false)
│   ├── qdev_prop_set_bit(vdev, "ioeventfd", false)
│   ├── qdev_prop_set_bit(vdev, "format_transport_address", true)
│   ├── sysbus_realize_and_unref(sbd, &error_fatal)
│   ├── sysbus_mmio_map(sbd, 0, 0x30001000 + i*0x200)
│   └── sysbus_connect_irq(sbd, 0, qemu_allocate_irq(linx_virt_set_irq, cpu0, 8+i))
├── -device virtio-blk-device,drive=vd0
│   └── 自动挂到 virtio-mmio 总线（实际 slot 3 / 0x30001600 / IRQ11）
├── -device virtio-net-device,netdev=n0
│   └── 自动挂到 virtio-mmio 总线（实际 slot 2 / 0x30001400 / IRQ10）
└── UART 不是独立 qdev：
    ├── LinxUARTState 直接内嵌在 LinxVirtMachineState 中
    ├── linx_uart_init() 手工 memory_region_init_io + add_subregion + CharFrontend 初始化
    └── 这种“内嵌在 machine state 中的设备”在小 machine 中很常见
```

### 2.3 Machine / Board 模型

```text
Machine 核心数据结构（include/hw/core/boards.h）
├── struct MachineClass {
│       ObjectClass parent_class;
│       const char *family; char *name; const char *alias; const char *desc;
│       void (*init)(MachineState *state);          // board 初始化入口
│       void (*reset)(MachineState *state, ResetType type);
│       void (*wakeup)(MachineState *state);
│       int (*kvm_type)(...); int (*hvf_get_physical_address_range)(...);
│       BlockInterfaceType block_default_type; int units_per_default_bus;
│       int max_cpus; int min_cpus; int default_cpus;
│       unsigned no_serial:1, no_parallel:1, no_floppy:1, no_cdrom:1, ...
│       const char *default_machine_opts;
│       const char *default_boot_order;
│       const char *default_display;
│       const char *default_nic;
│       GPtrArray *compat_props;
│       const char *hw_version;
│       ram_addr_t default_ram_size;
│       const char *default_cpu_type;
│       bool has_hotpluggable_cpus;
│       const char *default_ram_id;
│       HotplugHandler *(*get_hotplug_handler)(...);
│       bool (*hotplug_allowed)(...);
│       CpuInstanceProperties (*cpu_index_to_instance_props)(...);
│       const CPUArchIdList *(*possible_cpu_arch_ids)(...);
│       ... create_default_memdev ...
│   }
├── struct MachineState {
│       Object parent_obj;
│       void *fdt; char *dtb; char *dumpdtb;       // 设备树生成/输入/输出
│       char *dt_compatible; int phandle_start;
│       bool dump_guest_core; bool mem_merge;
│       bool usb; bool usb_disabled;
│       char *firmware; bool iommu; bool suppress_vmdesc;
│       bool enable_graphics;
│       ConfidentialGuestSupport *cgs;
│       HostMemoryBackend *memdev;
│       MemoryRegion *ram;                          // 默认 RAM MemoryRegion
│       DeviceMemoryState *device_memory;
│       ram_addr_t ram_size; ram_addr_t maxram_size; uint64_t ram_slots;
│       BootConfiguration boot_config;
│       char *kernel_filename; char *kernel_cmdline;
│       char *shim_filename; char *initrd_filename;
│       const char *cpu_type;
│       AccelState *accelerator;
│       CPUArchIdList *possible_cpus;
│       CpuTopology smp; SmpCache smp_cache;
│       struct NVDIMMState *nvdimms_state;
│       struct NumaState *numa_state;
│       bool acpi_spcr_enabled;
│   }
```

```text
Machine 创建与初始化阶段（MachineInitPhase，include/hw/core/qdev.h:1124）
PHASE_NO_MACHINE
  -> qemu_create_machine()：
     ├── select_machine() 从 -machine / 默认 machine 选择 MachineClass
     ├── object_new_with_class(OBJECT_CLASS(machine_class))
     ├── object_property_add_child(root, "machine", ...)
     ├── 附加 machine 容器: unattached/peripheral/peripheral-anon
     └── phase_advance(PHASE_MACHINE_CREATED)
  -> configure_accelerators()：
     └── 选择 AccelClass（本工作区 linx: tcg）并设置 current_machine->accelerator
     └── phase_advance(PHASE_ACCEL_CREATED)
  -> qemu_create_late_backends()：
     └── 创建 memory-backend-* 等后续后端
     └── phase_advance(PHASE_LATE_BACKENDS_CREATED)
  -> qemu_init_board()：
     ├── qemu_plugin_load_list()
     └── machine_run_board_init()：
        ├── replay_checkpoint(CHECKPOINT_INIT)
        ├── 检查 RAM 上限/默认 RAM 后端/USB/NUMA/CPU 类型
        ├── accel_init_interfaces(ACCEL_GET_CLASS(machine->accelerator))
        ├── machine_class->init(machine)       // 例：linx_virt_init(machine)
        └── phase_advance(PHASE_MACHINE_INITIALIZED)
  -> qemu_create_cli_devices() + qemu_machine_creation_done()：
     └── phase_advance(PHASE_MACHINE_READY)（由 qdev_machine_creation_done 触发）
说明：
  - 只有 PHASE_MACHINE_READY 之后才允许热插拔设备/非 preconfig QMP 命令
  - machine_class->init 中创建的是 cold-plugged 设备（如 Linx CPU/UART/virtio-mmio）
```

```text
Linx virt 的 MachineClass/MachineState 映射（hw/linx/virt.c）
├── TYPE_LINX_VIRT_MACHINE = MACHINE_TYPE_NAME("virt") = "virt"
├── struct LinxVirtMachineState {
│       MachineState parent_obj;
│       LinxCPU *cpu[4]; unsigned pe_count; LinxCore4State core4;
│       hwaddr entry; bool entry_valid; hwaddr initial_sp;
│       hwaddr exit_trampoline; hwaddr fdt_addr;
│       qemu_irq virtio_irq[4]; LinxUARTState uart;
│       DFX: dfx_memwatch_addr/len/stop; MemoryRegion dfx_memwatch;
│       uint8_t *dfx_ram_ptr;
│       char *cross_model_dump; char *cross_model_tile_dump;
│       uint64_t cross_model_address; uint32_t cross_model_size;
│       bool cross_model_dump_pending; Notifier cross_model_shutdown_notifier;
│   }
├── linx_virt_instance_init(): 设置 DFX 默认值 + 注册 dfx-memwatch-*/cross-model-* 属性
├── linx_virt_machine_class_init():
│   ├── mc->desc = "QEMU LinxISA Virtual Machine"
│   ├── mc->init = linx_virt_init
│   ├── mc->default_cpu_type = TYPE_LINX_CPU_LINX
│   ├── mc->default_cpus = 1
│   ├── mc->max_cpus = 4
│   ├── mc->default_ram_id = "linx.virt.ram"
│   └── mc->default_ram_size = 128 * MiB
└── type_init(linx_virt_machine_register_types) -> type_register_static(&linx_virt_machine_info)
```

### 2.4 中断引脚（qemu_irq）、复位（Resettable）与设备状态钩子

```text
qemu_irq / IRQState（include/hw/core/irq.h）
├── struct IRQState {
│       Object parent_obj;
│       qemu_irq_handler handler;   // 接收端回调
│       void *opaque;               // 接收端私有数据
│       int n;                      // 引脚/中断号
│   }
├── qemu_allocate_irq(handler, opaque, n) / qemu_allocate_irqs(...)
├── qemu_set_irq(irq, level) -> irq->handler(irq->opaque, irq->n, level)
├── qemu_irq_raise / qemu_irq_lower / qemu_irq_pulse
└── qemu_irq_is_connected(irq)（irq != NULL）
使用示例：
├── Linx virtio-mmio：qemu_allocate_irq(linx_virt_set_irq, cpu0, irq)
│   └── 设备调用 qemu_set_irq 时 -> linx_virt_set_irq -> CPU INTC IPENDING
└── 设备内部 IRQ 输出通过 sysbus_connect_irq 或手工 qemu_irq 数组连接
```

```text
Resettable 框架（include/hw/core/resettable.h + hw/core/reset.c）
├── ResetType: COLD / SNAPSHOT_LOAD / WAKEUP / S390_CPU_INITIAL / S390_CPU_NORMAL
├── struct ResettablePhases { enter, hold, exit }
├── struct ResettableClass {
│       InterfaceClass parent_class;
│       ResettablePhases phases;
│       ResettableGetState get_state;
│       ResettableChildForeach child_foreach;  // 按 qbus 树遍历，而不是 QOM 树
│   }
├── struct ResettableState { unsigned count; bool hold_phase_pending; bool exit_phase_in_progress; }
├── 复位阶段顺序：enter -> hold -> exit
│   ├── enter: 复位本地状态，不得读写 guest 内存/拉 IRQ
│   ├── hold:  所有对象 enter 后执行，可影响其它对象（常用于 legacy reset 回调）
│   └── exit:  释放复位，可做外部副作用
├── 两种注册 API：
│   ├── 现代设备：class_init 中 resettable_class_set_parent_phases(rc, enter, hold, exit, ...)
│   └── legacy：qemu_register_reset(func, opaque) / qemu_register_reset_nosnapshotload(...)
│       └── 内部用 TYPE_LEGACY_RESET 对象 + resettable_hold 包装
├── qemu_devices_reset(type) -> resettable_reset(root_reset_container, type)
└── Linx 机器/CPU 示例：
    ├── linx_cpu_class_init: resettable_class_set_parent_phases(rc, NULL,
    │       linx_cpu_reset_hold, NULL, &lcc->parent_phases)
    ├── linx_virt_init 末尾: qemu_register_reset(linx_virt_reset, s)
    └── QEMU reset 请求（system_reset / cpu reset）-> qemu_devices_reset(RESET_TYPE_COLD)
        -> linx_cpu_reset_hold() + linx_virt_reset() 设置 PC/SP/RA/A0-A2
```

```text
设备的其它生命周期/服务钩子
├── VMState（迁移/快照）：
│   ├── DeviceClass.vmsd 或 qdev_get_vmsd(dev) 指向 VMStateDescription
│   ├── device_set_realized() 自动 vmstate_register_with_alias_id()
│   └── CPU 设备使用 VMState + cpu vmsd 保存寄存器/SSR/状态
├── GPIO/Clock：
│   ├── NamedGPIOList（qdev_init_gpio_in/out_named）
│   └── NamedClockList（qdev_init_clock_in/out）
├── Hotplug：
│   ├── HotplugHandler（总线/机器实现 pre_plug/plug/unplug）
│   ├── qdev_get_hotplug_handler(dev) -> bus/machine 查找
│   └── qdev_unrealize() / qdev_simple_device_unplug_cb()
└── 错误处理：
    ├── Error **errp / error_setg() / error_report_err()
    └── realize 失败时回滚/卸载设备，qemu_machine_creation_done 校验孤儿 drive
```

## 3. 主循环、事件循环、线程模型、锁与时钟

### 3.1 主循环与 AioContext / BH / QEMUTimer

```text
主循环核心数据结构（include/qemu/aio.h + util/main-loop.c）
├── struct AioContext {
│       GSource source;                  // 可作为 glib 主循环 source
│       QemuRecMutex lock;               // AioContext 内部锁
│       struct BdrvGraphRWlock *bdrv_graph;
│       AioHandlerList aio_handlers;     // fd 事件处理器列表
│       AioHandlerList deleted_aio_handlers;
│       uint32_t notify_me;              // aio_notify 唤醒优化计数
│       QemuLockCnt list_lock;           // 保护 handler 列表
│       BHList bh_list;                  // 待执行 bottom halves
│       QSIMPLEQ_HEAD(, BHListSlice) bh_slice_list;
│       bool notified; EventNotifier notifier;  // 唤醒其他线程/AioContext
│       QSLIST_HEAD(, Coroutine) scheduled_coroutines;
│       QEMUBH *co_schedule_bh;
│       int thread_pool_min/max;
│       struct ThreadPoolAio *thread_pool;
│       ... linux_aio / io_uring ...
│       QEMUTimerListGroup tlg;            // 每 clock type 一个 QEMUTimerList
│   }
├── QEMUBH（bottom half，include/qemu/main-loop.h / include/qemu/aio.h）：
│   ├── 表示“延后到事件循环执行的回调”
│   ├── qemu_bh_new()/aio_bh_new() 创建；qemu_bh_schedule()/aio_bh_schedule_oneshot()
│   ├── aio_bh_poll() 在 aio_poll / main_loop_wait 中执行
│   └── 用于：设备延迟工作、I/O completion、QMP dispatch、DMA 回调等
├── QEMUTimer（include/qemu/timer.h）：
│   ├── struct QEMUTimer {
│   │       int64_t expire_time;   // 绝对时间（ns 或 clock scale）
│   │       QEMUTimerList *timer_list;
│   │       QEMUTimerCB *cb;       // 到期回调
│   │       void *opaque;
│   │       QEMUTimer *next;
│   │       int attributes; int scale;
│   │   }
│   ├── 每个 QEMUClockType 对应一个 QEMUTimerList（main_loop_tlg.tl[type]）
│   ├── timer_mod_ns()/timer_del() 调整/删除定时器
│   └── qemu_clock_run_all_timers() 在主循环中运行到期定时器
└── QEMU 时钟类型：
    ├── QEMU_CLOCK_REALTIME：宿主实时时间（受系统时间/挂起影响）
    ├── QEMU_CLOCK_VIRTUAL：虚拟机运行时间（VM 暂停时停止；Linx timer 使用）
    ├── QEMU_CLOCK_HOST：宿主墙钟（反映 NTP 调整，VM 暂停仍走）
    └── QEMU_CLOCK_VIRTUAL_RT：icount 模式 warp 用实时时钟
```

```text
main_loop_wait()（util/main-loop.c:563）
void main_loop_wait(int nonblocking)
├── MainLoopPoll mlpoll = { state=FILL, timeout=UINT32_MAX, pollfds=gpollfds }
├── if (nonblocking) mlpoll.timeout = 0
├── g_array_set_size(gpollfds, 0)
├── notifier_list_notify(&main_loop_poll_notifiers, &mlpoll)  // 收集 fd/timeout
├── timeout_ns = min(mlpoll.timeout * SCALE_MS,
│                    timerlistgroup_deadline_ns(&main_loop_tlg))
├── ret = os_host_main_loop_wait(timeout_ns)  // ppoll / WaitForMultipleObjects
├── mlpoll.state = ret < 0 ? ERR : OK
├── notifier_list_notify(&main_loop_poll_notifiers, &mlpoll)  // 分发事件
├── if (icount_enabled()) icount_start_warp_timer()
└── qemu_clock_run_all_timers()  // 运行到期 QEMUTimer

qemu_init_main_loop()（util/main-loop.c:160）
├── qemu_init_clocks(qemu_timer_notify_cb)  // 初始化各 clock/timerlist
├── qemu_signal_init()                      // signalfd -> qemu_set_fd_handler
├── qemu_aio_context = aio_context_new()
├── qemu_set_current_aio_context(qemu_aio_context)
├── qemu_notify_bh = qemu_bh_new(notify_event_cb, NULL)
├── src = aio_get_g_source(qemu_aio_context); g_source_attach(src, NULL)
└── src = iohandler_get_g_source(); g_source_attach(src, NULL)
```

```text
AioContext 事件分发（util/aio-posix.c）
├── aio_poll(ctx, blocking)：
│   ├── 断言在 ctx 所属线程执行
│   ├── 计算 timeout / fdmon poll（epoll/io_uring/poll）
│   ├── aio_dispatch_handlers() 调用 AioHandler 的 io_read/io_write
│   ├── aio_bh_poll(ctx) 执行 pending BH
│   ├── 处理 scheduled_coroutines / thread_pool completions
│   └── 返回是否有进展
├── qemu_aio_context 是主循环 AioContext（主线程）
├── iohandler_ctx 是独立 AioContext（供 iohandler 使用，避免递归 aio_poll）
└── 设备/块层可通过 aio_set_fd_handler() 注册 fd 事件到指定 AioContext
```

### 3.2 线程模型：MTTCG / RR / icount 与 vCPU 执行

```text
AccelClass / AccelOpsClass（include/accel/accel-ops.h）
├── struct AccelClass {
│       ObjectClass parent_class;
│       const char *name;
│       AccelOpsClass *ops;
│       int (*init_machine)(AccelState *as, MachineState *ms);
│       bool (*cpu_common_realize)(CPUState *cpu, Error **errp);
│       void (*cpu_common_unrealize)(CPUState *cpu);
│       void (*setup_post)(AccelState *as);
│       void (*pre_resume_vm)(AccelState *as, bool step_pending);
│       ... gdbstub_supported_sstep_flags / allowed / compat_props ...
│   }
├── AccelOpsClass（由 accel_init_interfaces/accel_init_machine 填充）：
│   ├── create_vcpu_thread(cpu)       // 创建 vCPU 线程策略
│   ├── kick_vcpu_thread(cpu)         // 强制 vCPU 退出 TB（SIG_IPI/条件变量）
│   ├── handle_interrupt(cpu, mask)   // 注入中断通知
│   ├── cpu_reset_hold(cpu)
│   ├── supports_guest_debug / insert_breakpoint / remove_breakpoint
│   └── get_virtual_clock / get_elapsed_ticks
└── TCG 配置：
    ├── accel/tcg/tcg-all.c 注册 TYPE_TCG_ACCEL（"tcg"）
    └── tcg_accel_ops_init() 根据 qemu_tcg_mttcg_enabled() 选择：
        ├── MTTCG：mttcg_start_vcpu_thread / tcg_kick_vcpu_thread / tcg_handle_interrupt
        ├── RR：rr_start_vcpu_thread / rr_kick_vcpu_thread
        └── icount：icount_handle_interrupt / icount_get
```

```text
MTTCG vCPU 线程（accel/tcg/tcg-accel-ops-mttcg.c:65）
mttcg_cpu_thread_fn(arg=cpu)
├── rcu_register_thread(); rcu_add_force_rcu_notifier()
├── tcg_register_thread(); bql_lock(); qemu_thread_get_self(cpu->thread)
├── cpu->thread_id = qemu_get_thread_id()
├── cpu->neg.can_do_io = true; current_cpu = cpu
├── cpu_thread_signal_created(cpu); qemu_guest_random_seed_thread_part2()
├── do {
│       qemu_process_cpu_events(cpu);
│       if (cpu_can_run(cpu)) {
│           int r;
│           bql_unlock();
│           r = tcg_cpu_exec(cpu);          // 见第 5 章 cpu_exec
│           bql_lock();
│           switch (r) {
│           case EXCP_DEBUG: cpu_handle_guest_debug(cpu); break;
│           case EXCP_HALTED: break;
│           case EXCP_ATOMIC: bql_unlock(); cpu_exec_step_atomic(cpu); bql_lock();
│           default: break;
│           }
│       }
│   } while (!cpu->unplug || cpu_can_run(cpu));
├── tcg_cpu_destroy(cpu); bql_unlock(); rcu_remove_force_rcu_notifier()
└── return NULL

mttcg_start_vcpu_thread(cpu)
├── tcg_cpu_init_cflags(cpu, max_cpus > 1)
├── snprintf(thread_name, "CPU %d/TCG", cpu_index)
└── qemu_thread_create(cpu->thread, thread_name, mttcg_cpu_thread_fn, cpu, JOINABLE)
```

```text
RR 单线程 TCG（accel/tcg/tcg-accel-ops-rr.c）
├── 所有 vCPU 共享一个 "ALL CPUs/TCG" 线程
├── rr_cpu_thread_fn 内部轮转 CPU_NEXT(cpu)，通过 qemu_cpu_kick/rr_current_cpu 让出
├── 适用：单线程 TCG（-accel tcg,thread=single 或 icount）
└── Linx Core4 文档建议：
    `-smp 4 -accel tcg,thread=single`（Core4 collective 同步更新 peer 架构状态；
    `docs/linxisa/qemu-usage.md` 明确要求四 PE 用单线程 TCG）
```

```text
BQL（Big QEMU Lock）与并发同步机制
├── BQL 是全局互斥锁（QemuMutex bql；system/cpus.c:423-435 初始化）
│   ├── bql_lock()/bql_unlock()（宏封装，带 file/line）
│   ├── bql_locked() 基于 TLS (QEMU_DEFINE_STATIC_CO_TLS) 跟踪
│   ├── BQL_LOCK_GUARD() RAII 风格自动释放
│   └── qemu_cond_wait_bql(cond) 等待并释放/重获 BQL
├── vCPU 执行 TCG 生成代码时通常 bql_unlock()
│   ├── 进入设备模型/MMIO slow path/异常时按需获取 BQL
│   ├── cpu_exec_loop 的 cpu_handle_interrupt() 在检查 interrupt_request 时 bql_lock()
│   └── mttcg_cpu_thread_fn 在 tcg_cpu_exec 外持有 BQL，执行内释放
├── RCU（include/qemu/rcu.h）：
│   ├── RCU 读侧保护 MemoryRegion/FlatView、CPU 列表、RAMBlock 列表等
│   ├── rcu_read_lock() / RCU_READ_LOCK_GUARD()
│   └── 更新侧通过 call_rcu/rcu_free 延迟释放
├── mmap_lock（include/exec/mmap-lock.h）：
│   ├── 保护 TCG 代码生成缓冲区/翻译页锁
│   └── tb_gen_code() 外层 qemu_thread_jit_write() + mmap_lock()
├── 其它锁：
│   ├── AioContext.lock（递归锁）
│   ├── BdrvGraphRWlock（块图读写锁，GRAPH_RDLOCK/GRAPH_WRLOCK）
│   ├── QemuMutex/QemuSpin/QemuLockCnt 等基础同步原语
│   └── memory_region 拓扑更新使用 RCU + 锁
└── 调试/锁断言：
    ├── qemu_mutex_lock_iothread()/bql_lock()
    └── 多数全局 API 注释明确要求 “called with BQL held”
```

### 3.3 RunState 与 VM 生命周期/关停/复位

```text
RunState 枚举（QAPI 生成，qapi-types-run-state.h）
RUN_STATE_DEBUG
RUN_STATE_INMIGRATE
RUN_STATE_INTERNAL_ERROR
RUN_STATE_IO_ERROR
RUN_STATE_PAUSED
RUN_STATE_POSTMIGRATE
RUN_STATE_PRELAUNCH
RUN_STATE_FINISH_MIGRATE
RUN_STATE_RESTORE_VM
RUN_STATE_RUNNING
RUN_STATE_SAVE_VM
RUN_STATE_SHUTDOWN
RUN_STATE_SUSPENDED
RUN_STATE_WATCHDOG
RUN_STATE_GUEST_PANICKED
RUN_STATE_COLO
RUN_STATE__MAX
```

```text
VM 状态机与通知
├── runstate_set(new_state): 设置全局当前状态，触发状态变化
├── vm_state_notify(running, state)（system/runstate.c:354）
│   ├── 遍历 vm_change_state_head 链表
│   ├── running=true: prepare_cb 正序 -> cb/cb_ret 正序
│   └── running=false: 逆序执行 prepare_cb/cb
├── qemu_add_vm_change_state_handler() / qdev_add_vm_change_state_handler()
│   └── 设备/块层/迁移注册回调，按 VM 启停调整行为
├── vm_start()/vm_stop()/vm_resume()/vm_prepare_start()
│   ├── pause_all_vcpus()/resume_all_vcpus()
│   ├── qemu_clock_enable(QEMU_CLOCK_VIRTUAL, running)（暂停时虚拟时钟停）
│   └── runstate_set(...)
└── 关机/复位/暂停请求：
    ├── qemu_system_shutdown_request(cause) / qemu_system_shutdown_request_with_code()
    ├── qemu_system_reset_request(cause)
    ├── qemu_system_powerdown_request()
    ├── qemu_system_vmstop_request(state)
    └── qemu_system_debug_request()
```

```text
主循环退出判断（system/runstate.c:844 main_loop_should_exit）
main_loop_should_exit(&status)
├── qemu_debug_requested() -> vm_stop(RUN_STATE_DEBUG)
├── qemu_suspend_requested() -> qemu_system_suspend()
├── qemu_shutdown_requested():
│   ├── qemu_kill_report(); qemu_system_shutdown(request)
│   ├── shutdown_action == PAUSE -> vm_stop(RUN_STATE_SHUTDOWN)
│   └── 否则设置 exit status（guest panic / shutdown_exit_code）并 return true
├── qemu_reset_requested():
│   ├── pause_all_vcpus(); qemu_system_reset(request); resume_all_vcpus()
│   └── 若不在 RUNNING/INMIGRATE/FINISH_MIGRATE -> runstate_set(PRELAUNCH)
├── qemu_wakeup_requested(): wakeup notifier + resume_all_vcpus
├── qemu_powerdown_requested(): qemu_system_powerdown()
└── qemu_vmstop_requested(&r): vm_stop(r)
```

```text
Linx L4 关机路径（源码级，与 system/runstate.c 衔接）
guest systemd poweroff
└── kernel/reboot.c: LINUX_REBOOT_CMD_POWER_OFF
    ├── 串口打印 LINX_REBOOT sys magic1=0xfee1dead magic2=0x28121969 cmd=0x4321fedc
    ├── kernel_power_off -> machine_power_off -> pm_power_off = lisc_shutdown()
    │   ├── 打印 "LINX_REBOOT lisc_shutdown"
    │   └── 执行 BSTART.std fall; ebreak 1; c.bstop
    └── QEMU HELPER(linx_ebreak)：
        └── ACR!=2 且 imm==1 -> qemu_system_shutdown_request(SHUTDOWN_CAUSE_GUEST_SHUTDOWN)
            ├── cpu_loop_exit_noexc(cs)
            ├── main_loop_should_exit() 检测 shutdown_requested
            └── qemu_system_shutdown() -> qemu_cleanup() -> exit(0)
对照：
  Linx 的 test finisher（写 0x10009000/4）走 linx_finish_guest() ->
  qemu_system_shutdown_request_with_code(SHUTDOWN_CAUSE_GUEST_SHUTDOWN, exit_code)
  同样最终进入 main_loop_should_exit()。
```

### 3.4 时钟与定时器语义（QEMU_CLOCK_*）

```text
QEMU 时钟模型（include/qemu/timer.h + util/qemu-timer.c）
├── QEMU_CLOCK_REALTIME（0）：
│   ├── 宿主实时时钟（clock_gettime(CLOCK_REALTIME) / qemu_clock_get_ns）
│   └── 受宿主时间变化/挂起影响；用于真实时间相关设备
├── QEMU_CLOCK_VIRTUAL（1）：
│   ├── 虚拟机运行时间；VM 暂停时停止
│   ├── Linx timer 使用：
│   │   ├── SSR_A1_TIMER_TIME 读 = qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL)
│   │   ├── SSR_A1_TIMER_TIMECMP 写 -> timer_mod_ns(env->timer, value)
│   │   └── QEMUTimer 回调 linx_timer_cb 置 IPENDING bit4
│   └── 设备 timer 通常用 QEMU_CLOCK_VIRTUAL（如 virtio-net 队列）
├── QEMU_CLOCK_HOST（2）：
│   └── 宿主墙钟（CLOCK_REALTIME 校正后），用于 RTC/日历设备
└── QEMU_CLOCK_VIRTUAL_RT（3）：
    └── icount 模式下 warp 用实时时钟

定时器列表：
main_loop_tlg.tl[QEMU_CLOCK_MAX]
├── timerlist_new(type, notify_cb) 创建
├── timer_init_ns/us/ms(timer, type, scale, cb, opaque)
├── timer_mod_ns(timer, expire_time)
├── timer_del(timer)
├── timerlist_deadline_ns() 计算最近到期时间
└── 主循环每次 main_loop_wait() 末尾 qemu_clock_run_all_timers()
    └── qemu_clock_run_timers(type) 按 expire_time 顺序执行到期回调
```

```text
QEMUTimer 与 AioContext 的协作
├── main_loop_wait() 将 timerlistgroup_deadline_ns(&main_loop_tlg) 作为 poll timeout
├── 定时器到期时唤醒 poll，执行 qemu_clock_run_all_timers()
├── 设备/vCPU 线程中的定时器：
│   ├── QEMU_CLOCK_VIRTUAL timers 可在 vCPU 线程执行（文档说明）
│   └── 其它/外部 timers 在主循环线程执行
└── Linx timer 的 QEMU_CLOCK_VIRTUAL 定时器实际由 vCPU 线程上下文调度
```

## 4. 内存子系统：MemoryRegion、AddressSpace、FlatView 与 TLB

### 4.1 MemoryRegion / MemoryRegionOps / AddressSpace / FlatView

```text
核心数据结构（include/system/memory.h）
├── struct MemoryRegionSection {          // 一个 MemoryRegion 在某个地址空间中的片段
│       Int128 size;
│       MemoryRegion *mr;
│       FlatView *fv;
│       hwaddr offset_within_region;
│       hwaddr offset_within_address_space;
│       bool readonly;
│       bool nonvolatile;
│       bool unmergeable;
│   }
├── struct MemoryRegionOps {              // 设备 MMIO 回调
│       uint64_t (*read)(void *opaque, hwaddr addr, unsigned size);
│       void (*write)(void *opaque, hwaddr addr, uint64_t data, unsigned size);
│       MemTxResult (*read_with_attrs)(opaque, addr, &data, size, attrs);
│       MemTxResult (*write_with_attrs)(opaque, addr, data, size, attrs);
│       enum device_endian endianness;
│       struct { unsigned min_access_size; unsigned max_access_size;
│                bool unaligned; bool (*accepts)(...); } valid;   // guest 可见约束
│       struct { unsigned min_access_size; unsigned max_access_size;
│                bool unaligned; } impl;                            // 内部实现约束
│   }
├── struct MemoryRegion {
│       Object parent_obj;
│       bool romd_mode; bool ram; bool subpage; bool readonly;
│       bool nonvolatile; bool rom_device; bool flush_coalesced_mmio;
│       bool lockless_io; bool unmergeable;
│       uint8_t dirty_log_mask; bool is_iommu;
│       RAMBlock *ram_block; Object *owner; DeviceState *dev;
│       const MemoryRegionOps *ops; void *opaque;
│       MemoryRegion *container; int mapped_via_alias;
│       Int128 size; hwaddr addr;
│       void (*destructor)(MemoryRegion *mr);
│       uint64_t align; bool terminates; bool ram_device; bool enabled;
│       uint8_t vga_logging_count;
│       MemoryRegion *alias; hwaddr alias_offset;
│       int32_t priority;
│       QTAILQ_HEAD(, MemoryRegion) subregions;
│       QTAILQ_ENTRY(MemoryRegion) subregions_link;
│       QTAILQ_HEAD(, CoalescedMemoryRange) coalesced;
│       const char *name;
│       unsigned ioeventfd_nb; MemoryRegionIoeventfd *ioeventfds;
│       RamDiscardManager *rdm;
│       bool disable_reentrancy_guard;
│   }
├── struct AddressSpace {
│       struct rcu_head rcu;
│       char *name;
│       MemoryRegion *root;
│       struct FlatView *current_map;       // RCU 读取的当前扁平视图
│       int ioeventfd_nb; int ioeventfd_notifiers;
│       struct MemoryRegionIoeventfd *ioeventfds;
│       QTAILQ_HEAD(, MemoryListener) listeners;
│       QTAILQ_ENTRY(AddressSpace) address_spaces_link;
│       size_t max_bounce_buffer_size; size_t bounce_buffer_size;
│       QemuMutex map_client_list_lock; QLIST_HEAD(, AddressSpaceMapClient) map_client_list;
│   }
├── struct FlatView {                     // 当前地址空间拓扑的扁平化结果
│       struct rcu_head rcu;
│       unsigned ref;
│       FlatRange *ranges;                // 排序后的非重叠区间数组
│       unsigned nr; unsigned nr_allocated;
│       struct AddressSpaceDispatch *dispatch;  // 二分查找/快速分发结构
│       MemoryRegion *root;
│   }
└── struct FlatRange（system/memory.c:222，内部定义）{
        MemoryRegion *mr;
        hwaddr offset_in_region;
        AddrRange addr;                    // [start, start+size)
        uint8_t dirty_log_mask;
        bool romd_mode; bool readonly; bool nonvolatile; bool unmergeable;
    }
```

```text
MemoryRegion 类型与初始化 API
├── RAM：memory_region_init_ram(mr, owner, name, size, &err)
│   ├── 分配 RAMBlock（host 内存/文件后端/共享内存）
│   └── mr->ram=true；mr->ram_block=rb；mr->terminates=true
├── ROM：memory_region_init_rom(mr, owner, name, size, &err)
│   └── 写保护/只读；romd_mode/rom_device 等标记
├── MMIO/IO：memory_region_init_io(mr, owner, ops, opaque, name, size)
│   ├── mr->ops = ops；mr->opaque = opaque
│   └── 读写走 ops->read/write/read_with_attrs/write_with_attrs
├── Alias：memory_region_init_alias(mr, owner, name, orig, offset, size)
│   ├── mr->alias = orig；mr->alias_offset = offset
│   └── dispatch_read/write 递归转发到 alias 目标
├── Container：memory_region_init(mr, owner, name, size)
│   └── 仅作子区域容器；无 ops/无 ram
├── IOMMU：memory_region_init_iommu(mr, instance_size, owner, type_name, ops, ...)
│   └── 继承 IOMMUMemoryRegion（iommu_notify 链表）
└── 子区域挂接：
    ├── memory_region_add_subregion(container, offset, subregion)
    ├── memory_region_add_subregion_overlap(container, offset, subregion, priority)
    ├── memory_region_del_subregion(container, subregion)
    └── priority 高者覆盖低者；同优先级按添加顺序/子区域规则决定
```

```text
实际 Linx virt MemoryRegion 拓扑
system_memory（根 AddressSpace）
├── RAM（512 MiB，地址 0x0）
│   ├── 由 machine->ram（memory-backend）创建，LinxVirtMachineState 持有 dfx_ram_ptr
│   └── 通过 memory_region_add_subregion(get_system_memory(), 0, machine->ram)
├── linx-uart（0x10000000，0x100）
│   └── linx_uart_init(): memory_region_init_io(&s->mmio, &linx_uart_ops, ...)
│       + memory_region_add_subregion(system_memory, 0x10000000, &s->mmio)
├── linx-test-finisher（可选，0x10009000，4，优先级 1）
│   └── memory_region_add_subregion_overlap(system_memory, 0x10009000, ..., 1)
├── 4 × virtio-mmio（0x30001000 + i*0x200，0x200）
│   └── VirtIOMMIOProxy.iomem（MemoryRegion）+ sysbus_mmio_map()
├── DFX memwatch（可选，dfx-memwatch-addr/len，优先级 1）
│   └── memory_region_add_subregion_overlap(system_memory, addr, &dfx_memwatch, 1)
└── （无 PCI/ACPI/IOMMU 区域）
```

### 4.2 FlatView 拓扑生成与内存监听器

```text
地址空间拓扑更新（system/memory.c）
1) 拓扑来源：AddressSpace.root（MemoryRegion 树，包含 subregions/aliases/priorities）
2) generate_memory_topology(root)
   ├── 递归遍历 MemoryRegion 树
   ├── 处理 alias（转换 offset/目标 region）
   ├── 处理 priority/overlap（高优先级覆盖低优先级）
   ├── 生成排序后的 FlatRange 数组（按地址升序、互不重叠）
   └── flatview_add_to_dispatch(view, &mrs)
       └── 生成 AddressSpaceDispatch（section 索引/二分查找结构，供 fast path 查表）
3) address_space_update_topology(as)
   ├── 生成 new_view（FlatView）
   ├── address_space_update_topology_pass(as, old, new, ...)
   │   ├── 对 MemoryListener 回调 begin/region_add/region_del/commit
   │   └── 用于 KVM memslot、迁移 dirty log、IOMMU notifier 等
   └── qatomic_rcu_set(&as->current_map, new_view)
       └── 旧 FlatView 通过 call_rcu 延迟释放
4) MemoryListener（include/system/memory.h）：
   ├── begin/commit/region_add/region_del/region_nop/log_start/log_stop/eventfd_add/...
   ├── 回调优先级：MEMORY_LISTENER_PRIORITY_MIN/ACCEL/DEV_BACKEND
   └── 典型注册者：KVM、migration dirty bitmap、vhost、iommu、display
```

```text
地址空间种类
├── address_space_memory：系统物理内存空间（CPU 取指/访存、DMA 最终目标）
├── CPU 的 AddressSpace：cpu_address_space_init(cpu, 0, "cpu-memory", cpu->memory)；
│   CPU flash/多地址空间场景可有多个 AS（asidx）
├── 设备 DMA 的 AddressSpace：设备（如 virtio-blk/virtio-net）通过 dma_as 访问 guest RAM
│   └── Linx virtio-mmio 无 IOMMU，DMA 地址空间即系统内存地址空间
└── IOMMU 的 AddressSpace：经过 IOMMU 转换后的地址空间（本场景未使用）
```

### 4.3 CPU 访存快路径：softmmu TLB

```text
快路径数据结构（include/exec/tlb-common.h + include/hw/core/cpu.h）
├── CPUTLBEntry（每个 TLB 表项固定大小 1<<CPU_TLB_ENTRY_BITS）：
│   ├── addr_read   : 读地址标识（page + mmu_idx + flags）
│   ├── addr_write  : 写地址标识（可与 read 不同，用于权限/慢路径）
│   ├── addr_code   : 取指地址标识
│   └── addend      : VA -> host 地址偏移（命中时 host = va + addend）
├── CPUTLBDescFast { mask; CPUTLBEntry *table; }  // 每 MMU mode 的快表
├── CPUTLBEntryFull {
│       hwaddr xlat_section;   // RAM 偏移或 MMIO section 编号
│       hwaddr phys_addr;      // 物理地址
│       MemTxAttrs attrs;
│       uint8_t prot;          // PAGE_READ/WRITE/EXEC
│       uint8_t lg_page_size;
│       uint8_t tlb_fill_flags;
│       uint8_t slow_flags[MMU_ACCESS_COUNT];
│       union { ... } extra;
│   }
├── CPUTLBDesc { ... vtable[CPU_VTLB_SIZE=8] / vfulltlb[8] ... }
└── CPUState.neg.tlb（CPUNegativeOffsetState，放在 CPUState 尾部，
    使 TCG 生成代码用固定负偏移访问 TLB 快表）
```

```text
TLB 翻译快路径（TCG 生成代码内）
guest load/store/fetch
├── 计算 mmu_idx（target-specific：Linx 由 linx_cpu_mmu_index() 返回 0/1）
├── 以 (va >> TARGET_PAGE_BITS) & mask 查 CPUTLBEntry
├── 若 addr_read/write/code 命中：
│   ├── RAM/ROM 访问：host_addr = va + addend；直接主机访存
│   └── MMIO 访问：生成 slow path 调用 helper（cpu_ld/st_mmu）
└── 若未命中：
    ├── 调用 tcg_ops->tlb_fill / tlb_fill_align
    ├── 生成/调用 `helper_ret_ld/st_mmu`（accel/tcg/cputlb.c）
    ├── 若 miss 由 target 的 MMU 翻译完成 -> tlb_set_page()
    └── 若 fault -> 通过 cpu_loop_exit_restore() 回滚到精确 guest PC 并抛异常
```

```text
Linx TLB fill 实际实现（target/linx/cpu.c:3353 linx_cpu_tlb_fill）
linx_cpu_tlb_fill(cs, addr, size, access_type, mmu_idx, probe, retaddr)
├── 调 linx_mmu_translate(cs, env, addr, access_type, mmu_idx,
│                        &pa, &prot, &tlb_size, &cause)
│   ├── legacy 5 级页表遍历或 NOMMU 恒等映射（详见设备结构文档）
│   └── 返回 PA/prot/block_size/cause
├── 成功：
│   ├── bring-up 限制：map_size = min(tlb_size, TARGET_PAGE_SIZE=4KiB)
│   ├── vbase = addr & ~(map_size-1)；pbase = pa & ~(map_size-1)
│   ├── tlb_set_page(cs, vbase, pbase, prot, mmu_idx, map_size)
│   └── return true
├── 失败：
│   ├── if (probe) return false
│   ├── 设置 pending trap cause / 通过 cpu_loop_exit_restore 抛出异常
│   └── 记录 LINX_TLB_FILL_TRACE/统计（可选）
└── 说明：Linx 目前把大页描述符按 4 KiB 粒度填入 softmmu TLB（bring-up 限制）
```

```text
TLB 管理/失效
├── tlb_flush(cs) / tlb_flush_page(cs, addr) / tlb_flush_by_mmuidx()
├── Linx 在写 SSR_MMTBASE/MMCONFIG/TCR/TTBR 后调用 tlb_flush + mmu_cache_flush
├── 地址空间拓扑变更（memory_region_add/del）会自动触发 TLB flush
└── TLB victim cache（8 项）在 accel/tcg/cputlb.c 的 victim_tlb_hit() 中换回
```

### 4.4 MMIO / 地址空间慢路径：address_space_* 与 dispatch

```text
地址空间访问 API（system/physmem.c / system/memory.c）
├── address_space_read(as, addr, attrs, buf, len)
├── address_space_write(as, addr, attrs, buf, len)
├── address_space_read_full(as, addr, attrs, buf, len)
├── address_space_ld/st{ub,uw,ul,ull}_le/be / address_space_ldl_le ...
├── address_space_map/as_unmap（DMA 映射；可直接返回 host 指针或 bounce buffer）
├── address_space_translate(as, addr, &xlat, &len, is_write, attrs)
│   ├── 查 FlatView/AddressSpaceDispatch 找到 MemoryRegionSection
│   ├── 处理 IOMMU（若 mr->is_iommu）
│   └── 返回 mr、region 内偏移、xlat、可访问长度
└── cpu_physical_memory_rw()/cpu_physical_memory_map() 等 CPU 物理地址封装
```

```text
读写主流程（system/physmem.c）
address_space_read(as, addr, attrs, buf, len)
└── flatview_read_continue(fv, addr, attrs, buf, len)
    └── loop:
        ├── 查当前地址对应 MemoryRegionSection/FlatRange
        ├── if RAM/ROM：
        │   ├── 直接 memcpy 到 host 内存（或 ROMD 走直接读）
        │   └── 处理 readonly/noaccess
        ├── if MMIO：
        │   └── flatview_read_continue_step()
        │       ├── memory_region_dispatch_read(mr, mr_addr, &val, size_memop(l), attrs)
        │       └── 按 MemOp 大小/字节序拼装结果
        └── 推进 addr/len，直到全部完成
address_space_write(as, addr, attrs, buf, len)
└── flatview_write_continue() -> memory_region_dispatch_write(...)
```

```text
MMIO 分发（system/memory.c:1443-1560）
memory_region_dispatch_read(mr, addr, &pval, op, attrs)
├── if (mr->alias) -> 递归到 mr->alias, addr + alias_offset
├── if (!memory_region_access_valid(mr, addr, size, false, attrs))
│   └── unassigned_mem_read() -> MEMTX_DECODE_ERROR
├── r = memory_region_dispatch_read1(mr, addr, pval, size, attrs)
│   ├── if (mr->ops->read) -> access_with_adjusted_size(..., memory_region_read_accessor)
│   └── else -> access_with_adjusted_size(..., memory_region_read_with_attrs_accessor)
├── adjust_endianness(mr, pval, op)     // DEVICE_LITTLE/BIG/NATIVE_ENDIAN
└── return r

memory_region_dispatch_write(mr, addr, data, op, attrs)
├── alias 递归
├── memory_region_access_valid() 检查 valid.min/max/unaligned/accepts
├── adjust_endianness()
├── if (!kvm_enabled() && memory_region_dispatch_write_eventfds(...)):
│   └── 命中 ioeventfd -> event_notifier_set()；返回 MEMTX_OK
└── access_with_adjusted_size(..., mr->ops->write/write_with_attrs)

access_with_adjusted_size()
├── 若访问大小超过 impl.max_access_size -> 拆成多次访问
├── 若小于 impl.min_access_size -> 向上对齐/组合
├── 若 impl.unaligned=false -> 拆成自然对齐访问
└── 每次调用 MemoryRegionOps.read/write 或 read_with_attrs/write_with_attrs
```

```text
实际 Linx 设备 MMIO 行为对应
├── UART（linx-uart）：
│   ├── MemoryRegionOps: linx_uart_ops.read=linx_uart_read, write=linx_uart_write
│   ├── valid: min_access_size=1, max_access_size=4
│   └── Linux readl(0x4) -> address_space_read -> dispatch_read -> linx_uart_read(addr=4,size=4)
├── virtio-mmio：
│   ├── VirtIOMMIOProxy.iomem: MemoryRegionOps（1..4 字节）
│   └── Linux readl/writel -> memory_region_dispatch -> virtio_mmio_read/write(offset,size)
└── finisher（可选）：
    └── 4 字节写 0x10009000 -> linx_finisher_write -> linx_finish_guest
```

### 4.5 RAMBlock、物理内存与 Dirty Tracking

```text
RAMBlock 管理（include/system/ramblock.h + system/physmem.c）
├── struct RAMBlock {
│       struct rcu_head rcu;
│       struct MemoryRegion *mr;
│       uint8_t *host;             // 宿主虚拟地址（RAM 实际指针）
│       uint8_t *colo_cache;
│       ram_addr_t offset;         // 在全局 ram_addr_t 地址空间中的偏移
│       ram_addr_t used_length;    // 当前使用长度
│       ram_addr_t max_length;     // 最大可 resize 长度
│       void (*resized)(...);
│       uint32_t flags;
│       char idstr[256];           // 名称（如 "linx.virt.ram"）
│       QLIST_ENTRY(RAMBlock) next;
│       QLIST_HEAD(, RAMBlockNotifier) ramblock_notifiers;
│       Error *cpr_blocker;
│       int fd; uint64_t fd_offset; int guest_memfd;
│       RamBlockAttributes *attributes;
│       size_t page_size;
│       unsigned long *bmap;        // migration dirty bitmap
│       ... file_bmap/receivedmap/clear_bmap ...
│   }
├── RAMList ram_list（include/system/ramlist.h）：
│   ├── blocks 链表（RLIST，RCU 保护）
│   ├── dirty_memory[DIRTY_MEMORY_NUM]（迁移/代码 dirty bitmap）
│   └── mutex / RCU 机制
├── 典型 API：
│   ├── qemu_ram_alloc() -> RAMBlock 分配 + host 内存 mmap/匿名页
│   ├── qemu_ram_ptr_length()/ramblock_ptr()
│   ├── qemu_ram_resize()
│   ├── cpu_physical_memory_set_dirty_range() / dirty bitmap 更新
│   └── ram_block_add()/ram_block_remove() 通知 RAMBlockNotifier
└── Linx 实际：
    ├── machine->ram_size=512MiB -> 默认 RAMBlock（id 由 default_ram_id="linx.virt.ram"）
    ├── 物理地址 0x0 起 0x2000_0000
    └── 宿主内存由 QEMU 分配；Linx loader 用 memory_region_get_ram_ptr(machine->ram)
        获取 host 指针后直接 memcpy ELF；vCPU TLB addend 直接指向该 host 内存
```

```text
Dirty tracking 与迁移
├── dirty_log_mask 位：DIRTY_MEMORY_MIGRATION / DIRTY_MEMORY_VGA / DIRTY_MEMORY_CODE
├── RAMBlock.bmap（页粒度 dirty bitmap）
├── memory_region_set_log() -> 地址空间更新时触发 listener log_start/log_stop
├── CPU 写内存时 cpu_physical_memory_set_dirty_range() 标记 dirty
└── 迁移结束后 dirty bitmap 用于增量迁移（precopy/postcopy）
```

### 4.6 IOMMU 与 DMA 架构

```text
IOMMU 抽象（include/system/memory.h）
├── struct IOMMUTLBEntry {
│       AddressSpace *target_as;
│       hwaddr iova;             // 输入地址
│       hwaddr translated_addr;  // 输出物理地址
│       hwaddr addr_mask;
│       IOMMUAccessFlags perm;   // RO/WO/RW/EXEC/PRIV/GLOBAL...
│       int iommu_idx;
│   }
├── struct IOMMUMemoryRegion { MemoryRegion parent_obj; QLIST_HEAD(, IOMMUNotifier) iommu_notify; ... }
├── struct MemoryRegionOps.iommu 相关转换回调（iommu_translate）
├── address_space_translate_iommu()：逐级翻译 IOVA -> PA
└── IOMMUNotifier：TLB 失效时通知设备/缓存（iommu_notify_flags）
本场景：
├── Linx virt 没有 FDT iommu 节点，也没有 virtio IOMMU 设备
├── virtio-mmio 的 DMA 地址空间即系统内存地址空间（无 IOVA 转换）
└── PCIe IOMMU 仅用于 x86/ARM 等主流 QEMU 机器场景
```

## 5. TCG 动态二进制翻译、TranslationBlock 与 CPU 执行

### 5.1 加速器框架与 TCGCPUOps

```text
AccelClass / AccelOpsClass（include/accel/accel-ops.h / include/qemu/accel.h）
├── AccelClass（QOM 类型，如 TYPE_TCG_ACCEL）：
│   ├── name（"tcg"）
│   ├── init_machine / cpu_common_realize/unrealize / setup_post / pre_resume_vm
│   ├── has_memory / gdbstub_supported_sstep_flags
│   └── allowed / compat_props
├── AccelOpsClass（加速器运行时操作回调）：
│   ├── create_vcpu_thread / kick_vcpu_thread / handle_interrupt
│   ├── cpu_reset_hold / supports_guest_debug / insert_breakpoint / remove_breakpoint
│   └── get_virtual_clock / get_elapsed_ticks / ...
├── 目标相关 CPU 加速接口：
│   ├── CPUClass.tcg_ops -> const TCGCPUOps *（TCG 前端回调）
│   ├── CPUClass.sysemu_ops -> const SysemuCPUOps *（系统模拟 CPU 操作）
│   └── CPUClass.accel_cpu -> AccelCPUClass（如 TCG 目标初始化）
└── 本工作区：
    ├── linx CPU: CPUClass.tcg_ops = &linx_tcg_ops；sysemu_ops = &linx_sysemu_ops
    └── 使用 TCG（linx 无 KVM/HVF 支持）
```

```text
TCGCPUOps（include/accel/tcg/cpu-ops.h:22；实际被 Linx 使用的字段）
├── bool mttcg_supported;              // Linx: true
├── bool precise_smc;
├── TCGBar guest_default_memory_order; // Linx: TCG_MO_ALL
├── void (*initialize)(void);          // 例：linx_translate_init()
├── void (*translate_code)(CPUState *cpu, TranslationBlock *tb,
│                          int *max_insns, vaddr pc, void *host_pc);
│   └── Linx: linx_translate_code() -> translator_loop(..., &linx_tr_ops, ...)
├── TCGTBCPUState (*get_tb_cpu_state)(CPUState *cs);
│   └── Linx: linx_get_tb_cpu_state() 返回 pc + flags
├── void (*synchronize_from_tb)(CPUState *cpu, const TranslationBlock *tb);
├── void (*restore_state_to_opc)(CPUState *cpu, const TranslationBlock *tb,
│                                const uint64_t *data);
├── void (*cpu_exec_enter/exit)(CPUState *cpu);
├── void (*debug_excp_handler)(CPUState *cpu);
├── int (*mmu_index)(CPUState *cpu, bool ifetch);
│   └── Linx: linx_cpu_mmu_index() -> (acr==2 ? 1 : 0)，ifetch不影响
├── bool (*tlb_fill)(CPUState *cpu, vaddr addr, int size, MMUAccessType type,
│                    int mmu_idx, bool probe, uintptr_t retaddr);
│   └── Linx: linx_cpu_tlb_fill()
├── bool (*cpu_exec_interrupt)(CPUState *cpu, int interrupt_request);
│   └── Linx: linx_cpu_exec_interrupt()
├── bool (*cpu_exec_halt)(CPUState *cpu);
│   └── Linx: linx_cpu_has_work()
├── void (*cpu_exec_reset)(CPUState *cpu);
│   └── 默认 cpu_reset()
├── void (*do_interrupt)(CPUState *cpu);
│   └── Linx: linx_cpu_do_interrupt()
├── debug_check_breakpoint / debug_check_watchpoint
└── pointer_wrap / do_unaligned_access / do_transaction_failed 等
```

### 5.2 TCG 前端：target/linx/translate.c 与 translator_loop

```text
QEMU 目标翻译前端通用流程（accel/tcg/translator.c:122 translator_loop）
translator_loop(cpu, tb, max_insns, pc, host_pc, ops, db)
├── 初始化 DisasContextBase：
│   ├── db->tb = tb; db->pc_first = pc; db->pc_next = pc;
│   ├── db->max_insns = *max_insns; db->num_insns = 0;
│   ├── db->host_addr[0] = host_pc; db->code_mmuidx = cpu_mmu_index(cpu, true)
│   └── ops->init_disas_context(db, cpu)
├── gen_tb_start(db, cflags)：
│   ├── 生成 icount 计数/退出检查（CF_USE_ICOUNT/CF_NOIRQ）
│   └── 生成 exitreq_label 条件分支
├── ops->tb_start(db, cpu)
├── plugin_gen_tb_start()
├── while (true):
│   ├── *max_insns = ++db->num_insns
│   ├── ops->insn_start(db, cpu)       // tcg_gen_insn_start(pc) + target 记录
│   ├── if (plugin_enabled) plugin_gen_insn_start()
│   ├── ops->translate_insn(db, cpu)   // 翻译一条 guest 指令 -> TCG IR
│   ├── if (plugin_enabled) plugin_gen_insn_end()
│   ├── if (db->is_jmp != DISAS_NEXT) break
│   └── if (tcg_op_buf_full() || db->num_insns >= db->max_insns)
│       { db->is_jmp = DISAS_TOO_MANY; break; }
├── ops->tb_stop(db, cpu)              // 生成结尾跳转/exit_tb/goto_tb
├── gen_tb_end()                        // 回填 icount num_insns; exitreq_label
├── can_do_io 标记（第一条指令前 false，最后一条前 true）
└── 结束：TCG IR 序列保存在 tcg_ctx->ops 中，等待 tcg_gen_code()
```

```text
Linx 前端结构（target/linx/translate.c）
├── typedef struct DisasContext {
│       DisasContextBase base;
│       CPULinxState *env;
│       uint8_t brtype; vaddr brtarget;
│       uint32_t cur_insn_len; uint64_t cur_insn_raw;
│       bool in_body, decoupled_header, tgt_modified, ra_set;
│       vaddr call_ra_target;
│       uint32_t block_insn_index;
│       int mem_idx;
│   }
├── 全局 TCGv_i64/i32 变量（映射 guest 状态）：
│   ├── cpu_gpr[24]、cpu_tq[4]、cpu_uq[4]
│   ├── cpu_bpc、cpu_tgt、cpu_cond、cpu_vec_p、cpu_carg、cpu_brtype、cpu_blocktype
│   ├── cpu_body_tpc/body_end/return_pc/in_body
│   ├── cpu_tile_*（func/dtype/iot_*/attr_*）
│   ├── cpu_lb[3]、cpu_pc、cpu_insn_pc_next、cpu_insn_count...
│   └── commit-trace scratch / pending_trap_* 等
├── TranslatorOps linx_tr_ops（translate.c:9453）：
│   ├── .init_disas_context = linx_tr_init_disas_context
│   ├── .tb_start = linx_tr_tb_start
│   ├── .insn_start = linx_tr_insn_start
│   ├── .translate_insn = linx_tr_translate_insn
│   └── .tb_stop = linx_tr_tb_stop
├── linx_translate_code(cs, tb, max_insns, pc, host_pc)：
│   └── DisasContext dc; translator_loop(cs, tb, max_insns, pc, host_pc,
│                                        &linx_tr_ops, &dc.base);
├── linx_translate_init()：
│   ├── 设施 TCG 全局变量（tcg_global_mem_new_i64/tcg_global_new）
│   ├── 读取大量 trace/debug 环境变量（LINX_COMMIT_TRACE/MINST_TRACE/COSIM_ENABLE/
│   │   LINX_PC_SAMPLE_INTERVAL/LINX_HEARTBEAT_INTERVAL/LINX_MEM_TRACE...）
│   └── 注册 TCG helper（helper_gen / helper-info.c.inc）
├── linx_tr_init_disas_context()：
│   ├── 从 env/tb->flags 初始化 brtype/brtarget/in_body/mem_idx/tgt_modified/ra_set
│   ├── 处理 block header 入口（linx_is_bstart_at_pc）与 continuation/中间 PC 恢复
│   └── 维护 TB flag（LINX_TB_FLAG_IN_BODY/USER_MMU/DBG_ACTIVE/COSIM_PRECHECK/
│       FUSED_ICALL/TGT_MODIFIED）
├── linx_tr_insn_start()：
│   ├── tcg_gen_insn_start(ctx->base.pc_next)
│   └── cpu_insn_count += 1
├── linx_tr_tb_stop()：
│   ├── DISAS_NEXT: movi cpu_pc=pc_next; tcg_gen_exit_tb(NULL,0)
│   ├── DISAS_TOO_MANY: 若下一 PC 是 BSTART 则 linx_gen_block_end()，
│   │   否则 movi cpu_pc + exit_tb
│   └── DISAS_NORETURN: 无结尾（异常/直接跳转已生成）
└── 指令解码：
    ├── insn16.decode / insn32.decode / insn48.decode / insn64.decode
    │   └── meson decodetree 生成 decode_insn16/32/48/64()
    ├── linx_opcode_meta_gen.h（opcode 元数据：mask/match/mnemonic/operand kinds）
    └── linx_tr_translate_insn() 解码并调用 trans_* 生成 TCG IR / helper
```

```text
Linx helper 接口（helper.h / helper.c）
├── QEMU TCG helper 声明通过 DEF_HELPER_* 宏生成：
│   ├── helper.h：DEF_HELPER_2(linx_ssr_read, i64, env, i32) 等
│   └── gen_helper_linx_* 由 exec/helper-gen.h 生成
├── 常见 helper：
│   ├── SSR 读写：linx_ssr_read/write/swap、linx_ssr_set/clear
│   ├── 异常/中断：linx_raise_exception、linx_extension_first_use、
│   │   linx_check_bstart_target、linx_commit_trace
│   ├── 内存/原子：linx_lr/sc/casd、linx_mem_trace_*
│   ├── FPU：linx_fadd/fsub/fmul/fdiv/.../fcvt/fsqrt
│   ├── Tile/Cube：linx_tile_*、linx_vec_*、linx_tile_commit/preflight
│   ├── Timer：linx_timer_time/timecmp（实际 SSR 写路径在 helper.c）
│   └── 调试：linx_pc_sample、linx_heartbeat、linx_call_trace_event
└── helper 通过 `tcg_gen_call*` 调用，ABI 由 TCG 后端处理
```

### 5.3 TCG IR、优化与主机代码生成

```text
TCGContext（include/tcg/tcg.h:346）
├── 内存池：pool_cur/pool_end/pool_first...
├── 计数：nb_labels/nb_globals/nb_temps/nb_indirects/nb_ops
├── 类型/序：addr_type、guest_mo
├── 当前 TB：gen_tb、code_buf、code_ptr
├── 代码缓存：code_gen_buffer、code_gen_buffer_size、code_gen_ptr、data_gen_ptr、code_gen_highwater
├── 当前 CPU：cpu
├── 标签/重定位：ldst_labels、pool_labels、labels 队列
├── 插件：plugin_tb / plugin_db / plugin_insn
├── 常量表/临时变量：
│   ├── GHashTable *const_table[TCG_TYPE_COUNT]
│   ├── TCGTempSet free_temps[TCG_TYPE_COUNT]
│   └── TCGTemp temps[TCG_MAX_TEMPS=512]（globals 在前，temps 在后）
├── 指令序列：QTAILQ_HEAD(, TCGOp) ops, free_ops
├── 寄存器映射：TCGTemp *reg_to_temp[TCG_TARGET_NB_REGS]
├── 指令起始偏移：gen_insn_end_off[TCG_MAX_INSNS=512]
└── 翻译溢出跳转：sigjmp_buf jmp_trans
```

```text
TCGOp / TCGTemp / TCGv（include/tcg/tcg.h + include/tcg/tcg-opc.h）
├── struct TCGOp {
│       TCGOpcode opc : 8;        // INDEX_op_*（由 tcg-opc.h 生成）
│       unsigned nargs : 8;
│       unsigned param1 : 8;      // 例如 call 的 calli 数/类型/flags
│       unsigned param2 : 8;
│       TCGLifeData life;         // 活跃性/死参数信息
│       QTAILQ_ENTRY(TCGOp) link;
│       TCGRegSet output_pref[2];
│       TCGArg args[];            // 操作数（temp/label/constant）
│   }
├── TCGTemp：类型（I32/I64/I128/V64/V128/V256）、种类（TEMP_CONST/REG/
│   MEM/FIXED/...）、值/宿主寄存器、mem_base/mem_offset...
├── TCGv_i32/TCGv_i64/TCGv_ptr：对 guest register/memory 的 IR 句柄
├── opcode 分类（include/tcg/tcg-opc.h）：
│   ├── 控制流：set_label/br/brcond/exit_tb/goto_tb/goto_ptr/call/calli
│   ├── 整数：mov/add/sub/mul/div/and/or/xor/neg/not/shift/rot/ext...
│   ├── 内存：ld8u/ld8s/ld16u/ld16s/ld32u/ld32s/ld/ld64/st8/st16/st32/st64...
│   ├── 原子/屏障：mb/atomic_* / ldst_atomic...
│   ├── 向量：add_vec/sub_vec/mul_vec/...（TCG_TYPE_V*）
│   └── 系统：discard/insn_start/...
└── TCG 前端 API（tcg/tcg-op.h / tcg-op.c）：
    ├── tcg_gen_mov_i64/tcg_gen_add_i64/tcg_gen_sub_i64/tcg_gen_andi_i64...
    ├── tcg_gen_ld_i64/tcg_gen_st_i64（guest memory，生成 softmmu 访问）
    ├── tcg_gen_qemu_ld_i64/tcg_gen_qemu_st_i64（按 MemOp/MMU idx）
    ├── tcg_gen_brcond_i64/tcg_gen_goto_tb/tcg_gen_exit_tb
    └── tcg_const_i64/tcg_constant_i64/tcg_temp_new_*...
```

```text
TCG 优化与后端代码生成（tcg/tcg.c:6547 tcg_gen_code）
tcg_gen_code(s, tb, pc_start)
├── 调试：CPU_LOG_TB_OP 时 dump IR
├── 复位 EBB temp 状态
├── 优化 passes：
│   ├── tcg_optimize(s)          // 常量折叠/代数化简/死代码
│   ├── reachable_code_pass(s)   // 删除不可达 IR
│   ├── liveness_pass_0(s)       // 活跃性分析（基础）
│   ├── liveness_pass_1(s)       // 全局活跃性/寄存器需求
│   └── if (s->nb_indirects > 0) liveness_pass_2(s); // 间接临时变量降级
├── 初始化 TB goto_tb 跳转字段（jmp_reset_offset/jmp_insn_offset）
├── tcg_reg_alloc_start(s)       // 初始化寄存器分配状态
├── 重置 code_buf/code_ptr/data_gen_ptr（允许缓冲区溢出重试）
├── tcg_out_tb_start(s)          // 主机后端 prologue
├── QTAILQ_FOREACH(op, &s->ops, link)：
│   ├── 特殊 op（discard/mov/dup_vec/insn_start/...）直接处理
│   ├── 默认：tcg_reg_alloc_op(s, op)   // 寄存器分配
│   └── tcg_out_op(s, op)               // 后端 emit 主机指令
├── tcg_out_tb_finalize(s)       // 跳转 patch/reloc
└── return tcg_current_code_size(s)（`gen_code_size`）

主机后端：
├── tcg/<host>/tcg-target.c.inc：
│   ├── tcg_target_init / tcg_target_qemu_prologue / tcg_reg_alloc_op
│   ├── tcg_out_op / tcg_out_ld/st/br/...
│   └── TCG_TARGET_REG_BITS / 寄存器约定
├── 本工作区提供 x86_64 / aarch64 / riscv64 / loongarch64 / 其它后端
└── 生成的代码写入 TCG code_gen_buffer（region.c 分区管理，W^X split）
```

```text
TCG 代码缓存与区域（tcg/region.c）
├── code_gen_buffer 为一整块主机可执行内存（通常带 W^X / splitwx 映射）
├── tcg_region_init(total_size, splitwx, max_threads)：
│   ├── 将整块分成 n 个 region，每个 TCG 线程从自己的 region 分配
│   ├── 避免多线程代码生成时的全局分配锁，降低 flush 影响
│   └── region_trees 用于按主机 PC 查找 TB（tcg_tb_lookup）
├── tcg_tb_alloc(tcg_ctx)：从当前 region 分配 TranslationBlock 元数据 + 代码
├── 溢出/耗尽：
│   ├── tb_gen_code -> tcg_tb_alloc 失败 -> tb_flush__exclusive_or_serial / queue_tb_flush
│   └── 全量 flush 后重试
└── Linx 观察：tcg_ctx->code_gen_buffer_size/code_used 可在 TB 统计中输出
```

### 5.4 TranslationBlock 生命周期、哈希查找与 TB 链

```text
TranslationBlock（include/exec/translation-block.h:46）
├── vaddr pc;                 // guest 虚拟 PC（CF_PCREL 时为 PC 相关编码）
├── uint64_t cs_base;         // target-specific code segment base
├── uint32_t flags;           // target-specific TB 状态（Linx: in_body/user_mmu/...）
├── uint32_t cflags;          // CF_* 编译/执行标志：
│   ├── CF_COUNT_MASK (0x1ff) // 最大指令数
│   ├── CF_NO_GOTO_TB / CF_NO_GOTO_PTR
│   ├── CF_SINGLE_STEP / CF_MEMI_ONLY / CF_USE_ICOUNT
│   ├── CF_INVALID / CF_PARALLEL / CF_NOIRQ / CF_PCREL / CF_BP_PAGE
│   └── CF_CLUSTER_MASK/SHIFT
├── uint16_t size;            // guest 代码字节数（1..TARGET_PAGE_SIZE）
├── uint16_t icount;          // guest 指令数
├── struct tb_tc tc { const void *ptr; size_t size; }  // 主机代码指针/大小
├── uintptr_t page_next[2];   // 与物理页关联的链表（system-mode）
├── tb_page_addr_t page_addr[2]; // 跨页 TB 的两个物理页
├── QemuSpin jmp_lock;        // 保护 TB 跳转链/CF_INVALID
├── jmp_reset_offset[2] / jmp_insn_offset[2] / jmp_target_addr[2]
├── uintptr_t jmp_list_head;  // 入边 TB 链表
├── uintptr_t jmp_list_next[2];
└── uintptr_t jmp_dest[2];    // 出边目标（LSB 标记 invalid）
```

```text
TB 生成（accel/tcg/translate-all.c:261 tb_gen_code）
tb_gen_code(cpu, s)
├── phys_pc = get_page_addr_code_hostp(env, s.pc, &host_pc)
│   ├── 通过 guest 页表/TLB 取物理页与 host 指针
│   └── 若 phys_pc==-1 -> 生成 1 条指令的一次性 TB
├── max_insns = cflags & CF_COUNT_MASK（0 -> TCG_MAX_INSNS=512）
├── tb = tcg_tb_alloc(tcg_ctx)（从 code_gen_buffer region 分配）
├── 初始化 tb：
│   ├── tb->tc.ptr = tcg_splitwx_to_rx(gen_code_buf)
│   ├── tb->pc=s.pc（非 CF_PCREL）；cs_base/flags/cflags
│   ├── tb_set_page_addr0(tb, phys_pc)；page_addr1=-1
│   └── tb_lock_page0(phys_pc)（锁页防止自修改代码竞争）
├── setjmp_gen_code(env, tb, s.pc, host_pc, &max_insns, &ti)：
│   ├── sigsetjmp(tcg_ctx->jmp_trans)（TCG 溢出 longjmp 保护）
│   ├── tcg_func_start(tcg_ctx)
│   ├── cs->cc->tcg_ops->translate_code(cs, tb, max_insns, pc, host_pc)
│   │   └── Linx: linx_translate_code -> translator_loop -> 生成 TCG IR
│   ├── assert(tb->size != 0)
│   └── tcg_gen_code(tcg_ctx, tb, pc) -> 主机机器码
├── encode_search(tb, code_end)（写入 TB 结束标记/搜索信息）
├── tb->tc.size = gen_code_size
├── existing_tb = tb_link_page(tb)
│   ├── tb_record(tb)（记录 TB 统计/调试）
│   ├── h = tb_hash_func(phys_pc, pc, flags, cs_base, cflags)
│   ├── qht_insert(&tb_ctx.htable, tb, h, &existing_tb)（QHT 哈希表插入）
│   ├── 冲突：tb_remove(tb)/tb_unlock_pages(tb) -> 返回已有 existing_tb
│   └── page 关联（page_next/page_addr）已在 tb_lock_page0/1 中建立
├── 调用者 cpu_exec_loop 再将 tb 写入 cpu->tb_jmp_cache
└── 返回 tb（或已有 existing_tb）
```

```text
TB 查找与跳转缓存
├── accel/tcg/tb-jmp-cache.h：
│   ├── TB_JMP_CACHE_BITS=12 -> TB_JMP_CACHE_SIZE=4096
│   ├── struct CPUJumpCache { array[4096] { TranslationBlock *tb; vaddr pc; } }
│   └── 每 CPU 一个 cpu->tb_jmp_cache（tcg_exec_realizefn 分配）
├── tb_lookup(cpu, s)（accel/tcg/cpu-exec.c:409）
│   ├── hash = tb_jmp_cache_hash_func(s.pc)
│   ├── 查 jc->array[hash]：pc/cs_base/flags/cflags 全匹配 -> jmp_hit
│   ├── 否则 tb_htable_lookup(cpu, s)（QHT 哈希表 + tb_lookup_cmp）
│   ├── 命中 -> 填入 jmp cache 返回
│   └── 未命中 -> tb_gen_code() 生成
├── TB 链（TB chaining）：
│   ├── TB 可有两个出边（jmp_dest[0..1]）
│   ├── tb_add_jump(tb, n, next_tb)：
│   │   ├── 用 tb->jmp_lock 保护
│   │   ├── 将 tb 中的 goto_tb 目标补丁为 next_tb->tc.ptr
│   │   └── 将 tb 加入 next_tb->jmp_list_head 入边链表
│   ├── TB 退出原因 tb_exit：TB_EXIT_REQUESTED / TB_EXIT_IDX0/1 / ...
│   ├── cpu_exec_loop 中 last_tb 存在时，在下次 tb_lookup 后调用 tb_add_jump
│   └── 失效/改写时遍历 jmp_list 重置跳转（jmp_reset_offset）
└── TB 失效（self-modifying code/页表变更）：
    ├── tb_invalidate_phys_page() / tb_invalidate_phys_range()
    ├── 标记 CF_INVALID，重置所有入边跳转，刷新页关联
    ├── tb_flush() 全量清空（代码缓存满/大范围变更）
    └── Linx 写 SSR_MMTBASE/MMCONFIG/TCR/TTBR 后 tlb_flush，间接影响翻译
```

```text
Linx TB flags（target/linx/cpu.c: linx_get_tb_cpu_state）
├── LINX_TB_FLAG_IN_BODY：当前在 B.TEXT 解耦 body 内
├── LINX_TB_FLAG_USER_MMU：ACR==2 -> mmu_idx=1（要求 PTE.U）
├── LINX_TB_FLAG_DBG_ACTIVE：该 ACR 有启用的调试断点/观察点
├── LINX_TB_FLAG_COSIM_PRECHECK：跨模型 cosim 预检查
├── LINX_TB_FLAG_FUSED_ICALL：fused icall 目标有效
└── LINX_TB_FLAG_TGT_MODIFIED：分支目标已被 SETC 修改
作用：
  - 相同 guest PC 在不同 ACR/Block 状态组合下会生成不同 TB（flags 参与 tb 比较）
  - linx_cpu_synchronize_from_tb 仅同步 pc（CF_PCREL 未启用）
  - linx_restore_state_to_opc 从 insn_start 数据恢复 env->pc
```

### 5.5 cpu_exec 主循环、异常与中断

```text
CPU 执行主循环（accel/tcg/cpu-exec.c）
cpu_exec(cpu)
├── current_cpu = cpu
├── if (cpu_handle_halt(cpu)) return EXCP_HALTED
├── RCU_READ_LOCK_GUARD(); cpu_exec_enter(cpu)
├── init_delay_params(&sc, cpu)（虚拟/宿主时钟对齐）
├── ret = cpu_exec_setjmp(cpu, &sc)
│   ├── sigsetjmp(cpu->jmp_env, 0)
│   │   ├── 0 -> cpu_exec_loop(cpu, sc)
│   │   └── !=0 -> cpu_exec_longjmp_cleanup(cpu)
│   └── return ret
└── cpu_exec_exit(cpu)

cpu_exec_loop(cpu, sc)（cpu-exec.c:1130）
├── while (!cpu_handle_exception(cpu, &ret)) {
│       TranslationBlock *last_tb = NULL;
│       int tb_exit = 0;
│       while (!cpu_handle_interrupt(cpu, &last_tb)) {
│           TCGTBCPUState s = cpu->cc->tcg_ops->get_tb_cpu_state(cpu);
│           s.cflags = cpu->cflags_next_tb;
│           if (s.cflags == -1) s.cflags = curr_cflags(cpu); else cpu->cflags_next_tb=-1;
│           if (check_for_breakpoints(cpu, s.pc, &s.cflags)) break;
│           tb = tb_lookup(cpu, s);
│           if (tb == NULL) {
│               mmap_lock(); tb = tb_gen_code(cpu, s); mmap_unlock();
│               h = tb_jmp_cache_hash_func(s.pc);
│               jc = cpu->tb_jmp_cache; jc->array[h].pc=s.pc; jc->array[h].tb=tb;
│           }
│           if (tb_page_addr1(tb) != -1) last_tb = NULL;
│           if (last_tb) tb_add_jump(last_tb, tb_exit, tb);
│           cpu_loop_exec_tb(cpu, tb, s.pc, &last_tb, &tb_exit);
│           align_clocks(sc, cpu);
│       }
│   }
└── return ret;
```

```text
cpu_loop_exec_tb 与 TB 执行
├── cpu_tb_exec(cpu, tb, &tb_exit)
│   ├── 设置 env->pc/tb 状态；调用 tb->tc.ptr 处主机代码
│   ├── 主机代码直接执行，遇到 exit_tb/goto_tb/中断检查退出
│   └── 返回 tb_exit 原因（TB_EXIT_IDX0/1/REQUESTED）
├── 若 tb_exit != TB_EXIT_REQUESTED：
│   └── *last_tb = tb（供下次 tb_add_jump 链化）
├── 若 TB_EXIT_REQUESTED：
│   ├── 若 cpu_loop_exit_requested(cpu) -> 返回（由 cpu_handle_interrupt 处理）
│   └── 否则 icount 预算耗尽：更新 icount_budget/refill decrementer
└── 每轮 align_clocks() 用 qemu_clock_get_ns 校准虚拟时钟
```

```text
异常处理：cpu_handle_exception / do_interrupt
├── cpu_handle_exception(cpu, &ret)（cpu-exec.c:878）
│   ├── if (cpu->exception_index >= 0)：
│   │   ├── 若 exception_index 是 target 异常（如 Linx EXCP_*）
│   │   ├── 调 cpu->cc->tcg_ops->do_interrupt(cpu) -> Linx linx_cpu_do_interrupt()
│   │   ├── 复位 exception_index=-1，继续执行
│   │   └── 处理 EXCP_HALTED/EXCP_DEBUG/EXCP_ATOMIC 等特殊退出
│   └── 返回 true 表示外层需退出 cpu_exec（如 HALT/DEBUG）
├── 同步异常路径（Linx）：
│   ├── translator/helper 检测异常（illegal/MMU fault/breakpoint/block fault...）
│   ├── pending_trap_cause/arg0 + helper_raise_exception -> cpu_loop_exit
│   ├── longjmp 回到 cpu_exec_setjmp
│   ├── cpu_restore_state_from_tb() 从 TB unwind 到精确 guest PC
│   └── cpu_handle_exception -> linx_cpu_do_interrupt
├── 异常结束：
│   ├── 写 SSR_ECSTATE/EBARG/TRAPNO/TRAPARG0
│   ├── CSTATE.I=0，env->acr=dst_acr，env->pc=SSR_EVBASE
│   └── 下一轮 tb_lookup 从 handle_exception 开始翻译执行
```

```text
中断处理：cpu_handle_interrupt / cpu_exec_interrupt
├── cpu_interrupt(cs, mask) / cpu_reset_interrupt()
│   ├── 设置 cs->interrupt_request |= mask
│   ├── 置 exit_request / 通过 AccelOpsClass->kick_vcpu_thread 唤醒 vCPU
│   └── 典型 mask：CPU_INTERRUPT_HARD / RESET / HALT / DEBUG / EXITTB
├── cpu_handle_interrupt(cpu, &last_tb)（cpu-exec.c:970）
│   ├── 若 cflags_next_tb 含 CF_NOIRQ -> 跳过
│   ├── 清 icount_decr.u16.high
│   ├── if (cpu_test_interrupt(cpu, ~0))：
│   │   ├── bql_lock()
│   │   ├── DEBUG -> exception_index=EXCP_DEBUG 退出
│   │   ├── HALT -> cpu->halted=1; exception_index=EXCP_HLT 退出
│   │   ├── RESET -> tcg_ops->cpu_exec_reset(cpu)
│   │   ├── 其它：tcg_ops->cpu_exec_interrupt(cpu, interrupt_request)
│   │   │   ├── Linx linx_cpu_exec_interrupt():
│   │   │   │   ├── 检查 IPENDING!=0（否则清 HARD 返回 false）
│   │   │   │   ├── cs->exception_index = EXCP_INTERRUPT
│   │   │   │   ├── if (!linx_irq_allowed(env,1)) { exception_index=-1; return false; }
│   │   │   │   └── linx_cpu_do_interrupt(cs); return true
│   │   │   └── 若 true -> cpu->exception_index=-1; *last_tb=NULL
│   │   ├── EXITTB -> *last_tb=NULL
│   │   └── bql_unlock()
│   └── if (cpu->exit_request || icount_exit_request)：
│       ├── if exception_index==-1 -> exception_index=EXCP_INTERRUPT
│       ├── return true（退出内层循环，由 cpu_handle_exception 处理）
└── 中断投递完成后：
    ├── Linx linx_cpu_do_interrupt(EXCP_INTERRUPT) 写 EBARG/TRAPNO（trapnum=44, traparg0=ctz(IPENDING)）
    ├── CSTATE.I=0；env->acr=1；env->pc=SSR_A1_EVBASE (handle_exception)
    └── 下一轮从 handle_exception 执行
```

```text
cpu_loop_exit / longjmp 机制
├── helper_raise_exception(env, excp) -> cpu_loop_exit_restore(cs)
├── cpu_loop_exit(cs) -> siglongjmp(cs->jmp_env, 1)
├── cpu_exec_setjmp 捕获 -> cpu_exec_longjmp_cleanup(cpu)
│   ├── 清理 BQL/mmap_lock/RCU 状态
│   └── 返回 cpu_exec_loop 外层，由 cpu_handle_exception 分发
└── 作用：从任意 helper/MMIO/异常检测点快速回到执行循环，保证 guest 状态可恢复
```

### 5.6 CPUState / CPUClass / LinxCPU 结构

```text
CPUState（include/hw/core/cpu.h:483；通用 CPU 运行时状态）
├── DeviceState parent_obj; CPUClass *cc;
├── int nr_threads;
├── struct QemuThread *thread; int thread_id;
├── bool running, has_waiter, thread_kicked, created, stop, stopped, unplug;
├── bool start_powered_off, crash_occurred;
├── bool exit_request;
├── int exclusive_context_count;
├── uint32_t cflags_next_tb;
├── uint32_t interrupt_request;
├── int singlestep_enabled;
├── int64_t icount_budget, icount_extra;
├── uint64_t random_seed;
├── sigjmp_buf jmp_env;           // cpu_exec_setjmp 异常 longjmp 目标
├── QemuMutex work_mutex; QSIMPLEQ_HEAD(, qemu_work_item) work_list;
├── struct CPUAddressSpace *cpu_ases;
├── AddressSpace *as; MemoryRegion *memory;
├── struct CPUJumpCache *tb_jmp_cache;  // 4096 项 TB 跳转缓存
├── GArray *gdb_regs; int gdb_num_regs/gdb_num_g_regs;
├── QTAILQ_ENTRY(CPUState) node;  // 全局 cpus_queue
├── QTAILQ_HEAD(, CPUBreakpoint) breakpoints;
├── QTAILQ_HEAD(, CPUWatchpoint) watchpoints; CPUWatchpoint *watchpoint_hit;
├── void *opaque; uintptr_t mem_io_pc;
├── int kvm_fd; ...（KVM 字段，本场景不用）
├── int cpu_index, cluster_index;
├── uint32_t tcg_cflags; uint32_t halted; int32_t exception_index;
├── bool vcpu_dirty; AccelCPUState *accel;
├── GArray *iommu_notifiers;
└── CPUNegativeOffsetState neg;   // 放最后，使 TLB 字段距 CPUState 有固定负偏移
```

```text
CPUClass（include/hw/core/cpu.h:154）
├── DeviceClass parent_class;
├── ObjectClass *(*class_by_name)(const char *cpu_model);
├── void (*list_cpus)(void);
├── void (*parse_features)(typename, str, errp);
├── int (*memory_rw_debug)(...);
├── void (*dump_state)(CPUState *, FILE *, int flags);
├── void (*query_cpu_fast)(...);
├── int64_t (*get_arch_id)(CPUState *);
├── void (*set_pc)(CPUState *, vaddr);
├── vaddr (*get_pc)(CPUState *);
├── int (*gdb_read_register/gdb_write_register)(...);
├── vaddr (*gdb_adjust_breakpoint)(...);
├── const char *gdb_core_xml_file; const char *(*gdb_arch_name)(...);
├── void (*disas_set_info)(CPUState *, disassemble_info *);
├── struct AccelCPUClass *accel_cpu;
├── const struct SysemuCPUOps *sysemu_ops;
├── const TCGCPUOps *tcg_ops;
└── int reset_dump_flags; int gdb_num_core_regs; bool gdb_stop_before_watchpoint; int max_as;
```

```text
LinxCPU / CPULinxState（target/linx/cpu.h）
├── struct LinxCPU {
│       CPUState parent_obj;
│       CPULinxState env;       // CPUArchState（紧跟 CPUState）
│       uint64_t boot_pc/boot_sp/boot_ra/boot_a0/boot_a1/boot_a2;
│       uint32_t boot_pe_id;
│       uint64_t dfx_watch_addr; uint32_t dfx_watch_len/flags;
│   }
├── CPULinxState 关键字段：
│   ├── uint64_t gpr[24]；tq[4]；uq[4]；vtq/vuq/vmq/vnq[32]；vec_p
│   ├── uint64_t ssr[0x1000]；ssr_acr[16][0x1000]；uint32_t acr
│   ├── float_status fp_status; uint32_t fcsr
│   ├── tgt/cond/carg/tgt_modified/brtype/blocktype/body_* /tmpl_*
│   ├── lb[3]/lc[3]；acr_block_state[16]；task_block_snapshot[]
│   ├── ebarg_stack[8][0x11]；tile_*；tile_reg[64][...]
│   ├── bpc/insn_pc_next/pc/insn_count
│   ├── irq_level_acr[16]；mmu_cache[2048]；bstart_cache[8192]
│   ├── QEMUTimer *timer
│   └── 大量 L4/trace/stat 字段（commit trace、minst trace、cosim、TLB stats...）
├── Linx CPU QOM 注册（target/linx/cpu.c:4605）：
│   ├── TYPE_LINX_CPU（abstract） -> TYPE_LINX_CPU_LINX（"linx"）
│   ├── dc->vmsd = &vmstate_linx_cpu
│   ├── dc->props = linx_cpu_properties（dfx-watch-addr/len/flags）
│   ├── resettable hold = linx_cpu_reset_hold
│   ├── cc->class_by_name = linx_cpu_class_by_name
│   ├── cc->dump_state/set_pc/get_pc/gdb_* / gdb_core_xml_file="linx-core.xml"
│   ├── cc->sysemu_ops = &linx_sysemu_ops
│   └── cc->tcg_ops = &linx_tcg_ops
└── Linx TCG 扩展：
    ├── accel/tcg/cpu-exec.c 顶部增加 LINX_TB_STATS/LINX_TB_HOT 统计开关
    ├── linx_tcg_tb_stat_inc() 统计 lookup/jmp_hit/hash_hit/miss/exec/gen
    ├── linx_tcg_tb_hot_record() 记录热点 PC
    ├── helper.c 中 heartbeat 输出 LINX_TB_STATS/热点快照
    └── translate.c 中大量 LINX_* 环境变量控制的 trace/cosim 调试
```

## 6. 设备、总线与固件/装载架构

### 6.1 设备类别与总线拓扑

```text
QEMU 设备模型层级（QOM 树 + qbus 树双层结构）
QOM 树（对象所有权/属性/生命周期）
└── machine
    ├── cpu[0..N]（CPU 设备）
    ├── devices（通过 child_bus / parent_bus 挂接）
    ├── buses（SysBus/PCI/virtio-bus/ISA/...）
    └── backends（chardev/netdev/blockdev/memory-backend）

qbus 树（设备连接关系；Resettable/热插拔/遍历按此树）
System bus（sysbus）
├── SysBusDevice（MMIO/PIO 设备）
│   ├── UART（linx-uart，手工 MemoryRegion；无 qdev）
│   ├── virtio-mmio[0..3]（SysBusDevice）
│   │   └── virtio-bus
│   │       ├── virtio-blk-device（slot3）
│   │       └── virtio-net-device（slot2）
│   ├── platform bus 设备（ARM/RISC-V/LoongArch virt）
│   └── 其它 SoC 设备
PCI bus（仅 x86/aarch64/riscv64/loongarch64 主流目标）
├── PCI 主机桥/根总线
├── virtio-blk-pci / virtio-net-pci
├── AHCI/IDE/NVMe
├── VGA/显示
└── LPC/ISA bridge -> ISA bus（8250 UART、i8042、PIT、RTC...）
其它总线：
├── SCSI bus、USB bus、I2C bus、SPI bus、SD bus、Virtio bus
└── 每种总线由 BusClass/RBus 实现地址空间/枚举/热插拔规则
```

```text
典型设备驱动模型（hw/ 下各设备目录）
├── 串口：hw/char/serial.c（16550）、pl011.c、linx/virt.c（linx-uart 内嵌）
├── 中断控制器：hw/intc/{ioapic,arm_gic,riscv_aplic,loongarch_*}
│   └── Linx 无独立 intc 设备，INTC 逻辑在 target/linx/cpu.c + hw/linx/virt.c
├── 定时器：hw/timer/{hpet,i8254,arm_timer,riscv_aclint,...}
│   └── Linx timer 在 target/linx/helper.c（SSR TIMER_TIME/TIMECMP）
├── 块设备：hw/block/{virtio-blk.c,ide,ahci,nvme}
├── 网络：hw/net/{virtio-net.c,e1000.c,rtl8139.c}
├── 显示：hw/display/{vga.c,virtio-gpu.c,ramfb.c}
├── PCI/PCIe：hw/pci/hw/pci-host/hw/pci-bridge
├── 固件接口：hw/nvram/fw_cfg.c（x86/ACPI 场景）、hw/arm/boot.c 等
└── 总线/桥：hw/core/sysbus.c、hw/pci-bus.c、hw/virtio/virtio-bus.c
```

### 6.2 MMIO、PIO、DMA、IRQ 编程接口

```text
MMIO 设备注册（SysBus 设备典型）
Device realize()
├── memory_region_init_io(&s->iomem, OBJECT(s), &xxx_ops, s, "xxx", size)
├── sysbus_init_mmio(SYS_BUS_DEVICE(s), &s->iomem)   // 记录到 s->mmio[]，稍后映射
├── sysbus_init_irq(SYS_BUS_DEVICE(s), &s->irq)      // 初始化输出 qemu_irq
└── 机器 init() 中：
    ├── sysbus_realize_and_unref(SYS_BUS_DEVICE(dev), &error_fatal)
    ├── sysbus_mmio_map(SYS_BUS_DEVICE(dev), 0, base_addr)
    └── sysbus_connect_irq(SYS_BUS_DEVICE(dev), 0, irq)

MemoryRegionOps 典型实现（例：linx-uart）
static const MemoryRegionOps linx_uart_ops = {
    .read = linx_uart_read,
    .write = linx_uart_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
    .valid = { .min_access_size = 1, .max_access_size = 4 },
};
访问路径：
  guest CPU / DMA -> AddressSpace -> FlatView/FlatRange -> MemoryRegion
  -> memory_region_dispatch_read/write -> access_with_adjusted_size
  -> ops->read/write (或 read_with_attrs/write_with_attrs)
```

```text
PIO（x86 端口 I/O）路径
├── MemoryRegionOps 中的 ioport 空间通过 address_space_io 访问
├── cpu_in/cpu_out/address_space_io -> ioport.c 的 I/O port 映射
├── ISA 设备通过 isa_register_ioport()/sysbus_init_ioports()
└── Linx virt 无 I/O 端口空间（所有外设 MMIO）
```

```text
DMA 与 AddressSpace
├── 设备持有 AddressSpace *dma_as 或通过 pci_get_address_space()/dma_memory_*
├── DMA 读写走 address_space_read/write（或 address_space_map + memcpy）
├── 典型设备：
│   ├── virtio：VirtIODevice.dma_as（由 VirtioBusClass.get_dma_as() 提供）
│   ├── PCI 设备：pci_dma_read/write -> pci_get_address_space(pci_dev)
│   └── 非 PCI：device_get_dma_as() / &address_space_memory
├── IOMMU 场景：DMA 地址经 IOMMU 翻译后再到系统内存
└── Linx virtio-mmio：无 IOMMU；virtio 队列描述符中的 GPA 直接指向系统内存
```

```text
中断连接（qemu_irq）
├── 设备输出引脚：qemu_irq 类型（IRQState*）
├── 接收端：中断控制器/机器自定义 handler
│   ├── x86：IOAPIC/PIC 输入引脚
│   ├── ARM：GIC SPI/PPI 输入
│   ├── RISC-V：PLIC/APLIC 输入
│   └── Linx：linx_virt_set_irq(cpu0, irq, level) -> CPU INTC IPENDING
├── 连接 API：
│   ├── sysbus_connect_irq(dev, n, irq)
│   ├── qdev_connect_gpio_out_named(dev, name, n, irq)
│   └── pci_irq_handler / qemu_allocate_irq
└── 设备触发：qemu_set_irq(s->irq, 1) / qemu_irq_pulse()
```

### 6.3 固件、内核装载、FDT/ACPI 与 ROM

```text
MachineState 中的固件/启动相关字段
├── kernel_filename / kernel_cmdline / initrd_filename / shim_filename
├── dtb / dumpdtb / fdt / dt_compatible / phandle_start
├── firmware（-bios）
├── boot_config（BootConfiguration：boot order/once/reboot-timeout...）
├── ram / ram_size / maxram_size / ram_slots / memdev
├── device_memory / nvdimms_state / numa_state
└── accelerator / cpu_type / possible_cpus / smp
```

```text
常见启动装载路径（机器自定义）
├── x86 Q35 + OVMF：
│   ├── pflash0/pflash1（OVMF code/vars）-> 复位向量 0xFFFFFFF0
│   ├── fw_cfg（etc/e820、etc/acpi、etc/smbios、etc/boot-fail-wait...）
│   ├── ACPI 表（RSDP/XSDT/FACP/DSDT/APIC/HPET/MCFG...）由 hw/i386/acpi-build.c 生成
│   └── OVMF 自动从 virtio-blk GPT ESP 启动 GRUB
├── aarch64 virt：
│   ├── pflash（AAVMF code/vars）+ fw_cfg + ACPI/DTB
│   └── `-machine virt -cpu max`；GRUB arm64-efi
├── riscv64 virt：
│   ├── OpenSBI（fw_dynamic/fw_jump）+ RISC-V EDK2 pflash + GRUB riscv64-efi
│   └── FDT（sys/firmware/devicetree）与 ACPI 双路径
├── loongarch64 virt：
│   ├── EDK2 LoongArch64 pflash + GRUB loongarch64-efi + vmlinux.efi stub
│   └── FDT/ACPI 与 EFI 启动
└── linx64 virt：
    ├── 无外部固件/无 ACPI/无 pflash
    ├── 内置宿主 C 代码启动逻辑：
    │   ├── 有 -kernel：linx_load_elf(machine->kernel_filename, ...)
    │   ├── 无 -kernel：linx_load_elf_disk() 读 vd0 MBR p1 裸 ELF
    │   └── 校验 .note.pto.isa -> 装载 PT_LOAD -> 设置 boot_pc/a1(FDT)/...
    └── FDT 由 linx_virt_build_fdt() 用 qemu_fdt_* 生成；可选 -dtb 覆盖
```

```text
QEMU 通用设备树（libfdt）接口（include/system/device_tree.h）
├── 创建/装载：
│   ├── create_device_tree(&size)
│   ├── load_device_tree(filename, &size)
│   └── machine->fdt / machine->dtb / dumpdtb
├── 节点/属性 API：
│   ├── qemu_fdt_add_subnode(fdt, "/chosen")
│   ├── qemu_fdt_setprop_string(fdt, node, prop, str)
│   ├── qemu_fdt_setprop_cell(fdt, node, prop, val)
│   ├── qemu_fdt_setprop_u64(fdt, node, prop, val)
│   ├── qemu_fdt_setprop_cells(fdt, node, prop, ...)
│   ├── qemu_fdt_setprop_sized_cells_from_array(fdt, node, prop, ...)
│   ├── qemu_fdt_setprop(fdt, node, prop, data, len)
│   └── qemu_fdt_setprop_phandle / qemu_fdt_setprop_string_array
├── 生成/打包：
│   ├── fdt_pack(fdt) / fdt_totalsize(fdt)
│   └── qemu_fdt_dumpdtb(fdt, size)（-machine dumpdtb=file）
└── Linx 实际使用：
    ├── 根 compatible="qemu,linx-virt"；/chosen bootargs/stdout-path/rng-seed
    ├── /memory@0 reg 由 linx_fdt_set_memory_reg() 生成（3 段）
    ├── /cpus + /cpus/cpu@0 + interrupt-controller
    ├── /soc serial/timer/4×virtio_mmio
    └── /aliases serial0
```

```text
ROM / 固件资产体系
├── pc-bios/：QEMU 上游默认固件目录（本工作区纯源码构建产物统一安放于 vendor/firmware/，
│   含 seabios bios-256k.bin、edk2-*-code/vars.fd、opensbi-riscv64-generic-fw_dynamic.bin...
├── roms/：固件源码子模块（edk2、seabios、opensbi、grub、u-boot 等，视配置）
├── rom_add_file()/rom_add_blob()/rom_add_vga()：
│   ├── 将 ROM 内容注册到 ROM 列表（fw_cfg/ROM BAR/pflash 等）
│   └── reset 时重新加载 ROM
├── fw_cfg：x86/ARM/RISC-V 等通过 fw_cfg 向固件暴露配置/ACPI/SMBIOS/E820
└── Linx virt 不使用 pc-bios/roms/fw_cfg：
    ├── 无 BIOS/UEFI pflash
    ├── 无 ACPI 表
    └── 引导与设备描述完全由 linx_virt_init() + FDT 完成
```

### 6.4 Linx virt 机器与设备架构映射

```text
Linx virt 机器（hw/linx/virt.c）在 QEMU 架构中的位置
├── MachineClass：
│   ├── mc->init = linx_virt_init
│   ├── default_cpu_type = TYPE_LINX_CPU_LINX
│   ├── default_cpus = 1；max_cpus = 4；default_ram_size = 128MiB
│   └── desc = "QEMU LinxISA Virtual Machine"
├── 设备组成（全部在 linx_virt_init 内手工创建/连接）：
│   ├── RAM MemoryRegion（512MiB，L4）
│   ├── LinxCPU × pe_count（1 或 4）
│   ├── LinxUARTState（内嵌；UART MMIO 0x10000000/0x100；可选 finisher 0x10009000/4）
│   ├── VirtIOMMIOProxy × 4（SysBusDevice；0x30001000 + i*0x200；IRQ 8..11）
│   │   ├── slot 3 (0x30001600, IRQ11) -> virtio-blk-device（-device 自动挂接）
│   │   └── slot 2 (0x30001400, IRQ10) -> virtio-net-device（-device 自动挂接）
│   └── 可选 DFX memwatch overlay / cross-model dump / tile dump
├── 引导与复位：
│   ├── -kernel 或 vd0 MBR p1 ELF -> linx_load_elf_buf()
│   ├── FDT 生成 -> 拷贝到 0x1ffcf910（512MiB 配置）
│   ├── exit trampoline 写入 0x1ffffff0
│   ├── 设置 LinxCPU.boot_pc/sp/ra/a0/a1/a2
│   └── qemu_register_reset(linx_virt_reset, s)
├── FDT 设备描述：
│   ├── /cpus/cpu@0/interrupt-controller（linx,cpu-intc，phandle 1，64 local IRQ）
│   ├── /soc/timer（linx,linx-timer，interrupts-extended=<1 4>）
│   ├── /soc/serial@10000000（linx,virt-uart，current-speed=115200）
│   └── /soc/virtio_mmio@30001000..30001600（virtio,mmio，IRQ 8..11）
└── 与 QEMU 通用架构的关系：
    ├── 设备注册/属性/生命周期走 QOM/qdev/SysBus
    ├── 内存/MMIO/IRQ 走 MemoryRegion/AddressSpace/qemu_irq
    ├── CPU 执行走 TCG（target/linx 前端 + TCG 后端）
    ├── 块/网络走 BlockBackend/BDS + NetClientState/virtio
    ├── 串口走 CharFrontend/Chardev（serial_hd(0) 或 stdio）
    └── 无 PCI/ACPI/UEFI/外部固件：由 machine init + FDT 替代
（详细设备寄存器/实际值见 docs/qemu-linx64-device-programmable-structures.md；
  启动引导链详见 docs/qemu-linx64-mbr-disk-boot.md）
```

```text
设备复位与电源管理挂接
├── 机器 reset：
│   ├── qemu_system_reset_request -> qemu_system_reset -> qemu_devices_reset(RESET_TYPE_COLD)
│   ├── Linx: linx_virt_reset 写 CPU PC/SP/RA/A0-A2；linx_cpu_reset_hold 清 SSR/状态
│   └── 其它设备：Resettable enter/hold/exit 或 legacy reset 回调
├── 关机：
│   ├── 设备/客户机调用 qemu_system_shutdown_request / powerdown_request
│   ├── ACPI powerdown（x86/ARM）、virtio 等设备可触发
│   └── Linx: lisc_shutdown ebreak imm=1 -> qemu_system_shutdown_request
└── VM 状态变化：
    ├── qemu_add_vm_change_state_handler 注册回调
    ├── virtio_vmstate_change / 块设备启停 / 网络后端启停
    └── Linx 设备按 VM 运行状态调整（timer 由 vCPU 执行/QEMU_CLOCK_VIRTUAL 控制）
```

## 7. 块设备层（Block Layer）架构

### 7.1 三层对象：BlockBackend -> BdrvChild -> BlockDriverState/BlockDriver

```text
块层总体结构
设备模型（virtio-blk / IDE / NVMe / floppy ...）
   │  blk_* API
   ▼
BlockBackend（设备侧句柄，block/block-backend.c:43）
   ├── char *name; int refcnt;
   ├── BdrvChild *root;              // 指向图根节点
   ├── AioContext *ctx;              // 本 backend 使用的 AioContext
   ├── DriveInfo *legacy_dinfo;      // -drive 创建的旧式信息
   ├── BlockBackendPublic public;
   ├── DeviceState *dev; const BlockDevOps *dev_ops; void *dev_opaque;
   ├── BlockBackendRootState root_state;
   ├── bool enable_write_cache;
   ├── BlockAcctStats stats;
   ├── BlockdevOnError on_read_error/on_write_error;
   ├── uint64_t perm/shared_perm; bool disable_perm;
   ├── NotifierList remove_bs_notifiers/insert_bs_notifiers;
   ├── int quiesce_counter;
   ├── QemuMutex queued_requests_lock; CoQueue queued_requests;
   ├── VMChangeStateEntry *vmsh;
   └── unsigned int in_flight;
   │
   ▼
BdrvChild（父子边，include/block/block_int-common.h:1048）
   ├── BlockDriverState *bs;
   ├── char *name; const BdrvChildClass *klass;
   ├── BdrvChildRole role; void *opaque;
   ├── uint64_t perm; uint64_t shared_perm;
   ├── bool frozen; bool quiesced_parent;
   └── QLIST_ENTRY next/next_parent;
   │
   ▼
BlockDriverState（节点，include/block/block_int-common.h:1103）
   ├── int open_flags; bool encrypted/sg/probed/force_share/implicit;
   ├── BlockDriver *drv; void *opaque;
   ├── AioContext *aio_context;
   ├── char filename[PATH_MAX]; char backing_file[PATH_MAX];
   ├── char auto_backing_file[PATH_MAX]; char backing_format[16];
   ├── QDict *full_open_options; char exact_filename[PATH_MAX];
   ├── BlockLimits bl; BdrvRequestFlags supported_{read,write,zero,truncate}_flags;
   ├── char node_name[32]; int refcnt;
   ├── BdrvOpBlocker op_blockers[BLOCK_OP_TYPE_MAX];
   ├── BlockDriverState *inherits_from;
   ├── QLIST_HEAD(, BdrvChild) children; BdrvChild *backing; BdrvChild *file;
   ├── QLIST_HEAD(, BdrvChild) parents;
   ├── QDict *options; QDict *explicit_options;
   ├── BlockdevDetectZeroesOptions detect_zeroes;
   └── ... dirty bitmap/io limits/refcnt/graph 信息 ...
   │
   ▼
BlockDriver（驱动接口，include/block/block_int-common.h:93）
   ├── const char *format_name;
   ├── bool is_filter; bool is_format; bool supports_backing; bool needs_filename;
   ├── const char *protocol_name;
   ├── QemuOptsList *create_opts/amend_opts;
   ├── const char *const *mutable_opts; strong_runtime_opts;
   ├── bdrv_open/bdrv_close/bdrv_co_preadv/bdrv_co_pwritev/bdrv_co_block_status/...
   └── 具体实现：
       ├── block/raw-format.c（raw 格式层：透传/对齐）
       ├── block/file-posix.c（POSIX 文件/块设备协议层）
       ├── block/qcow2.c（qcow2 格式：L1/L2 表、refcount、snapshot）
       └── 其它格式/协议/过滤器驱动
```

```text
块图（BDS graph）与驱动分类
├── 前端根：BlockBackend.root（BdrvChild）-> 根 BDS（格式节点，如 raw/qcow2）
├── 格式节点 children/file -> 协议节点（file-posix/host_device...）
├── 可带 backing 子节点（qcow2 backing chain）
├── filter 节点：如 throttle、copy-on-read、mirror_top、commit_top
├── 权限模型（BLK_PERM_*）：
│   ├── 每个 BdrvChild 申请 perm 与 shared_perm
│   ├── bdrv_check_perm/bdrv_set_perm 协调多父节点（例如快照/迁移）
│   └── 防止同时写/只读冲突、backing 权限冲突
└── 图锁（include/block/graph-lock.h）：
    ├── GRAPH_RDLOCK / GRAPH_WRLOCK 标注/校验
    ├── BdrvGraphRWlock 位于 AioContext.bdrv_graph
    └── 读路径通常持有读锁；修改 BDS 图/打开关闭需写锁
```

### 7.2 块 I/O 路径、协程与线程池

```text
一次 guest 块读（virtio-blk 路径）：
virtio-blk 设备
├── virtio_blk_handle_output(vq) -> virtqueue_pop() 取请求
├── virtio_blk_handle_request() 解析 virtio_blk_outhdr
├── blk_aio_preadv(blk, offset, qiov, flags, cb, opaque)
│   ├── blk_aio_prwv() 创建 BlockBackendAIOCB / Coroutine
│   └── 协程内调用 blk_co_preadv() -> bdrv_co_preadv(child, ...)
└── 完成后 virtqueue_push() + virtio_notify() -> 中断/used ring

bdrv_co_preadv(child, offset, bytes, qiov, flags)
└── bdrv_co_preadv_part(child, offset, bytes, qiov, qiov_offset, flags)
    ├── 获取 BDS = child->bs；校验权限/对齐
    ├── bdrv_pad_request()（按 request_alignment 补齐首尾，避免非对齐读）
    ├── bdrv_co_preadv_part 内层遍历：
    │   ├── 调 drv->bdrv_co_preadv_part / drv->bdrv_co_preadv
    │   ├── 或走 bdrv_driver_preadv() 通用调度
    │   └── 按 BlockLimits（max_transfer/max_iov/request_alignment）切分
    └── 返回 0/错误；协程 yield 回 AioContext，由事件循环续跑

BlockDriver 回调（格式/协议）：
├── raw-format: raw_co_preadv -> 直接转发到 bs->file（BdrvChild）-> bdrv_co_preadv
├── file-posix: raw_co_preadv -> pread/preadv（或 io_uring/aio）到宿主 fd
└── 完成时 qemu_aio_complete -> BlockAIOCB 回调 -> 设备 callback -> virtio 中断
```

```text
协程与 AioContext
├── Coroutine（include/qemu/coroutine.h / util/coroutine-*）：
│   ├── qemu_coroutine_create/enter/yield
│   ├── 块驱动 I/O 回调统一使用 co_* 协程风格
│   └── 挂起时保存栈/上下文，不阻塞线程
├── AioContext 调度：
│   ├── 协程提交到 ctx->scheduled_coroutines / co_schedule_bh
│   ├── 阻塞 I/O 通过线程池（thread-pool）或 io_uring 完成
│   └── 完成后 schedule BH / 唤醒协程
├── 线程池（include/block/thread-pool.h）：
│   ├── aio_context_set_thread_pool_params()
│   ├── thread_pool_submit_co()/submit_aio() 将阻塞 syscall 放入工作线程
│   └── 完成后在 AioContext 回调
└── ioeventfd：
    ├── 设备写 MMIO queue notify 可走 eventfd 直接唤醒 vCPU/IO 线程
    ├── Linx virtio-mmio 设置 `ioeventfd=false`（L4 配置），因此走普通 MMIO 路径
    └── 主流 PCI 目标可能启用 ioeventfd
```

### 7.3 块设备配置与 `-drive` / `-blockdev` 流程

```text
-drive 配置流程（旧式接口，LFS 五目标使用）
qemu_init() 解析 -drive -> drive_new() / DriveInfo 链表
├── 创建 BlockBackend（blk_new / blk_set_name("vd0" 等））
├── 解析 file/format/if/snapshot=on/readonly/...
├── bdrv_open() 创建 BDS 图：
│   ├── 若 format=raw -> 根 BDS(raw-format) -> file BDS(file-posix)
│   ├── snapshot=on -> 创建临时 overlay（qcow2 临时文件/内存快照）
│   └── 设置权限/缓存模式/错误策略
└── 通过 -device virtio-blk-device,drive=vd0：
    └── virtio-blk realize 时 blk_by_name("vd0") 取 BlockBackend 并绑定 blk->dev
LFS 实际例子：
├── x86_64/aarch64/riscv64/loongarch64：lfs-<t>-disk.img（GPT+ESP+ext4）
└── linx64：lfs-linx-disk.img（MBR+p1 ELF+p2 ext4）
    └── -drive if=none,id=vd0,file=...,format=raw,snapshot=on
        -device virtio-blk-device,drive=vd0
        └── Linx 引导 ROM blk_by_name("vd0") 读取 MBR p1
```

```text
BlockBackend 关键 API（block/block-backend.c）
├── blk_by_name(name) / blk_new() / blk_unref()
├── blk_attach_dev()/blk_detach_dev()（绑定 DeviceState）
├── blk_aio_preadv/pwritev/read/write/flush/discard/write_zeroes
├── blk_co_preadv/pwritev（协程版本）
├── blk_get_geometry(blk, &total_sectors)
├── blk_getlength(blk)
├── blk_enable_write_cache(blk) / blk_set_enable_write_cache()
├── blk_bs(blk) -> root->bs
└── 设备侧错误策略：blk_get_on_error()/BLOCKDEV_ON_ERROR_REPORT/STOP/ENOSPC
```

```text
块层辅助工具/接口
├── qemu-img：create/convert/check/resize/info/commit/rebase 等（tools/qemu-img.c）
├── qemu-nbd：将块设备/镜像导出为 NBD（blockdev-nbd.c / nbd/）
├── qemu-io：块层交互测试工具
├── qemu-storage-daemon：独立块导出进程（storage-daemon/）
└── 本场景：L4 只使用 QEMU 内置 block 层读取磁盘，不调用外部工具
```

## 8. 字符设备、网络与 Virtio 架构

### 8.1 Chardev（字符设备前后端）架构

```text
Chardev 前后端模型（include/chardev/char.h + include/chardev/char-fe.h）
├── 后端 Chardev（真实 IO 资源：stdio/socket/file/mux/ringbuf/...）：
│   ├── struct Chardev {
│   │       Object parent_obj;
│   │       QemuMutex chr_write_lock;
│   │       CharFrontend *fe;         // 当前绑定前端（同一时间一个）
│   │       char *label; char *filename;
│   │       int logfd; int be_open;
│   │       bool handover_yank_instance;
│   │       GSource *gsource; GMainContext *gcontext;
│       DECLARE_BITMAP(features, QEMU_CHAR_FEATURE_LAST);
│   }
│   └── ChardevClass（read/write/ioctl/connect/... 虚函数）
├── 前端 CharFrontend（设备看到的字符通道）：
│   ├── struct CharFrontend {
│   │       Chardev *chr;
│   │       IOEventHandler *chr_event;      // 事件回调（OPENED/CLOSED/...）
│   │       IOCanReadHandler *chr_can_read; // 接收端可接收字节数
│   │       IOReadHandler *chr_read;        // 接收数据回调
│   │       BackendChangeHandler *chr_be_change;
│   │       void *opaque; unsigned int tag; bool fe_is_open;
│   │   }
│   └── qemu_chr_fe_init / qemu_chr_fe_deinit
├── 前后端绑定：
│   ├── qemu_chr_fe_set_handlers(c, can_read, read, event, be_change, opaque,
│   │                            context, set_open)
│   ├── qemu_chr_fe_set_handlers_full(... sync_state ...)
│   ├── qemu_chr_fe_accept_input(&c)       // 前端告知可继续接收
│   ├── qemu_chr_fe_write_all(&c, buf, len) // 发送数据
│   └── 后端收到数据 -> qemu_chr_be_can_write()/qemu_chr_be_write() -> 前端 chr_read
└── 常见后端：
    ├── stdio（-serial stdio / 默认 serial_hd(0)）
    ├── vc（虚拟控制台，窗口模式）
    ├── socket（TCP/Unix）
    ├── file（日志/管道）
    ├── mux（多路复用，可混入 monitor）
    └── ringbuf / null / msmouse 等
```

```text
Linx UART 的 Chardev 使用
├── QEMU: linx_uart_init()
│   ├── chr = serial_hd(0)（若 -serial stdio 存在）
│   ├── if (!chr) chr = qemu_chr_new("linx-uart", "stdio", NULL)
│   ├── qemu_chr_fe_init(&s->chr, chr, &err)
│   ├── qemu_chr_fe_set_handlers(&s->chr, linx_uart_can_receive,
│   │                            linx_uart_receive, NULL, NULL, s, NULL, true)
│   └── qemu_chr_fe_set_echo(&s->chr, false)
├── 写：linx_uart_write(addr=0) -> qemu_chr_fe_write_all(&s->chr, &c, 1)
├── 读：qemu_chr 收到串口输入 -> linx_uart_receive() -> rx_buf 环形队列
└── 无中断：Linux 轮询 STATUS.RX_READY + read DATA
```

### 8.2 网络后端与 NetClientState 架构

```text
网络对象模型（include/net/net.h）
├── struct NetClientState {
│       NetClientInfo *info;
│       int link_down;
│       QTAILQ_ENTRY(NetClientState) next;
│       NetClientState *peer;          // 对端（NIC <-> netdev）
│       NetQueue *incoming_queue;
│       char *model; char *name;
│       char info_str[256];
│       unsigned receive_disabled:1;
│       NetClientDestructor *destructor;
│       unsigned int queue_index;
│       int vring_enable;
│       int vnet_hdr_len;
│       bool is_netdev; bool do_not_pad; bool is_datapath;
│       QTAILQ_HEAD(, NetFilterState) filters;
│   }
├── struct NetClientInfo {
│       NetClientDriver type;
│       size_t size;
│       NetReceive *receive;          // 接收包（后端 -> NIC）
│       NetReceiveIOV *receive_iov;
│       NetCanReceive *can_receive;
│       NetStart *start; NetStop *stop;
│       NetLoad *load; NetCleanup *cleanup;
│       LinkStatusChanged *link_status_changed;
│       QueryRxFilter *query_rx_filter;
│       NetPoll *poll;
│       HasUfo/HasUso/HasTunnel/HasVnetHdr/...;
│       SetOffload / SetVnetHdrLen / SetVnetLE/BE / GetVnetHashSupportedTypes;
│       NetAnnounce / SetSteeringEBPF / NetCheckPeerType / GetVHostNet;
│   }
├── struct NICState {
│       NetClientState *ncs; NICConf *conf;
│       MemReentrancyGuard *reentrancy_guard; void *opaque; bool peer_deleted;
│   }
└── 主要 API：
    ├── qemu_new_net_client / qemu_new_nic / qemu_del_nic
    ├── qemu_get_queue / qemu_get_subqueue / qemu_get_nic / qemu_get_nic_opaque
    ├── qemu_can_send_packet / qemu_can_receive_packet
    ├── qemu_send_packet / qemu_sendv_packet / qemu_send_packet_async
    ├── qemu_receive_packet / qemu_send_packet_raw
    └── qemu_foreach_nic / qemu_find_netdev
```

```text
网络拓扑与后端
NIC 设备（virtio-net-device / e1000 / ...）
   NetClientState（NIC 侧，peer 指向 netdev）
       │  qemu_send_packet -> 对端 netdev->info->receive
       ▼
Netdev 后端（-netdev user/tap/socket/bridge/...）
├── user（slirp，net/slirp.c）：用户态协议栈，默认 10.0.2.0/24，
│   DHCP 10.0.2.15、网关 10.0.2.2、DNS 10.0.2.3（LFS 使用）
├── tap（Linux TAP 设备，net/tap.c）
├── socket（TCP/Unix 连接）
├── hubport / bridge / vde / stream / dgram
└── 过滤/镜像：NetFilterState（net/filter-*.c）
```

```text
Linx virtio-net 实际关联
├── QEMU：-netdev user,id=n0 -device virtio-net-device,netdev=n0
│   ├── virtio-net 设备创建 NetClientState（peer = user netdev）
│   ├── virtio-net 配置空间：mac=52:54:00:12:34:56、mtu=1500、mq=1
│   └── 队列：rxq0/txq0/ctrlq（各 QUEUE_NUM=1024）
└── guest Linux：
    ├── virtio1 -> eth0（MAC 52:54:00:12:34:56）
    ├── systemd-networkd 静态 10.0.2.15/24（或 DHCP）
    └── 网络包经 virtio-net -> NetClientState -> slirp -> 宿主 socket
```

### 8.3 Virtio 架构：VirtIODevice、VirtQueue、传输层与 vhost

```text
Virtio 分层架构
Virtio 设备驱动模型（hw/virtio/virtio.c）
├── struct VirtIODevice {
│       DeviceState parent_obj;
│       const char *name;
│       uint8_t status;           // ACKNOWLEDGE/DRIVER/DRIVER_OK/FEATURES_OK...
│       uint8_t isr;              // 中断状态位（VIRTIO_MMIO_INT_VRING/CONFIG）
│       uint16_t queue_sel;
│       VIRTIO_DECLARE_FEATURES(host_features);    // 设备支持特性
│       VIRTIO_DECLARE_FEATURES(guest_features);   // 驱动已协商特性
│       VIRTIO_DECLARE_FEATURES(backend_features); // 后端支持特性（vhost...）
│       size_t config_len; void *config;
│       uint16_t config_vector; uint32_t generation;
│       int nvectors;
│       VirtQueue *vq;            // 队列数组
│       MemoryListener listener;
│       uint16_t device_id;
│       bool vm_running, broken, use_disabled_flag, disabled;
│       bool use_started, started, start_on_kick, disable_legacy_check, vhost_started;
│       VMChangeStateEntry *vmstate;
│       char *bus_name; uint8_t device_endian;
│       AddressSpace *dma_as;
│       QLIST_HEAD(, VirtQueue) *vector_queues;
│       EventNotifier config_notifier;
│       bool device_iotlb_enabled;
│   }
├── struct VirtioDeviceClass {
│       DeviceClass parent;
│       DeviceRealize realize/unrealize;
│       get_features_ex/set_features_ex/get_features/bad_features/set_features;
│       validate_features/get_config/set_config/reset/set_status;
│       queue_reset/queue_enable;
│       uint64_t legacy_features;
│       guest_notifier_pending/mask;
│       start_ioeventfd/stop_ioeventfd;
│       pre_load_queues/save/load/post_load;
│       const VMStateDescription *vmsd;
│       ... get_vhost / toggle_device_iotlb ...
│   }
├── struct VirtQueue（hw/virtio/virtio.c）：
│   ├── VRing vring;              // num/num_default/align/desc/avail/used + caches
│   ├── VirtQueueElement *used_elems;
│   ├── uint16_t last_avail_idx; bool last_avail_wrap_counter;
│   ├── uint16_t shadow_avail_idx; bool shadow_avail_wrap_counter;
│   ├── uint16_t used_idx; bool used_wrap_counter;
│   ├── uint16_t signalled_used; bool signalled_used_valid;
│   ├── bool notification;
│   ├── uint16_t queue_index; unsigned int inuse;
│   ├── uint16_t vector;
│   ├── VirtIOHandleOutput handle_output;
│   ├── VirtIODevice *vdev;
│   ├── EventNotifier guest_notifier/host_notifier;
│   └── bool host_notifier_enabled; QLIST_ENTRY node;
│   }
├── struct VirtQueueElement {
│       unsigned int index, len, ndescs, out_num, in_num;
│       bool in_order_filled;
│       hwaddr *in_addr, *out_addr;
│       struct iovec *in_sg, *out_sg;
│   }
└── Virtio 传输层（VirtioBusClass / VirtioBusState，include/hw/virtio/virtio-bus.h）
    ├── notify(d, vector) / save_config / save_queue / load_config / load_queue
    ├── set_guest_notifiers / set_host_notifier_mr / vmstate_change
    ├── query_nvectors / ioeventfd_enabled / ioeventfd_assign
    ├── get_dma_as / iommu_enabled
    ├── 具体传输：
    │   ├── virtio-mmio（hw/virtio/virtio-mmio.c）：MMIO 寄存器 + VirtIOMMIOProxy
    │   └── virtio-pci（hw/virtio/virtio-pci.c）：PCI BAR + MSI-X + ioeventfd
    └── vhost/vhost-user/vhost-vdpa：内核/用户态后端加速
```

```text
Virtio 队列与特性协商流程（现代 virtio-mmio v2）
1) 驱动读 MAGIC/VERSION/DEVICE_ID/VENDOR_ID
2) 读 DEVICE_FEATURES（按 DEVICE_FEATURES_SEL 选择 64-bit 高/低 32 位）
3) 写 DRIVER_FEATURES（DRIVER_FEATURES_SEL 选择高/低）
4) 写 STATUS: ACKNOWLEDGE(1) -> DRIVER(2) -> FEATURES_OK(8) -> DRIVER_OK(15)
5) 队列配置（每个队列）：
   ├── 写 QUEUE_SEL = n
   ├── 读 QUEUE_NUM_MAX
   ├── 写 QUEUE_NUM = num
   ├── 写 QUEUE_DESC_LOW/HIGH、QUEUE_AVAIL_LOW/HIGH、QUEUE_USED_LOW/HIGH
   └── 写 QUEUE_READY = 1
6) 驱动填充 avail ring，写 QUEUE_NOTIFY（或 ioeventfd）通知设备
7) 设备 handle_output -> virtqueue_pop() 取请求 -> 处理 ->
   virtqueue_push() -> virtio_notify() -> 触发中断
8) 驱动读 INTERRUPT_STATUS，写 INTERRUPT_ACK 清 ISR
```

```text
Linx virtio-mmio 事实（与第 8.3 架构对应）
├── 4 个 VirtIOMMIOProxy（SysBusDevice），0x30001000 + i*0x200；IRQ 8..11
├── VirtIOMMIOProxy 字段（include/hw/virtio/virtio-mmio.h）：
│   ├── SysBusDevice parent_obj; MemoryRegion iomem; qemu_irq irq;
│   ├── bool legacy; uint32_t flags;
│   ├── host_features_sel / guest_features_sel / guest_page_shift;
│   ├── VirtioBusState bus; bool format_transport_address;
│   ├── uint32_t guest_features[2];
│   └── VirtIOMMIOQueue vqs[VIRTIO_QUEUE_MAX]（num/enabled/desc/avail/used）
├── 实际绑定：
│   ├── slot3 0x30001600 IRQ11: virtio-blk-device -> virtio0 -> /dev/vda
│   │   └── 1 个队列（QUEUE_NUM=1024）；seg_max=254；blk_size=512
│   └── slot2 0x30001400 IRQ10: virtio-net-device -> virtio1 -> eth0
│       └── 3 个队列（rxq0/txq0/ctrlq，均 QUEUE_NUM=1024）
├── 传输配置：force-legacy=false, ioeventfd=false, format_transport_address=true
└── 寄存器/队列细节与实际值见 docs/qemu-linx64-device-programmable-structures.md
```

## 9. QAPI/Monitor、迁移、GDB、Trace、Plugin 与安全架构

### 9.1 QAPI、QObject 与 QMP/HMP Monitor

```text
QAPI 代码生成架构
├── 源 schema：qapi/*.json（machine.json、run-state.json、block.json、migration.json、
│   net.json、char.json、virtio.json、qom.json、misc.json 等）
├── 生成器：scripts/qapi/（Python）
│   ├── 解析 JSON schema -> 类型/命令/事件/枚举描述
│   ├── 生成 C 代码：qapi-types-*.c/.h、qapi-visit-*.c/.h、qapi-commands-*.c/.h、
│   │   qapi-events-*.c/.h、qapi-init-commands.c
│   └── 生成文档/头文件供 monitor/qmp 使用
├── 动态对象层 QObject（qobject/）：
│   ├── QObject 基类；QDict（键值）、QList（列表）、QString、QNum/QInt/QFloat、QBool、QNull
│   ├── qdict_get_str/int/bool()、qdict_put_str/int()、qobject_ref/unref
│   └── 作为 JSON 反序列化/序列化的中间对象
└── 生成产物实际位置：build/.../qapi/qapi-types-run-state.h 等
```

```text
Monitor 架构（monitor/）
├── Monitor 基类（include/monitor/monitor.h）：
│   ├── MonitorQMP（QMP JSON 命令/事件）
│   ├── MonitorHMP（人类可读 HMP 命令）
│   └── monitor_init_qmp() / monitor_init_hmp() / monitor_init()
├── QMP 请求/响应路径：
│   ├── Chardev（socket/stdio）收到一行 JSON -> monitor_qmp_read()
│   ├── QMPRequest 入队 mon->qmp_requests
│   ├── qmp dispatcher 协程 monitor_qmp_dispatcher_co()
│   ├── monitor_qmp_dispatch() -> qmp_dispatch(mon->commands, req, oob, ...)
│   │   ├── qmp_dispatch_check_obj() 校验 "execute"/"arguments"/"id"
│   │   ├── 按命令表找 QmpCommand -> 调用 QAPI 生成的 qmp_* 处理函数
│   │   └── 序列化返回 QObject 为 JSON 响应写回 Chardev
│   └── qmp_dispatch 支持 out-of-band（OOB）命令与普通命令分队列
├── HMP：
│   ├── 命令表 hmp-commands.hx / hmp-commands-info.hx（脚本生成）
│   ├── monitor_read_command() 读一行 -> 解析并执行 HMP handler
│   └── 多数 HMP 命令封装 QMP 或直接调用内部函数
├── QMP 事件：qapi_event_send_*() -> 广播给所有 MonitorQMP
└── 常用 QMP 命令：
    ├── query-status / stop / cont / system_reset / quit / powerdown
    ├── query-cpus-fast / human-monitor-command
    ├── blockdev-add / blockdev-del / blockdev-open-tray / query-block
    ├── netdev_add / netdev_del / query-netdev
    ├── device_add / device_del / qom-get / qom-set / qom-list
    └── migrate / migrate-incoming / query-migrate / dump-guest-memory
```

### 9.2 迁移（Migration）与 VMState 架构

```text
迁移总体结构（migration/）
├── 迁移状态机（migration/migration.c）：
│   ├── MigrationState（全局迁移对象）：state、parameters、channels、capabilities、
│   │   dirty bitmap、rate limit、postcopy 状态、error...
│   ├── 状态：SETUP -> ACTIVE -> PRE_SWITCHOVER -> DEVICE -> COMPLETED/FAILED/CANCELLED
│   ├── precopy（增量拷贝）：dirty bitmap 多轮迭代
│   └── postcopy（后拷贝）：先切到目标机，缺页通过 userfaultfd 请求源机
├── 迁移传输通道（migration/channel.c / channel-*.c）：
│   ├── main / return-path / postcopy / CPR 等 channel
│   ├── QIOChannel（socket/file/exec/rdma/tls...）
│   └── 多通道并行迁移
├── 迁移流格式：QEMUFile（migration/qemu-file.c:45）
│   ├── struct QEMUFile {
│   │       QIOChannel *ioc;
│   │       bool is_writable;
│   │       int buf_index, buf_size;
│   │       uint8_t buf[IO_BUF_SIZE=32768];
│   │       DECLARE_BITMAP(may_free, MAX_IOV_SIZE=64);
│   │       struct iovec iov[64]; unsigned int iovcnt;
│   │       int last_error; Error *last_error_obj;
│   │       bool can_pass_fd; QTAILQ_HEAD(, FdEntry) fds;
│   │   }
│   ├── qemu_put_buffer/qemu_get_buffer/qemu_put_byte/qemu_get_byte
│   ├── qemu_put_be16/32/64 / qemu_get_be16/32/64
│   ├── qemu_fflush/qemu_fclose/qemu_file_shutdown
│   └── 支持 fd 传递（SCM_RIGHTS）
└── 迁移内容：
    ├── 全局状态（vmstate 配置/runstate）
    ├── CPU 状态（CPUState + target CPU vmsd）
    ├── RAM（RAMBlock，按页 bitmap 传输）
    ├── 设备状态（每个 DeviceClass.vmsd 的 VMStateDescription）
    └── 块设备状态（BDS dirty bitmap/块迁移、block migration）
```

```text
VMState 描述结构（include/migration/vmstate.h:172/189）
├── struct VMStateField {
│       const char *name;
│       const char *err_hint;
│       size_t offset;
│       size_t size;
│       size_t num;
│       size_t num_offset;
│       size_t num_nz;
│       const VMStateInfo *info;
│       int version_id;
│       bool (*field_exists)(void *opaque, int version_id);
│       enum VMStateFlags flags;
│       ... VMS_* ...
│   }
├── struct VMStateDescription {
│       const char *name;
│       bool unmigratable;
│       bool early_setup;
│       int version_id;
│       int minimum_version_id;
│       MigrationPriority priority;
│       int (*pre_load/post_load/pre_save/post_save)(...);
│       bool (*needed)(void *opaque);
│       const VMStateField *fields;
│       const VMStateDescription * const *subsections;
│   }
├── 常用宏：VMSTATE_INT32/UINT32/UINT64/BOOL/BUFFER/STRUCT/ARRAY/QTAILQ/...
├── 序列化流程（migration/vmstate.c）：
│   ├── vmstate_save_state(f, vmsd, opaque, vmdesc) -> 遍历 fields → qemu_put_*
│   ├── vmstate_load_state(f, vmsd, opaque, version_id) -> 遍历 fields → qemu_get_*
│   └── 兼容性：version_id/minimum_version_id/field_exists 控制字段裁剪
└── 设备注册：
    ├── device_set_realized() 调 vmstate_register_with_alias_id()
    ├── 每个设备/CPU 的 vmsd 注册到全局
    └── LinxCPU: dc->vmsd = &vmstate_linx_cpu；LinxVirtMachineState 本身未定义独立
        VMStateDescription（L4 未使用迁移/快照）
```

### 9.3 GDB Stub 与调试架构

```text
GDB 远程调试（gdbstub/）
├── gdbstub/system.c（软系统模拟）：
│   ├── gdbserver_start(device, errp)：
│   │   ├── 解析 -s / -gdbdev（tcp::port / unix:path / stdio）
│   │   └── 启动 gdbstub 监听/连接
│   ├── gdb_exit(code)
│   ├── gdb_read_register/gdb_write_register（调用 CPUClass.gdb_*）
│   ├── breakpoint/watchpoint 注册：cpu_breakpoint_insert/cpu_watchpoint_insert
│   └── 单步执行/继续/中断（CPU_INTERRUPT_DEBUG/单步标志）
├── gdbstub/gdbstub.c（协议解析/打包）：
│   ├── GDB RSP 数据包（$...#checksum）
│   ├── 读写寄存器/内存/断点/继续/单步/线程/扩展查询
│   └── 使用 gdb-xml 寄存器描述：configs/targets/linx64-softmmu.mak 指定
│       TARGET_XML_FILES= gdb-xml/linx-core.xml
├── Linx GDB：
│   ├── CPUClass.gdb_core_xml_file = "linx-core.xml"
│   ├── CPUClass.gdb_arch_name = linx_gdb_arch_name
│   ├── CPUClass.gdb_read_register/gdb_write_register = linx_*（target/linx/gdbstub.c）
│   └── CPUClass.gdb_stop_before_watchpoint = true
├── 调试触发：
│   ├── -s -S：启动时暂停，等待 GDB 连接
│   ├── gdbstub 设置断点/观察点 -> CPUState.breakpoints/watchpoints
│   └── CPU 执行前 check_for_breakpoints()/debug_excp_handler 产生 EXCP_DEBUG
└── 与 QEMU 内部调试区别：
    ├── GDB 调试 guest（远程协议）
    ├── `-d`/`qemu_log_mask` 调试 QEMU 自身/TB/中断
    └── `-trace`/QMP 调试设备事件/状态
```

### 9.4 Trace、日志与性能可观测性

```text
Trace 架构（trace/ + trace-events）
├── trace-events 源文件（各目录下，如 hw/linx/trace-events、target/linx/trace-events）
│   ├── 声明 trace 事件与格式串（如 linx_virt_loaded_elf(entry, image_end)）
│   └── 生成 trace.h / trace.c 的 trace_* 函数
├── 控制层：
│   ├── trace/control.c：全局 trace_event_set_state_dynamic/enable
│   ├── trace/control.h：trace_event_get_state(id)、trace_event_get_state_backends(id)
│   ├── trace/qmp.c：QMP trace-event-get-state/set-state
│   └── trace/trace-hmp-cmds.c：HMP trace 命令
├── 后端（trace/backend-*.c）：
│   ├── log（-trace backend=log，写文件/日志）
│   ├── simple（-trace backend=simple，固定缓冲/快速）
│   ├── ftrace（Linux tracepoint/ftrace）
│   └── dtrace/ust 等（视构建）
├── 启用方式：
│   ├── `-trace enable=linx_virt_loaded_elf,linx_virt_fdt,linx_virt_reset`
│   ├── `-trace "linx_*"`（通配）
│   ├── `-D file` 指定 trace 输出文件
│   └── 运行时 QMP `trace-event-set-state`
└── 实际 Linx 使用：
    ├── `-trace enable=linx_virt_loaded_elf` 输出 entry=0x0 image_end=0xcf5351
    ├── `-trace enable=linx_virt_fdt` 输出 fdt=0x1ffcf910 size=0x6d6
    └── `-trace enable=linx_virt_reset` 输出 entry=0x0 sp=0x1ffefff0 tramp=0x1ffffff0
```

```text
QEMU 日志/debug 输出（include/qemu/log.h）
├── qemu_log_mask(mask, fmt, ...)：
│   ├── 掩码位：
│   │   ├── CPU_LOG_TB_OUT_ASM (1<<0)   // TB 输出主机汇编
│   │   ├── CPU_LOG_TB_IN_ASM  (1<<1)   // TB 输入 guest 汇编
│   │   ├── CPU_LOG_TB_OP      (1<<2)   // TCG IR
│   │   ├── CPU_LOG_TB_OP_OPT  (1<<3)   // 优化后 TCG IR
│   │   ├── CPU_LOG_INT        (1<<4)   // 中断/异常
│   │   ├── CPU_LOG_EXEC       (1<<5)   // TB 执行
│   │   ├── CPU_LOG_PCALL      (1<<6)
│   │   ├── CPU_LOG_TB_CPU     (1<<8)   // 执行前 CPU 状态
│   │   ├── CPU_LOG_RESET      (1<<9)
│   │   ├── CPU_LOG_MMU        (1<<12)
│   │   ├── CPU_LOG_TB_NOCHAIN (1<<13)
│   │   ├── CPU_LOG_PAGE       (1<<14)
│   │   ├── CPU_LOG_TB_OP_IND  (1<<16)
│   │   ├── CPU_LOG_TB_FPU     (1<<17)
│   │   ├── CPU_LOG_PLUGIN     (1<<18)
│   │   └── CPU_LOG_TB_VPU     (1<<21)
│   ├── `-d in_asm,op,op_opt,out_asm,int,exec,page,cpu,...` 控制
│   ├── `-dfilter` 限制地址范围
│   └── qemu_log_trylock()/qemu_log_unlock()
├── `-d` 与 Linx trace：
│   ├── LINX 自定义环境变量控制大量细节（LINX_COMMIT_TRACE/MINST_TRACE/COSIM/
│   │   LINX_TB_STATS/LINX_TB_HOT/LINX_MEM_TRACE/LINX_TP_TRACE/LINX_TLB_FILL_TRACE...）
│   └── 实现在 target/linx/{translate.c,helper.c,cpu.c} 与 accel/tcg/cpu-exec.c
└── 其它输出：
    ├── error_report/error_setg（QEMU 错误）
    ├── warn_report、info_report、qemu_log
    └── `-d guest_errors` 输出设备/guest 非法访问日志
```

```text
TCG 性能与统计（Linx 扩展）
├── LINX_TB_STATS / LINX_QEMU_TB_STATS=1：
│   ├── cpu-exec.c 统计：exec/lookup/jmp_hit/hash_hit/miss/gen/flush/phys_invalidate
│   ├── linx_tcg_tb_stats_snapshot() 读取统计
│   └── helper.c heartbeat 输出 LINX_TB_STATS...
├── LINX_TB_HOT=1：记录热点 PC lookup/jmp_hit/hash_hit/miss
├── LINX_TP_TRACE：SSR 读写/TP 切换轨迹
├── LINX_TLB_FILL_TRACE / LINX_QEMU_TLB_FILL_TRACE：TLB fill 轨迹
├── LINX_COMMIT_TRACE/MINST_TRACE/COSIM_ENABLE：指令提交/跨模型比对轨迹
└── 注意：这些统计/轨迹默认关闭，避免影响性能与日志体积
```

### 9.5 TCG 插件、Replay/icount 与安全

```text
TCG 插件框架（plugins/ + accel/tcg/plugin-gen.c）
├── 插件 API：qemu_plugin_register_vcpu_tb_trans_cb / vcpu_insn_exec_cb /
│   mem_cb / register_vcpu_init_cb 等
├── 翻译时：
│   ├── plugin_gen_tb_start(cpu, db) -> 为 TB 生成插件回调/元数据
│   ├── plugin_gen_insn_start() / plugin_gen_insn_end() 为每条指令插入回调
│   └── 生成代码在运行时回调插件（plugin-gen.c）
├── 加载：-plugin <shared.so>,arg=...
└── 本场景未使用插件
```

```text
record/replay 与 icount（replay/ + accel/tcg/icount-common.c）
├── icount 模式：
│   ├── 每个 guest 指令消耗固定虚拟时间（-icount shift=N,align=on,sleep=on）
│   ├── cpu->neg.icount_decr.u16.low / icount_budget / icount_extra
│   ├── TB 生成时 cflags 含 CF_USE_ICOUNT；每 TB 减少计数
│   └── 预算耗尽退出 TB -> cpu_handle_interrupt/align_clocks 重新填充
├── record/replay：
│   ├── 记录/重放外部输入（定时器、中断、设备事件、RNG、网络/块返回值）
│   ├── replay/replay.c、replay/replay-input.c、replay/replay-events.c
│   ├── replay_mutex 保护事件流
│   └── 目标：确定性重放/调试
└── Linx L4：未启用 icount/replay；Qtimer 用 QEMU_CLOCK_VIRTUAL 普通模式
```

```text
安全/沙箱（-sandbox）
├── 主循环初始化后：parse_sandbox() 处理 `-sandbox on/observe/deny,obsolete=...`
├── system/qemu-seccomp.c：seccomp-bpf 白名单/黑名单
├── os_setup_post()：降权/停止线程/信号处理
├── QEMU 设备/后端访问控制：对象权限（QOM object permissions）
└── 本场景：LFS 启动未启用 -sandbox
```

## 10. 构建系统、目标/主机抽象与 Linx 目标实现

### 10.1 目标/主机构建矩阵

```text
configure 与 meson 目标选择
├── configure：
│   ├── 解析 --target-list=... / --target-list-exclude=...
│   ├── 探测 host 编译工具/依赖/可选特性（KVM/Xen/GTK/VNC/SDL/TPM/...）
│   ├── 生成 config-host.mak（SRC_PATH/TARGET_DIRS/...）
│   └── 调用 meson setup build（生成 build.ninja）
├── meson.build：
│   ├── target list 每项格式为 <target_name>-<target_type>：
│   │   ├── linx64-softmmu -> TARGET_NAME=linx64, TARGET_TYPE=softmmu
│   │   └── linx64-linux-user -> TARGET_NAME=linx64, TARGET_TYPE=linux-user
│   ├── 读取 configs/targets/<target>.mak 得到 TARGET_ARCH/TARGET_BASE_ARCH/...
│   ├── 合并同 TARGET_BASE_ARCH 配置（target_base_arch）
│   ├── target_arch[base] = 目标源码集合（target/<base>）
│   └── 生成可执行：
│       ├── system 模式：名称 = 'qemu-system-' + target_name
│       └── user 模式：名称 = 'qemu-' + target_name
└── ninja：
    ├── 编译通用对象（system/hw/block/chardev/net/...）
    ├── 编译目标对象（target/linx/...）
    ├── 编译 TCG 后端（tcg/<host>/...）
    └── 链接 qemu-system-linx64 / qemu-linx64
```

```text
Linx 目标构建配置（configs/targets/linx64-softmmu.mak）
├── TARGET_ARCH=linx64
├── TARGET_BASE_ARCH=linx
├── TARGET_LONG_BITS=64
├── TARGET_NOT_USING_LEGACY_LDST_PHYS_API=y
├── TARGET_XML_FILES= gdb-xml/linx-core.xml
└── target/linx/meson.build：
    ├── decodetree.process('insn16.decode', '--static-decode=decode_insn16', '--insnwidth=16')
    ├── decodetree.process('insn32.decode', ...)
    ├── decodetree.process('insn48.decode', ...)
    ├── decodetree.process('insn64.decode', ...)
    └── 源文件：first_use.c/gdbstub.c/helper.c/tile_cube_058.c/translate.c
        + (CONFIG_USER_ONLY ? cpu_user.c : cpu.c)
hw/linx/：
├── hw/linx/meson.build：ss.add(files('tile-state-dump.c', 'virt.c'))
└── hw/linx/Kconfig：
    config LINX_VIRT
        bool
        default y
        depends on LINX
        select DEVICE_TREE
        select SERIAL
        select VIRTIO_MMIO
```

```text
主机 TCG 后端与构建（tcg/）
├── 按 host 架构选择 tcg/<host>/tcg-target.c.inc
│   ├── x86_64 / aarch64 / riscv64 / loongarch64 / i386 / s390x / ppc64 / ...
│   └── 无 JIT 后端时可用 TCI 解释器（tcg/tci.c）
├── 主机与客户机架构关系：
│   ├── 客户机 = 被模拟指令集（linx64 / x86_64 / aarch64 / ...）
│   ├── 主机 = 运行 QEMU 的 CPU（本工作区 Linux x86_64 主机）
│   └── QEMU 可在同一源码树中交叉模拟多个客户机架构
└── 实际工作区：
    ├── build/targets/linx64/host/qemu-system-gtk：host 本机 + 客户机 linx64
    ├── 编译产物 qemu-system-linx64（45,059,056 B）
    └── build/targets/linx64/host/qemu-static：host 本机 + 客户机 linx64（user-mode）
```

### 10.2 Linx 目标代码结构（target/linx/）

```text
target/linx/ 文件职责
├── cpu.h / cpu.c
│   ├── LinxCPU / CPULinxState / LinxCPUClass
│   ├── GPR[24]、SSR[0x1000]、ACR[16][0x1000]、tq/uq/vec/tile 状态
│   ├── 异常/中断/MMU/TLB fill/do_interrupt
│   ├── linx_tcg_ops / linx_sysemu_ops
│   ├── CPU realize/reset_hold/class_init/type_init
│   └── DFX watchpoint 属性、VMState
├── translate.c（9656 行）
│   ├── DisasContext + TranslatorOps（linx_tr_ops）
│   ├── 指令解码（decodetree + opcode meta）
│   ├── trans_* 指令翻译函数（算术/访存/分支/Block/SSR/FPU/Tile/Vector）
│   ├── TCGv 全局变量映射 guest 状态
│   └── 大量 LINX_* trace/cosim 环境变量控制
├── helper.c
│   ├── SSR 读写/交换/位操作 helper
│   ├── 异常/陷阱/中断投递辅助
│   ├── MMU/页表/IOMMU 翻译
│   ├── FPU/Tile/Cube 辅助
│   ├── timer/reboot/finisher/syscall 相关辅助
│   ├── trace/heartbeat/stats/cosim 输出
│   └── 可选 include linx/model/emulator/minst_record_c.h（跨模型记录）
├── first_use.c / first_use.h
│   ├── ECONFIG sanitize（allowed mask 0x000000030000000f）
│   ├── VECTOR/CUBE first-use 检查（ACR2）
│   └── LINX_ECONFIG_RESET = 0x0000000300000008
├── tile_cube_058.c/.h、tile_isa_058.h、tile_numeric_058.h、tile_transaction.h
│   └── Tile/Cube 扩展状态与数值运算 helper
├── insn16/32/48/64.decode
│   └── decodetree 输入的指令编码模式
├── linx_opcode_ids_gen.h / linx_opcode_meta_gen.h
│   └── 生成的 opcode id/元数据（mask/match/mnemonic/operand kind/source）
├── gdbstub.c
│   └── Linx GDB 寄存器读写
├── docs/linxisa/{README.md,qemu-usage.md,bringup-plan.md}
│   └── Linx QEMU 使用说明/bring-up 计划
└── 说明：
    ├── LinxISA 是块指令集（Block ISA）：BSTART/Block Header/BPC/BPCN/EBARG/
    │   ACR/SSR/Block 异常等概念贯穿 translate/helper/cpu
    └── QEMU 侧通过 TCG 前端把块指令翻译成普通 TCG IR/temp，保留块元数据在 env 中
```

### 10.3 Linx virt 机器与 QEMU 设备/内存/TCG 的连接点

```text
hw/linx/virt.c 在架构各层的连接
├── QOM/qdev 层：
│   ├── MachineClass("virt") -> linx_virt_init()
│   ├── LinxVirtMachineState 内嵌 LinxUARTState / LinxCore4State / qemu_irq[4]
│   ├── 创建 LinxCPU 对象（cpu_create(TYPE_LINX_CPU_LINX)）
│   └── 创建 4 个 VirtIOMMIOProxy（qdev_new + sysbus_realize + sysbus_mmio_map）
├── Memory 层：
│   ├── memory_region_add_subregion(system_memory, 0, machine->ram)
│   ├── linx_uart_init(): memory_region_init_io + add_subregion(0x10000000)
│   ├── 可选 finisher/DFX overlay（add_subregion_overlap）
│   └── virtio-mmio iomem 通过 sysbus_mmio_map 映射 0x30001000+i*0x200
├── IRQ 层：
│   ├── qemu_allocate_irq(linx_virt_set_irq, cpu0, 8+i)
│   ├── sysbus_connect_irq(virtio-mmio, 0, irq)
│   └── linx_virt_set_irq -> CPU INTC IPENDING set + cpu_interrupt(HARD)
├── TCG/CPU 层：
│   ├── linx_virt_reset() 设置 env->pc/SP/RA/A0/A1/A2/pe_id
│   ├── LinxCPU TCG 前端读取 SSR/CSTATE/ACR/IPENDING/timer
│   └── 访存走 linx_cpu_tlb_fill -> linx_mmu_translate -> tlb_set_page
├── 块层：
│   ├── -drive creates BlockBackend "vd0"
│   └── blk_by_name("vd0") -> 读取 MBR/p1 ELF（linx_load_elf_disk）
│   └── Linux 中 virtio-blk -> BlockBackend -> BDS 图（raw -> file-posix）
├── 网络/字符层：
│   ├── -netdev user -> NetClientState -> virtio-net
│   └── -serial stdio / serial_hd(0) -> Chardev -> linx-uart CharFrontend
└── FDT 层：
    ├── linx_virt_build_fdt -> qemu_fdt_* -> fdt_blob 拷贝到 guest RAM
    └── Linux 通过 /soc/timer、/soc/serial、/soc/virtio_mmio、/cpus/cpu-intc 探测
```

### 10.4 LFS 五目标 QEMU 使用方式（配置与架构映射）

```text
LFS 五目标 QEMU 参数与架构对应
目标         QEMU 二进制/来源                    机器/启动链                              L4 根盘
─────────────────────────────────────────────────────────────────────────────────────────────────────
x86_64       qemu-system-x86_64（宿主）          -machine q35 + OVMF pflash + GRUB EFI    lfs-x86_64-disk.img
             TARGET_QEMU_SYSTEM                 Linux 7.1.8 bzImage-7.1.8                GPT+ESP+ext4
aarch64      qemu-system-aarch64（宿主）         -machine virt -cpu max + AAVMF pflash     lfs-aarch64-disk.img
             TARGET_QEMU_SYSTEM                 + GRUB arm64-efi / Image-7.1.8           GPT+ESP+ext4
riscv64      qemu-system-riscv64（宿主）         OpenSBI + RISC-V EDK2 pflash + GRUB      lfs-riscv64-disk.img
             TARGET_QEMU_SYSTEM                 riscv64-efi / Image-7.1.8                GPT+ESP+ext4
loongarch64  qemu-system-loongarch64（宿主）     EDK2 LoongArch64 pflash + GRUB           lfs-loongarch64-disk.img
             TARGET_QEMU_SYSTEM                 loongarch64-efi + vmlinux.efi stub       GPT+ESP+ext4
linx64       qemu-system-linx64（工作区源码构建） -machine virt + 无固件/无 GRUB            lfs-linx-disk.img
             build/targets/linx64/host/...      + QEMU C 代码 MBR 磁盘引导 ROM           MBR+p1 ELF+p2 ext4
```

```text
Linx64 实际构建产物与运行命令（L4）
构建：
  build/targets/linx64/host/qemu-system-gtk/config-host.mak
    SRC_PATH=.../src/targets/linx64/qemu-linx
    TARGET_DIRS=linx64-softmmu
  产物：.../host/qemu-system-gtk/qemu-system-linx64
运行（scripts/lfs/stages/chapter11-diskboot.sh）：
  qemu-system-linx64 -display none -serial stdio -monitor none \
    -machine virt -m 512M -smp 1 -no-reboot \
    -drive if=none,id=vd0,file=lfs-linx-disk.img,format=raw,snapshot=on \
    -device virtio-blk-device,drive=vd0 \
    -netdev user,id=n0 -device virtio-net-device,netdev=n0 \
    -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda2 rw init=/sbin/init' \
    -bios none
架构链路：
  main -> qemu_init -> qemu_create_machine(virt) -> linx_virt_init()
  -> disk_boot (无 -kernel) -> linx_load_elf_disk() 读 vd0 MBR p1 ELF
  -> FDT 生成 -> CPU reset -> TCG 执行 Linux -> virtio-blk/net/UART -> ext4 root
```

```text
其它四种目标在 QEMU 架构中的关键差异
├── x86_64：
│   ├── hw/i386/pc_q35.c + hw/i386/acpi-build.c + hw/i386/pc_sysfw.c
│   ├── Q35 MCH/ICH9/PCI/IOAPIC/HPET/8259/PIT/RTC/8250/SMBus/AHCI
│   └── PCI virtio-blk-pci/virtio-net-pci（现代 PCI 传输，非 virtio-mmio）
├── aarch64：
│   ├── hw/arm/virt.c + hw/intc/arm_gicv3.c + hw/arm/boot.c
│   ├── GICv3、ARM generic timer、PL011 UART、PCIe/virtio-pci、pflash/AAVMF
│   └── FDT + ACPI 双路径
├── riscv64：
│   ├── hw/riscv/virt.c + hw/intc/riscv_aplic.c/riscv_imsic.c + hw/riscv/boot.c
│   ├── OpenSBI 固件、CLINT/ACLINT timer、PLIC/APLIC、NS16550、PCIe/virtio-pci
│   └── FDT 为主，支持 ACPI
└── loongarch64：
    ├── hw/loongarch/virt.c + hw/intc/loongarch_ipi.c/extioi/pch_pic
    ├── EDK2 LoongArch64 pflash、UART(16550)、PCIe/virtio-pci、FDT/ACPI
    └── vmlinux.efi EFI stub 启动
```

## 11. 端到端调用链、源码索引与总结

### 11.1 典型端到端流程 1：Linx64 从 QEMU 启动到 guest 执行

```text
[QEMU 进程启动]
main(argc, argv)
└── qemu_init()
    ├── 解析 -machine virt/-m 512M/-drive vd0/-device virtio-blk-device/-netdev user...
    ├── qemu_init_subsystems():
    │   ├── module_call_init(QOM) -> 执行 target/linx、hw/linx、hw/virtio 等 type_init()
    │   ├── module_call_init(MIGRATION)
    │   ├── bdrv_init_with_whitelist() -> 注册 raw/file-posix/qcow2 等 BlockDriver
    │   └── runstate_init/monitor_init_globals/...
    ├── qemu_init_main_loop(): 创建主 AioContext + glib GSource + 时钟/定时器列表
    ├── qemu_create_machine(): current_machine = object_new("virt")
    ├── configure_accelerators(): 选择 tcg accel
    ├── qemu_init_board() -> machine_run_board_init()
    │   └── linx_virt_init(machine):
    │       ├── 校验 smp∈{1,4}；pe_count=1
    │       ├── memory_region_add_subregion(system_memory, 0, machine->ram)
    │       ├── 创建 LinxCPU（cpu_create(TYPE_LINX_CPU_LINX)）
    │       ├── linx_uart_init() -> MemoryRegion(0x10000000) + CharFrontend
    │       ├── 4 × virtio-mmio qdev_new/sysbus_realize/mmio_map/connect_irq(8..11)
    │       ├── disk_boot=true -> linx_load_elf_disk():
    │       │   ├── blk_by_name("vd0") -> blk_pread(MBR 512B)
    │       │   ├── 校验 55AA + p1 type + start_lba/sectors
    │       │   ├── blk_pread(p1, 64MiB) -> buf
    │       │   ├── linx_load_elf_buf() -> linx_validate_pto_isa_identity()
    │       │   └── linx_load_elf64_exec() -> PT_LOAD 拷贝、entry=0、image_end=0xcf5351
    │       ├── FDT 生成 -> fdt_size=0x6d6；fdt_addr=0x1ffcf910
    │       ├── 计算 tramp=0x1ffffff0 / sp=0x1ffefff0；写 exit trampoline
    │       ├── 设置 CPU boot_pc=0/boot_sp/boot_ra/boot_a0=0/boot_a1=fdt/boot_a2=0
    │       └── qemu_register_reset(linx_virt_reset, s)
    ├── qemu_create_cli_devices():
    │   ├── -device virtio-blk-device,drive=vd0 -> 挂到 virtio-mmio slot3
    │   └── -device virtio-net-device,netdev=n0 -> 挂到 virtio-mmio slot2
    └── qemu_machine_creation_done() -> phase MACHINE_READY
[QEMU reset & vCPU 启动]
cpu_reset -> linx_cpu_reset_hold() -> env->pc=0, acr=0, ecr...
qemu_init_vcpu(cpu) -> tcg accel create_vcpu_thread -> mttcg/rr thread
linx_virt_reset():
  env->pc=0; SP=0x1ffefff0; RA=0x1ffffff0; ZERO=0; A0=0; A1=0x1ffcf910; A2=0
vCPU 线程:
  mttcg_cpu_thread_fn -> bql_unlock -> tcg_cpu_exec(cpu) -> cpu_exec(cpu)
  ├── cpu_exec_loop:
  │   ├── tb_lookup(pc=0) miss -> tb_gen_code(0)
  │   │   ├── linx_translate_code -> translator_loop -> TCG IR
  │   │   └── tcg_gen_code -> 主机 x86_64 代码 -> TranslationBlock
  │   ├── cpu_loop_exec_tb -> 执行 host code（Linux _start）
  │   └── Linux 运行中：
  │       ├── head.S 建立页表/设置 MMBASE/MMCONFIG -> 高地址 start_kernel
  │       ├── 访问 UART (MMIO) -> TCG slow path -> linx_uart_read/write
  │       ├── timer：SSR_TIMER_TIMECMP -> QEMUTimer(QEMU_CLOCK_VIRTUAL)
  │       │   -> linx_timer_cb -> IPENDING bit4 -> cpu_interrupt(HARD)
  │       │   -> cpu_handle_interrupt -> linx_cpu_exec_interrupt
  │       │   -> linx_cpu_do_interrupt -> handle_exception -> linx_intc_irq
  │       ├── virtio-blk：MMIO 0x30001600 -> virtio_mmio_write -> virtio_queue_notify
  │       │   -> virtio_blk_handle_output -> BlockBackend -> BDS -> ext4 root
  │       ├── virtio-net：MMIO 0x30001400 -> virtio-net -> NetClientState -> user net
  │       └── systemd 启动 -> ttyS0 login -> poweroff:
  │           lisc_shutdown() -> ebreak imm=1 -> HELPER(linx_ebreak)
  │           -> qemu_system_shutdown_request -> main_loop_should_exit -> exit 0
```

### 11.2 典型端到端流程 2：guest 一条 MMIO 读（UART STATUS）

```text
guest Linux readl(0x10000004)
└── TCG 生成代码中的 guest load
    ├── 查 CPU TLB（CPUTLBEntry）
    │   ├── 若 TLB 命中且为 MMIO：命中条目标记慢路径 -> 调用 helper_ret_ld_mmu
    │   └── 若 TLB miss：tcg_ops->tlb_fill (linx_cpu_tlb_fill)
    │       └── linx_mmu_translate -> tlb_set_page（MMIO 区域为 IO 页）
    ├── helper_ret_ld_mmu(cpu, addr=0x10000004, ...)
    │   ├── 查 TLB/IO TLB -> 得到 MemoryRegionSection
    │   ├── 若 MMIO 且需要 IO：
    │   │   ├── io_prepare() 取 section/mr_offset
    │   │   ├── memory_region_dispatch_read(mr, offset, &val, size_memop, attrs)
    │   │   │   ├── memory_region_access_valid()（valid 1..4）
    │   │   │   ├── memory_region_dispatch_read1()
    │   │   │   └── access_with_adjusted_size -> linx_uart_read(addr=4,size=4)
    │   │   └── 返回 val = TX_READY | (RX_READY 若 rx 非空)
    │   └── 写回 guest 寄存器 a0（TCG 指令）
    └── 若访问大小/对齐不合法 -> io_failed / do_transaction_failed
```

### 11.3 典型端到端流程 3：virtio-blk 请求与块层 I/O

```text
guest 写 virtio-mmio QUEUE_NOTIFY（或 ioeventfd）
└── virtio_mmio_write(offset=0x50, value=queue_index)
    └── virtio_queue_notify(vdev, vq_idx)
        └── virtio_queue_notify_vq(vq) -> vq->handle_output(vq)
            └── virtio_blk_handle_output(vq)
                ├── virtqueue_pop(vq, sizeof(VirtIOBlockReq))
                │   └── 解析 desc/avail ring -> out_sg/in_sg
                ├── virtio_blk_handle_request()：
                │   ├── 读 virtio_blk_outhdr(type/sector)
                │   ├── 处理读/写/flush/get_id/...
                │   └── blk_aio_preadv/pwritev -> BlockBackend
                │       └── BlockBackend -> BDS graph (raw->file-posix)
                │           -> 协程 -> file-posix pread/pwrite (或 io_uring)
                ├── 完成后 virtqueue_push(vq, elem, len)
                ├── virtio_notify(vdev, vq) -> 触发 virtio_irq -> linx_virt_set_irq
                └── guest 收到中断，读 used ring，完成请求
```

### 11.4 源码位置索引（工作区 QEMU 树）

```text
主题                         文件/函数（关键）
──────────────────────────────────────────────────────────────────────────────────────────────
入口/初始化                  system/main.c: main(), qemu_default_main()
                             system/vl.c: qemu_init(), qemu_init_board(), qemu_create_machine()
子系统初始化                 system/runstate.c: qemu_init_subsystems(), qemu_main_loop(),
                             main_loop_should_exit(), qemu_cleanup()
主循环/Aio                   util/main-loop.c: qemu_init_main_loop(), main_loop_wait(), main_loop_should_exit
                             util/aio-posix.c: aio_poll(), aio_bh_poll(), aio_set_fd_handler()
线程/BQL                     system/cpus.c: qemu_init_vcpu(), bql_lock/unlock, pause_all_vcpus(),
                             cpu_thread_signal_created()
TCG vCPU 线程                accel/tcg/tcg-accel-ops-mttcg.c: mttcg_cpu_thread_fn(),
                             mttcg_start_vcpu_thread()
                             accel/tcg/tcg-accel-ops-rr.c: rr_cpu_thread_fn(), rr_start_vcpu_thread()
                             accel/tcg/tcg-accel-ops.c: tcg_accel_ops_init()
QOM                          qom/object.c: type_register_static(), type_initialize(),
                             object_new_with_type(), object_initialize_with_type()
                             include/qom/object.h: Object/ObjectClass/TypeInfo/TypeInfo宏
qdev                         hw/core/qdev.c: device_set_realized(), qdev_realize_and_unref()
                             include/hw/core/qdev.h: DeviceState/DeviceClass/BusState/
                             MachineInitPhase/phase_advance
Machine                      hw/core/machine.c: machine_run_board_init()
                             include/hw/core/boards.h: MachineClass/MachineState
SysBus/IRQ                   include/hw/core/sysbus.h: SysBusDevice/sysbus_*
                             hw/core/sysbus.c: sysbus_mmio_map(), sysbus_connect_irq()
                             include/hw/core/irq.h: IRQState/qemu_irq/qemu_set_irq()
Reset                        include/hw/core/resettable.h: ResettableClass/ResettableState
                             hw/core/reset.c: qemu_register_reset(), qemu_devices_reset()
Memory API                   include/system/memory.h: MemoryRegion/MemoryRegionOps/
                             MemoryRegionSection/AddressSpace/FlatView
                             system/memory.c: generate_memory_topology(),
                             memory_region_dispatch_read/write(), address_space_update_topology()
                             system/physmem.c: address_space_translate(), flatview_read/write_continue(),
                             address_space_read/write()
RAMBlock                     include/system/ramblock.h: RAMBlock/RamBlockAttributes
                             system/physmem.c: qemu_ram_alloc/ram_list/dirty
TLB                          include/exec/tlb-common.h: CPUTLBEntry/CPUTLBDescFast
                             include/hw/core/cpu.h: CPUTLBEntryFull/CPUState/CPUClass
                             accel/tcg/cputlb.c: tlb_fill_align(), tlb_set_page()
TCG 前端                     accel/tcg/translator.c: translator_loop()
                             target/linx/translate.c: linx_translate_code(), linx_tr_ops
TCG IR/后端                  include/tcg/tcg.h: TCGContext/TCGOp/TCGTemp/TCGOpcode
                             tcg/tcg.c: tcg_gen_code(), tcg_optimize(), tcg_reg_alloc_op()
                             tcg/region.c: tcg_region_init(), tcg_tb_alloc/lookup
                             tcg/<host>/tcg-target.c.inc: 主机代码生成
TranslationBlock             include/exec/translation-block.h: TranslationBlock/tb_tc
                             accel/tcg/translate-all.c: tb_gen_code(), setjmp_gen_code()
                             accel/tcg/cpu-exec.c: tb_lookup(), tb_add_jump(), cpu_exec(),
                             cpu_exec_loop(), cpu_handle_interrupt(), cpu_handle_exception()
                             accel/tcg/tb-maint.c: tb_flush*, tb_invalidate*
                             accel/tcg/tb-jmp-cache.h: CPUJumpCache
CPU 执行/异常                accel/tcg/cpu-exec.c: cpu_exec_setjmp(), cpu_loop_exec_tb()
                             target/linx/cpu.c: linx_cpu_tlb_fill(), linx_cpu_exec_interrupt(),
                             linx_cpu_do_interrupt(), linx_get_tb_cpu_state(),
                             linx_tcg_ops, linx_cpu_reset_hold()
                             target/linx/helper.c: HELPER(linx_ssr_*), linx_virtual_time_ns()
QEMU 设备/固件              hw/core/loader.c + include/hw/core/loader.h（通用 ELF/ROM loader）
                             system/device_tree.c + include/system/device_tree.h（FDT）
                             hw/linx/virt.c: LinxVirtMachineState/linx_virt_init/reset/FDT/loader
                             hw/virtio/virtio.c: virtio 核心（队列/特性/状态/通知）
                             hw/virtio/virtio-mmio.c: virtio-mmio 传输
                             include/hw/virtio/virtio.h: VirtIODevice/VirtQueue/VirtQueueElement
                             include/hw/virtio/virtio-mmio.h: VirtIOMMIOProxy/VirtIOMMIOQueue
Block 层                     block/block-backend.c: BlockBackend/BlockBackendPublic
                             include/block/block_int-common.h: BlockDriverState/BdrvChild/BlockDriver
                             block/io.c: bdrv_co_preadv/writev, bdrv_driver_preadv/pwritev
                             block/raw-format.c / file-posix.c / qcow2.c
Chardev                      include/chardev/char.h: Chardev/ChardevClass
                             include/chardev/char-fe.h: CharFrontend/qemu_chr_fe_*
                             chardev/char.c / char-fe.c
Net                          include/net/net.h: NetClientState/NetClientInfo/NICState
                             net/net.c / net/slirp.c
QAPI/Monitor                 qapi/*.json -> build/.../qapi/qapi-types-*.h
                             qobject/: QObject/QDict/QList
                             monitor/monitor.c, monitor/qmp.c, qapi/qmp-dispatch.c
Migration                    migration/migration.c, migration/qemu-file.c,
                             include/migration/vmstate.h, migration/vmstate.c
GDB                          gdbstub/system.c: gdbserver_start()
                             gdbstub/gdbstub.c
                             target/linx/gdbstub.c, gdb-xml/linx-core.xml
Trace/Log                    trace/control.c, trace/backend-*.c
                             include/qemu/log.h: CPU_LOG_*/qemu_log_mask()
                             hw/linx/trace-events, target/linx/trace-events
Plugins/Replay               plugins/, accel/tcg/plugin-gen.c, replay/
构建                         configure, meson.build, configs/targets/linx64-softmmu.mak,
                             configs/targets/linx64-linux-user.mak, target/linx/meson.build,
                             hw/linx/meson.build, hw/linx/Kconfig
Linx 文档                    docs/linxisa/{README.md,qemu-usage.md,bringup-plan.md}
```

### 11.5 总结：QEMU 架构的核心骨架

```text
QEMU 系统模拟器的核心可以概括为 8 条主线：
1) 配置与对象：QemuOpts/QDict -> QOM 类型/属性 -> qdev DeviceState/BusState
   -> MachineClass/MachineState；所有硬件/后端最终都是 QOM 对象。
2) 机器初始化：qemu_init() 按 PHASE_NO_MACHINE -> MACHINE_CREATED ->
   ACCEL_CREATED -> LATE_BACKENDS_CREATED -> MACHINE_INITIALIZED -> MACHINE_READY
   推进；machine_class->init() 创建 RAM/CPU/设备/固件装载。
3) 事件循环与并发：主线程跑 main_loop_wait()/AioContext（fd/BH/timer/QMP）；
   vCPU 线程在 MTTCG/RR/icount 策略下执行 TCG；BQL 保护设备/全局状态，
   RCU 保护地址空间/Cpu 列表等读多写少结构。
4) 内存：MemoryRegion 树 -> FlatView/FlatRange -> AddressSpaceDispatch；
   CPU 快路径走 CPUTLBEntry；慢路径走 address_space_* -> memory_region_dispatch
   -> MemoryRegionOps；DMA/IOMMU 复用 AddressSpace 抽象。
5) TCG：target/linx/translate.c 把 guest 指令翻译为 TCGOp IR；tcg_gen_code
   经过优化/寄存器分配/主机后端生成 x86_64 等主机代码，放入 TranslationBlock；
   cpu_exec_loop 查 TB/链化/执行，异常/中断通过 longjmp + cpu_handle_* 处理。
6) 设备：SysBus/PCI/virtio-bus 等 qbus；qemu_irq 连接中断；MemoryRegion 映射
   MMIO/PIO；设备通过 VMState 保存状态、通过 Resettable 复位。
7) 块/字符/网络：BlockBackend -> BdrvChild -> BDS 图 -> BlockDriver（raw/qcow2/
   file-posix），协程/AioContext/线程池驱动；Chardev 前后端 + CharFrontend；
   NetClientState 连接 NIC 与 netdev（user/tap/socket）。
8) 外围：QAPI/QMP/HMP 控制面，Migration/VMState 状态迁移，GDB stub 调试，
   trace/qemu_log 可观测性，plugin/replay/安全沙箱，configure+meson 目标矩阵。

在 Linx64 LFS 场景中，上述骨架的实例化是：
  MachineClass("virt") + LinxCPU(tcg_ops) + LinxUART + 4×virtio-mmio +
  QEMU C 代码 MBR 磁盘引导 ROM + FDT + LEGACY 5-level MMU + SSR INTC/timer，
  全部通过 QEMU 标准 QOM/qdev/MemoryRegion/BlockBackend/NetClientState/Chardev
  接口与通用架构衔接。
```






