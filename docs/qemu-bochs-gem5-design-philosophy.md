<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU / Bochs / gem5 架构设计哲学对比分析

> 版本：V1.1.0（2026-12-26）
> 对比对象：
> - **QEMU**：工作区源码树 `src/targets/linx64/qemu-linx/`（`VERSION=10.2.50`），五目标 LFS 实际使用的系统/用户态模拟器
> - **Bochs**：可移植 x86 PC 参考模拟器（本文参考 Bochs 官方 README/CHANGES/文档与当前 3.1 发布说明；工作区未保留其源码）
> - **gem5**：模块化计算机体系结构研究模拟平台（本文参考 gem5 官方 README/About/文档；工作区未保留其源码）
>
> 分析立场：
> - 不做“谁更强/谁更快”的单一排名，而是分析三者对“机器、时间、精度、可观测性、可扩展性、生态”的不同回答，以及这些回答如何塑造各自的架构。
> - 把“设计哲学”落到具体的执行模型、模块边界、配置方式、调试/统计接口和代价上。
> - 对工作区可验证的 QEMU 事实，给出源码路径/版本/产物证据；对 Bochs/gem5，明确标注其依据是官方公开文档与公开源码结构，不冒充工作区已验证源码。
>
> 证据说明：
> - QEMU：`src/targets/linx64/qemu-linx/`（10.2.50）、`docs/qemu-architecture.md`、`docs/qemu-linx64-*`、`docs/qemu-x86_64-*`、`docs/qemu-*-device-programmable-structures.md`、`build/targets/linx64/host/` 实际构建产物。
> - Bochs：官方站点/README/CHANGES（当前 3.1，2026-08）、官方用户手册/开发文档、GitHub `bochs-emu/Bochs` 源码树公开结构。
> - gem5：官方站点 About/Documentation、GitHub `gem5/gem5` README/源码树、gem5 官方学习文档（SimObject/EventQueue/CPU models/Ruby/SLICC）。
> - 工作区中与 Bochs 直接相关的“影子”：QEMU `include/hw/display/bochs-vbe.h`、`hw/display/vga.c`、`hw/display/bochs-display.c`、`block/bochs.c`、`include/hw/acpi/aml-build.h`（`ACPI_BUILD_APPNAME6="BOCHS "`、`ACPI_BUILD_APPNAME8="BXPC    "`）。

---

## 0. 一页速览：三种“机器”的哲学坐标

### 0.1 一句话结论

```text
QEMU、Bochs、gem5 都在“用软件表示一台机器”，但它们对“机器”的定义不同：
├── QEMU：机器是“可高速运行真实软件的兼容契约”——ISA/设备/固件/总线/迁移接口
│         足够真实，目标是生产级虚拟化与全系统模拟；速度、覆盖、兼容优先，
│         精度服务于“能跑对”，而不是周期精确。
├── Bochs：机器是“可控、可观测、可移植的 x86 PC 参考实现”——坚持纯解释执行、
│          自定义 BIOS、完整 PC 设备与内置调试器/插桩，目标是准确、确定、
│          可步进、可研究；速度是主动牺牲的代价。
└── gem5：机器是“可配置、可测量的离散事件模型”——CPU 流水线、缓存一致性、
          DRAM、互连、功耗域都是 SimObject 图上的可替换组件；目标不是运行
          真实系统本身，而是理解/评估体系结构设计；保真度与可配置性优先，
          仿真速度与学习成本是代价。
```

### 0.2 三者定位对照表

```text
维度             QEMU                              Bochs                             gem5
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
一句话定位       生产级全系统模拟器/虚拟化器       可移植 x86 PC 参考模拟器          模块化计算机体系结构研究模拟平台
第一性原则       速度 + 覆盖 + 兼容 + 可迁移       准确 + 确定 + 可观测 + 可移植      可配置 + 微架构保真 + 统计 + 可扩展
核心问题         如何快速运行真实 OS/软件/多架构   如何忠实、可控地模拟 x86 PC        如何建模、测量、探索微架构设计空间
执行模型         TCG 动态二进制翻译 + KVM 等加速     C++ 解释器 + 解码缓存 + 软浮点      离散事件仿真 + CPU/内存模型
                 器 + linux-user 用户态模拟                                           （不是二进制翻译器）
时间模型         墙钟/虚拟时钟/icount/replay/MTTCG  指令驱动虚拟时间 + slowdown        Tick/Event/ClockDomain 虚拟时间
抽象层次         ISA + 系统/设备功能级              x86 架构 + PC 设备功能级           微架构级（流水线/缓存/一致性/DRAM/功耗）
                 （不以周期精确微架构为目标）        （不以微架构/周期精确为目标）        （多种 CPU 模型可调精度）
多架构           多 guest + 多 host 架构            仅 x86 guest，多 host 平台         多 ISA，host 平台以 64-bit Linux 等为主
模块化哲学       QOM 对象模型 + qdev + QAPI +        C++ 类/静态库 + 插件 + 插桩回调    SimObject + Python 配置 + EventQueue
                 MemoryRegion + TCG 插件             + 内置调试器                       + Port + SLICC 协议 DSL
配置方式         CLI/QemuOpts + QMP/QOM 属性         .bochsrc 文本 + configure 选项     Python 配置脚本（编程式设计空间）
调试/观测        gdbstub/QMP/trace/plugin/replay     内置/图形调试器 + GDB stub +        stats.txt/config.ini/--debug-flags
                                                      instrument 回调                    /Dprintf/trace/probe
典型场景         虚拟化、LFS/OS 开发、多架构 CI、     OS/bootloader 开发、旧软件、       体系结构研究、缓存一致性、流水线/
                 设备模拟、迁移、用户态跨架构运行     逆向工程、教学、x86 指令级验证     DRAM/功耗、设计空间探索、论文
主要代价         设备模型/TCG/迁移/并发复杂，        慢、单 ISA、无微架构/性能模型、     慢、学习曲线陡、模型验证难、
                 非周期精确、默认非确定性            设备/指令集维护量大                非生产虚拟化、设备/ISA 完整性有限
许可证           GPLv2（部分组件宽松许可）          LGPL                              BSD-3-Clause
```

### 0.3 设计哲学光谱

```text
                         “运行真实系统” ←──────────────────────────────→ “理解/建模系统”
速度/覆盖/兼容 ───────────────────────────────────────────────────────────── 精度/可配置/统计

  QEMU                                      Bochs                         gem5
  ├─ 虚拟化优先                             ├─ 参考实现优先               ├─ 研究框架优先
  ├─ TCG JIT + KVM                          ├─ 纯解释执行                 ├─ 离散事件 + SimObject
  ├─ 多架构/多机器/多设备                    ├─ 单 ISA（x86）全 PC 模型     ├─ 多 ISA + 多 CPU/内存模型
  ├─ 生产可用/可迁移                        ├─ 可控/可调试/可插桩          ├─ 可配置/可观测/可扩展
  └─ 精度服务于“能跑对”                     └─ 准确性服务于“看得清”        └─ 保真度服务于“测得准”

              抽象层次/时间模型对照（从“功能执行”到“微架构建模”）
Bochs（x86 架构解释执行） ── QEMU（ISA+系统功能模拟/硬件加速） ── gem5（微架构/时序/一致性/DRAM 模型）
      ↑ 单 ISA、确定性、慢                    ↑ 多 ISA、快、生产导向                 ↑ 多模型、慢、研究导向
```

### 0.4 五个反直觉结论

```text
1) Bochs 和 QEMU 都“模拟 x86”，但不是同一种东西
   Bochs 官方明确：“Bochs is an emulator - not virtualization software”，
   强调跨 host 可移植、必须解释每条指令、换取受控/准确执行；
   QEMU 同时是 emulator 与 virtualizer：TCG 解释/翻译执行，KVM/HVF/Xen 等
   可让 guest 直接在硬件上运行，QEMU 退化为设备模型/VMM 控制面。

2) gem5 不是“更慢的 QEMU”
   QEMU 的核心是“把 guest 指令翻译成 host 代码并执行”（TCG），或用 KVM 直接跑；
   gem5 的核心是“用离散事件模拟一台机器的组件时序”：CPU 是流水线模型，
   缓存/一致性/DRAM/互连都是被建模对象；它通常不把 guest 代码 JIT 成 host 代码，
   而是解释 ISA 语义并推进模型时钟/事件。两者回答的问题不同。

3) QEMU 的兼容性版图里，有 Bochs 留下的“历史地层”
   工作区 QEMU 源码中：
   - include/hw/display/bochs-vbe.h：Bochs VBE（VESA BIOS Extension）接口；
   - hw/display/vga.c / bochs-display.c / vga-pci.c：实现 Bochs VBE；
   - block/bochs.c：支持 Bochs 磁盘镜像格式；
   - include/hw/acpi/aml-build.h：ACPI OEM 标识 "BOCHS "/"BXPC    "。
   这说明“参考实现的接口”会沉淀为生态兼容标准：Bochs 定义了 x86 PC 的
   一些事实接口，QEMU 为了让真实 guest 驱动/固件工作而兼容它们。

4) Bochs 的“慢”是设计选择，不是没做好
   纯 C++ 解释执行 + 指令解码缓存 + 完整 PC 模型 + 内置调试器/插桩，
   换来跨 host 可移植、行为可控、可确定性调试、易于观察每条指令/设备状态；
   如果换成 JIT/硬件虚拟化，就失去了它最核心的价值（受控/可观测/可移植）。

5) gem5 的“多 CPU 模型”是抽象层次光谱，不是重复实现
   AtomicSimpleCPU（原子访存，最快，热身/功能）→ TimingSimpleCPU（时序访存，
   单发射）→ MinorCPU（顺序流水线）→ O3CPU（乱序超标量详细流水线）→
   TraceCPU（回放弹性 trace，快速探索内存系统）→ KVM（host 虚拟化快进）。
   同一 ISA/系统可以按研究问题选择不同保真度：这是“精度-速度”可调旋钮。
```

---

## 1. 分析框架：如何比较三种“用软件表示机器”的系统

### 1.1 六个分析维度

```text
1) 目标与第一性原则
   - 它要解决什么问题：运行真实软件？精确控制执行？研究微架构设计空间？
   - 谁为“正确”负责：能启动 OS？指令语义一致？性能统计可信？
   - 成功标准是什么：兼容性/速度/可调试性/论文可复现/设计空间探索？

2) 时间与执行模型
   - 时间是墙钟时间、虚拟时钟、指令计数，还是离散事件 Tick？
   - 执行方式是解释、动态二进制翻译（JIT）、硬件虚拟化，还是组件级建模？
   - 多核/多线程如何推进：真实并行 vCPU？单线程轮转？事件队列？

3) 抽象层次与保真度
   - 只模拟 ISA 语义？还是模拟 PC 设备/BIOS？还是模拟流水线/缓存/DRAM/功耗？
   - “准确”指架构状态准确、设备行为准确，还是周期/时序统计准确？
   - 哪些东西被有意抽象掉（cache 时序、TLB、微架构、设备延迟）？

4) 模块边界与扩展方式
   - 组件如何组合：运行时对象模型？C++ 类/静态库？Python 配置 + SimObject 图？
   - 新设备/新 ISA/新 CPU 模型/新一致性协议如何加入？
   - 扩展是编译期、配置期还是运行期？内部 API 是否稳定？

5) 配置、控制与可观测性
   - 如何描述一台机器：CLI/QMP/QOM？.bochsrc？Python 脚本？
   - 如何控制运行：启动/停止/复位/迁移/快照/断点/单步？
   - 如何观测：gdbstub/trace/plugin/内置调试器/插桩/stats/debug flags？

6) 生态、兼容与治理
   - 兼容谁的生态：真实 OS/驱动/固件/虚拟机管理平台？旧 x86 软件？研究论文/工具链？
   - 许可证/社区/发布节奏如何影响架构？
   - 失败模式与代价：性能、精度、维护量、安全面、可复现性。
```

### 1.2 四个概念区分：Emulator / Virtualizer / Simulator / Model

```text
概念             核心含义                                        典型代表
────────────────────────────────────────────────────────────────────────────────────────────
Emulator         用软件在 host 上复现 guest ISA/系统行为；         Bochs（x86 PC）、
                 不要求 host 与 guest 同架构；通常需要解释/翻译      QEMU TCG（全系统/用户态）
                 每条 guest 指令；关注“行为等价”
Virtualizer      利用硬件虚拟化扩展让 guest 代码直接在 CPU 上运行，  QEMU + KVM/Xen/HVF、
                 软件主要提供设备模型/调度/隔离/迁移；关注“近原生     VMware/KVM 等
                 速度 + 隔离 + 兼容”
Simulator        用软件模型表示机器/微架构组件，按事件/时钟推进，     gem5（全系统/SE、
                 关注“时序/性能/功耗/设计空间”；不要求能作为生产     体系结构研究）
                 虚拟化平台运行真实负载
Model            对某个组件的抽象表示（参数、时序、状态机、端口）；    gem5 SimObject、QEMU
                 是 simulator 的组成单元；模型保真度由研究问题决定   MemoryRegion/DeviceState
```

```text
重要区分
├── QEMU 不是“纯 emulator”：它是“emulator + virtualizer 的统一框架”：
│     TCG 模式下是 emulator；KVM/Xen/HVF 模式下是 virtualizer（guest 直接在
│     硬件执行，QEMU 负责设备/控制/迁移）。
├── Bochs 明确把自己定位为 emulator，而不是 virtualization software：
│     它不依赖 host 硬件虚拟化，强调跨 host 架构的可移植性与受控执行。
├── gem5 是 simulator/platform：它建模 CPU/缓存/内存/互连，不是为了以最快
│     速度运行真实软件；它的 KVM CPU 只是“快进/功能预热”的辅助模式，不改变
│     其“研究模拟器”的定位。
└── “精度”不是一个维度：
      - 架构精度：寄存器/内存/异常/设备行为是否正确；
      - 时序精度：指令/访存/总线/DRAM 延迟是否接近真实；
      - 统计精度：性能计数器/缓存命中率/带宽等统计是否可信；
      - 三者目标不同，导致三者架构完全不同。
```

### 1.3 证据与版本基线

```text
对象      版本/基线                         工作区/公开证据
──────────────────────────────────────────────────────────────────────────────────────────────────────
QEMU      10.2.50（工作区源码树）           src/targets/linx64/qemu-linx/（VERSION=10.2.50）
          qemu-system-linx64 45,059,056 B   build/targets/linx64/host/qemu-system-gtk/
          qemu-linx64 26,341,672 B          build/targets/linx64/host/qemu-static/
          docs/qemu-architecture.md         QEMU 架构源码分析（3444 行，含 LinxISA 目标）
Bochs     3.1（官方当前，2026-08）          bochs.sourceforge.io / github.com/bochs-emu/Bochs
          README/CHANGES/用户手册           “portable IA-32 (x86) PC emulator written in C++”
          （工作区未保留源码）              “Bochs is an emulator - not virtualization software”
gem5      官方 stable/最新文档               gem5.org / github.com/gem5/gem5
          （工作区未保留源码）              “modular platform for computer-system architecture research”
          M5 + GEMS 2011 年合并              BSD-3-Clause；多 ISA/CPU/内存模型
```

---

## 2. 历史原点与设计约束

### 2.1 QEMU：从动态二进制翻译到生产级虚拟化平台

```text
QEMU 的历史路径（抽象）
├── 2000 年代初由 Fabrice Bellard 发起，最初以“动态二进制翻译”实现跨架构
│   系统/用户态模拟：把 guest 基本块翻译成 host 代码执行；
├── 早期就同时支持：
│   ├── system emulation（softmmu）：完整机器 + 设备 + 固件；
│   └── user-mode emulation（linux-user）：只翻译 guest 指令 + syscall；
├── 随着 Linux/KVM 兴起，QEMU 与 KVM 结合成为“虚拟化 VMM + 设备模型”；
│   此后又支持 Xen/HVF/MSHV 等加速器，形成“多加速器框架”；
├── 为管理复杂设备/机器，逐步引入：
│   ├── QOM（QEMU Object Model）统一对象/属性/接口；
│   ├── qdev（DeviceState/BusState/realize）统一设备生命周期与总线；
│   ├── QAPI/QMP（JSON schema 生成 C 代码）统一控制面；
│   ├── MemoryRegion/AddressSpace/FlatView 统一内存/MMIO/PIO/DMA 地址空间；
│   ├── Migration/VMState 统一状态保存/迁移；
│   ├── gdbstub/trace/plugin/replay/security 等运行时能力；
│   └── configure + meson/ninja 的目标矩阵（多 guest/多 host 构建）；
└── 当前（工作区 10.2.50）：既可作为生产虚拟化 VMM（KVM 等），也可作为
    多架构全系统/用户态模拟器（TCG），覆盖五目标 LFS 的 x86_64/aarch64/
    riscv64/loongarch64/linx64 运行需求。

设计约束
├── 性能：必须足够快，能运行完整 Linux/systemd/桌面/服务器负载；
├── 兼容：必须兼容真实固件（UEFI/ACPI/FDT/OpenSBI）、驱动、virtio、块/网络；
├── 可迁移：VM 状态要能保存/恢复/热迁移（设备状态模型必须稳定/可序列化）；
├── 安全：设备模拟/网络/块/控制面暴露给不可信 guest/管理端，需沙箱/权限分离；
└── 多架构：同一源码树支持多 guest ISA、多 host 架构、多机器类型。
```

### 2.2 Bochs：可移植 x86 PC 参考模拟器

```text
Bochs 的历史路径（抽象）
├── 1990 年代由 Kevin Lawton 发起，目标是“在任意平台上完整模拟一台 x86 PC”；
├── 与“虚拟化”路线不同，Bochs 选择纯软件解释执行：不依赖 host 的
│   VT-x/AMD-V，也不要求 host 与 guest 同架构；
├── 随 x86 演进持续扩展 CPU 模型：
│   386/486/Pentium/Pentium Pro/x86-64、MMX/SSE/AVX/AVX-512/AVX10、
│   VMX/SVM、APIC/IOAPIC/HPET、SMP、CET、SHA 等；
├── 完整 PC 平台：自定义 BIOS/VGA BIOS、i440FX/PCI、ISA/PCI 设备、
│   VGA/VBE、串口/并口/键盘/鼠标/软驱/硬盘/CD-ROM、NE2000/e1000、USB、
│   SB16/ES1370、ACPI/HPET 等；
├── 调试与观测从一开始就是核心卖点：
│   内置命令行调试器、图形调试器、反汇编器、断点/观察点、寄存器/内存/
│   设备状态查看、参数树（param tree）、GDB stub、instrument 回调、插件；
├── 版本演进（官方 CHANGES）：
│   ├── 2.x：大量设备/CPU 扩展、插件化、instrumentation、SMP；
│   ├── 3.0（2025-02）：所有发布二进制默认包含调试器；集成 softfloat3e
│   │   替代旧 softfloat2a；新增 AVX512_FP16/AVX10/MWAIT 等；
│   └── 3.1（2026-08）：继续 CPU 正确性修复/新指令/设备/调试增强；
└── 定位：emulator（不是 virtualizer）；受控、准确、可移植、可调试，
    以速度为代价；适用于 OS/bootloader 开发、旧软件、逆向、教学、x86 验证。

设计约束
├── 可移植性：host 可以是 x86/ARM/MIPS/...，不能依赖 host 虚拟化或同架构；
├── 受控/确定性：每条 guest 指令由 Bochs 自己解码/执行，行为可观察、可步进；
├── 架构覆盖：x86 历史包袱极重（实模式/保护模式/长模式/分段/分页/异常/
│   特权/虚拟化扩展），必须逐条正确实现；
├── 可调试/可插桩：调试器/插桩必须能深入到指令、寄存器、内存、设备状态；
└── 平台完整：不能只模拟 CPU，还要模拟 BIOS/芯片组/设备，才能启动真实 OS。
```

### 2.3 gem5：M5 + GEMS 的学术模拟框架

```text
gem5 的历史路径（抽象）
├── 前身：
│   ├── M5（University of Michigan）：事件驱动、面向对象、Python 配置、
│   │   classic 缓存、SimpleCPU/O3CPU 等；
│   └── GEMS（University of Wisconsin）：Ruby 详细缓存一致性/互连、
│       SLICC 协议 DSL、Garnet 网络、全系统模拟；
├── 2011 年 M5 与 GEMS 合并为 gem5：把“事件驱动模拟框架 + 详细内存系统”
│   合到一个平台；因此 gem5 里同时存在 classic 与 Ruby 两套内存系统；
├── 目标：为计算机体系结构研究提供“可配置、可扩展、可观测”的模拟平台，
│   覆盖系统级架构 + 处理器微架构 + 缓存一致性 + DRAM + 功耗/能量；
├── 支持多 ISA（Alpha/ARM/SPARC/MIPS/POWER/RISC-V/x86，具体以 build_opts
│   与版本为准）、多种 CPU 模型、SE/FS 两种模式；
├── 生态：学术界/工业界研究使用（官方称被 2900+ 论文引用），BSD-3-Clause；
└── 当前：SCons 构建、Python 配置 + C++ 仿真内核、gem5 stdlib 组件化配置、
    KVM 快进、SystemC 协同仿真、GPU 计算模型等扩展方向。

设计约束
├── 可配置/可扩展：研究者要能替换 CPU/缓存/一致性协议/DRAM/互连；
├── 微架构保真：流水线、分支预测、乱序执行、cache/coherence、DRAM 时序；
├── 可观测：性能统计（stats）、调试标志（debug flags）、trace、probe；
├── 多 ISA/多模式：ISA 语义与 CPU 模型解耦；SE 模式快速跑用户程序，
│   FS 模式启动完整系统；
├── 研究可复现：配置脚本 + stats + 版本化模型，便于论文/实验复现；
└── 代价：仿真速度慢、学习曲线陡、模型验证困难、设备/固件生态不如 QEMU。
```

### 2.4 三条路径的分岔

```text
同一问题“用软件表示一台机器”，三种历史选择导致三种架构：

QEMU：先解决“跨架构快速执行”，再扩展为“生产虚拟化/多机器/多设备平台”
  → 核心是 TCG 翻译 + 加速器框架 + QOM/qdev/MemoryRegion + QAPI/迁移；
  → 机器是“可运行真实软件的兼容契约”，速度/覆盖/可迁移是硬约束。

Bochs：先解决“x86 PC 的完整、可控、可移植模拟”，再强化调试/插桩/设备
  → 核心是 C++ 解释器 + PC 平台模型 + BIOS + 调试器/instrument；
  → 机器是“可观察、可步进的参考 PC”，准确/受控/可移植是硬约束。

gem5：先解决“体系结构研究需要可配置的微架构/内存模型”，合并 M5+GEMS
  → 核心是 SimObject/EventQueue/Python 配置 + CPU/内存/一致性模型；
  → 机器是“可参数化、可测量的模型”，保真/可配置/统计是硬约束。
```

---

## 3. 总体架构对照

### 3.1 QEMU 架构图（工作区 10.2.50 源码）

```text
QEMU 运行时分层（以 qemu-system-linx64 为例）
┌──────────────────────────────────────────────────────────────────────────────┐
│ 0. 命令行/配置层                                                             │
│    argv → qemu_init() → QemuOpts/QDict/keyval 解析                           │
│    -machine/-cpu/-m/-smp/-accel/-drive/-device/-netdev/-chardev/-serial/     │
│    -display/-kernel/-initrd/-dtb/-bios/-monitor/-trace/-s/-S/-sandbox...      │
├──────────────────────────────────────────────────────────────────────────────┤
│ 1. 全局子系统/QOM 对象层                                                     │
│    module_call_init(QOM/MIGRATION) → TypeInfo/TypeImpl/ObjectClass/Object    │
│    属性系统 DEFINE_PROP_* / OBJECT_CHECK / OBJECT_DECLARE_TYPE                │
│    QOM 类型：Machine/CPU/Device/Bus/Chardev/BlockBackend/NetClient...         │
├──────────────────────────────────────────────────────────────────────────────┤
│ 2. Machine/qdev 设备层                                                       │
│    MachineClass/MachineState → machine_run_board_init() → machine->init()     │
│    DeviceState/DeviceClass/BusState → realize/unrealize、GPIO、qemu_irq       │
│    SysBus/PCI/virtio-bus/ISA/SCSI 等 qbus；MemoryRegion 映射 MMIO/PIO        │
│    Resettable 复位；VMState 状态保存/迁移                                     │
├──────────────────────────────────────────────────────────────────────────────┤
│ 3. 内存子系统层                                                              │
│    MemoryRegion 树 → AddressSpace → FlatView/FlatRange → Dispatch             │
│    CPU 快路径：CPUTLBEntry（softmmu TLB）                                     │
│    MMIO 慢路径：address_space_translate → memory_region_dispatch → Ops       │
│    RAMBlock/物理内存/Dirty Tracking/IOMMU/DMA AddressSpace                    │
├──────────────────────────────────────────────────────────────────────────────┤
│ 4. CPU/加速器/执行层                                                         │
│    AccelClass/AccelOpsClass：TCG/KVM/Xen/HVF/MSHV/qtest                      │
│    TCG：translator_loop（target/<arch>/translate.c）→ TCG IR → tcg_gen_code  │
│         → TranslationBlock（TB）→ cpu_exec_loop/TB 链/jmp cache/中断异常     │
│    KVM：guest 直接在 host CPU 执行，QEMU 负责设备/控制/迁移                   │
│    线程/时钟：vCPU 线程、MTTCG/RR/icount、BQL/RCU、AioContext/BH/QEMUTimer   │
├──────────────────────────────────────────────────────────────────────────────┤
│ 5. 设备/后端层                                                               │
│    hw/：CPU/中断/定时器/PCI/USB/SCSI/virtio/显示/串口/网卡/块...              │
│    block/：BlockBackend → BdrvChild → BDS 图 → BlockDriver（raw/qcow2/...）  │
│    chardev/：CharFrontend ↔ Chardev（stdio/socket/...）                       │
│    net/：NetClientState ↔ netdev（user/slirp/tap/socket）                    │
│    hw/virtio：VirtIODevice/VirtQueue/virtio-mmio/vhost                       │
├──────────────────────────────────────────────────────────────────────────────┤
│ 6. 控制/可观测/运行时服务                                                    │
│    QAPI/QMP/HMP Monitor；Migration/VMState；gdbstub；trace；TCG plugin；     │
│    record/replay；seccomp 沙箱；qtest；dump-guest-memory；...                 │
├──────────────────────────────────────────────────────────────────────────────┤
│ 7. 主机 OS/后端                                                              │
│    Linux 线程/事件循环/文件 IO/io_uring/线程池/协程；网络/显示/音频/串口；    │
│    多 host 架构（x86_64/aarch64/riscv64/loongarch64/...）                     │
└──────────────────────────────────────────────────────────────────────────────┘
```

```text
QEMU 的两类执行模式
├── system emulation（softmmu）：qemu-system-<target>
│     CPU + RAM + 中断/定时器 + 总线/设备 + 固件（BIOS/UEFI/FDT/ACPI/ROM）
│     + 块/网络/字符后端；可运行完整 OS（本工作区 LFS 五目标 L4）
└── user-mode emulation（linux-user/bsd-user）：qemu-<target>
      只模拟 guest CPU 指令 + syscall 翻译；ELF loader、信号/线程映射；
      不模拟机器设备/MMU 页表硬件（由 host kernel 负责）；用于跨架构运行用户程序
```

### 3.2 Bochs 架构图（官方公开源码结构）

```text
Bochs 运行时分层
┌──────────────────────────────────────────────────────────────────────────────┐
│ 0. 配置/入口层                                                               │
│    .bochsrc / 命令行参数 → config.cc 解析 → bx_options / 设备/CPU 参数        │
│    configure 构建选项（--enable-cpu-level、--enable-x86-64、--enable-smp、   │
│    --enable-vmx、--enable-svm、--enable-debugger、--enable-instrumentation、 │
│    --enable-plugins、GUI 后端...）                                            │
├──────────────────────────────────────────────────────────────────────────────┤
│ 1. PC 平台/主板层                                                            │
│    main.cc → bx_init_main / pc_system.cc（PC 系统模型、内存/设备初始化）      │
│    bx_devices_c（设备注册/IO 端口/MMIO 分发/IRQ/DMA）                         │
│    BIOS/VGA BIOS 镜像（bios/）                                                │
├──────────────────────────────────────────────────────────────────────────────┤
│ 2. CPU 执行层（cpu/）                                                        │
│    bx_cpu_c / BX_CPU_C（SMP 时多 CPU 对象）                                   │
│    ├── decoder/：x86 指令解码为内部指令表示                                   │
│    ├── icache.cc：解码指令缓存                                               │
│    ├── 指令族实现：arith8/16/32/64、bit、data_xfer、ctrl_xfer、logical、      │
│    │   mult、shift、flag_ctrl、load、paging、protect_ctrl、segment_ctrl、     │
│    │   fpu、mmx、avx、3dnow、aes、sha、cet、vmx、svm...                      │
│    ├── lazy_flags.h：延迟标志计算                                            │
│    ├── cpu/fpu + cpu/softfloat3e：软件浮点                                   │
│    ├── cpu/cpudb：CPU 型号/CPUID/MSR 配置数据库                              │
│    └── apic.cc/ioapic：中断控制器                                            │
├──────────────────────────────────────────────────────────────────────────────┤
│ 3. 内存/设备层                                                               │
│    memory/：物理内存、分页/TLB、MMIO/PIO 分发、ROM/BIOS 区域                  │
│    iodev/：VGA/VBE、Cirrus、键盘/鼠标、PIC/PIT/RTC/HPET、串口/并口、软驱、   │
│            硬盘镜像、PCI/芯片组、ACPI、USB、网络（NE2000/e1000）、声卡...     │
│    设备可按插件加载（plugin.cc / plugin_ctrl）                                │
├──────────────────────────────────────────────────────────────────────────────┤
│ 4. GUI/宿主适配层                                                            │
│    gui/：X11、SDL2、wxWidgets、Win32、term、nogui、rfb/VNC 等；              │
│    siminterface/keymap/textconfig：显示/输入/配置交互                         │
├──────────────────────────────────────────────────────────────────────────────┤
│ 5. 调试/观测/扩展层                                                          │
│    bx_debug/：内置命令行调试器、图形调试器、反汇编、断点/观察点、            │
│                寄存器/内存/设备/参数树查看、符号表；                          │
│    bxdisasm.cc / disasm：x86 反汇编；gdbstub.cc：GDB 远程调试；              │
│    instrument/：插桩回调（指令/事件/设备访问）；                             │
│    plugin.cc / extplugin.h：外部插件；save/restore 状态保存/恢复             │
└──────────────────────────────────────────────────────────────────────────────┘
```

```text
Bochs 的关键特征（与官方文档一致）
├── 纯 C++ 实现、跨平台（Linux/Windows/macOS/BSD/...，甚至非 x86 host）；
├── 解释执行 x86 指令（不是 JIT，不依赖 host VT-x/AMD-V）；
├── 自定义 BIOS + VGA BIOS + 完整 PC 设备模型；
├── CPU 型号可配置（CPUDB/CPU level/CPUID/MSR/指令扩展）；
├── 调试器/插桩/插件是“一等公民”（3.0 起发布二进制默认带调试器）；
└── 以速度换取受控/准确/可移植/可观察的执行环境。
```

### 3.3 gem5 架构图（官方公开源码结构）

```text
gem5 运行时/模拟分层
┌──────────────────────────────────────────────────────────────────────────────┐
│ 0. Python 配置层（configs/ + src/python/）                                   │
│    configs/example/{se.py,fs.py}、configs/learning_gem5/、stdlib 组件        │
│    Python 脚本实例化 SimObject 图：System/CPU/Cache/Memory/Device/Workload  │
│    m5.instantiate() / m5.simulate() / m5.stats / Root.getInstance()          │
├──────────────────────────────────────────────────────────────────────────────┤
│ 1. SimObject/事件内核（src/sim/、src/python/m5/）                             │
│    SimObject（C++ 基类 + Python 包装；Python 声明 Param → 生成 C++ Params）  │
│    EventQueue / EventManager / Event / Tick / ClockDomain / ClockedObject    │
│    Port/RequestPort/ResponsePort；MemObject；Packet/Request/Response         │
│    System/Workload/Process；Simulation::simulate() 事件循环                  │
├──────────────────────────────────────────────────────────────────────────────┤
│ 2. CPU/ISA 层（src/cpu/ + src/arch/）                                         │
│    BaseSimpleCPU → AtomicSimpleCPU / TimingSimpleCPU                         │
│    MinorCPU（顺序流水线）；O3CPU（乱序超标量详细流水线）                     │
│    TraceCPU（弹性 trace 回放）；KVM CPU（host 虚拟化快进）                   │
│    ISA 语义与 CPU 模型解耦：arch/{x86,arm,riscv,power,mips,sparc,...}/        │
│    ExecContext / ThreadContext / StaticInst / 指令解码/微码                  │
├──────────────────────────────────────────────────────────────────────────────┤
│ 3. 内存系统层（src/mem/）                                                    │
│    Classic：Cache/BaseCache、crossbar、MOESI snooping、DRAMCtrl、SimpleMemory│
│    Ruby：RubySystem/Sequencer/Controller/MessageBuffer、SLICC 协议状态机、   │
│           Garnet 互连网络、目录/令牌/广播/区域一致性协议                      │
│    Atomic/Timing/Functional 三种访存模式                                     │
├──────────────────────────────────────────────────────────────────────────────┤
│ 4. 设备/工作负载/系统层（src/dev/、src/kern/、src/systemc/、src/gpu-compute/）│
│    dev/：中断控制器/定时器/串口/PCI/磁盘/网络/显示等研究用设备               │
│    kern/：SE 模式 syscall 仿真（Linux 系统调用/进程/线程/文件）              │
│    FS：完整系统（内核/固件/磁盘镜像/Linux 启动）                             │
│    SystemC 协同仿真、GPU 计算模型、SST 集成等扩展                            │
├──────────────────────────────────────────────────────────────────────────────┤
│ 5. 观测/构建层                                                               │
│    stats.txt / config.ini / config.json；--debug-flags/Dprintf/trace/probe； │
│    SCons 构建（build_opts/、site_scons/、build/<ISA>/gem5.opt）               │
│    gem5.opt / gem5.fast / gem5.debug；tests/ 回归；util/ 工具                │
└──────────────────────────────────────────────────────────────────────────────┘
```

```text
gem5 的双语言/双阶段哲学
├── Python（配置期）：描述“要模拟什么机器/什么实验”：
│     实例化 SimObject、设置 Param、连接 Port、选择 CPU/缓存/内存模型；
│     Python 脚本本身是“设计空间探索的程序”；
├── C++（运行期）：SimObject 的行为/事件/时序/统计，按 EventQueue 推进；
│     Python 对象与 C++ 对象一一映射，参数由 Python 传给 C++ Params；
├── 构建期：SCons + Python 生成绑定/编译 C++，产出 gem5.opt；
└── 运行期：gem5 可执行文件内嵌 Python 解释器，执行配置脚本并驱动仿真。
```

### 3.4 三者并排架构对照

```text
层次/关注点        QEMU                              Bochs                             gem5
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
机器定义            MachineClass + QOM/qdev 对象图      pc_system + bx_devices_c         Python SimObject 图（System/Board）
CPU 表示            CPUState + CPUClass + TCG/KVM       BX_CPU_C + 指令族处理函数        SimObject CPU（Atomic/Timing/Minor/O3/Trace/KVM）
指令处理            guest 基本块 → TCG IR → host 代码   逐条解码为内部指令表示 → 执行     ISA 语义 + CPU 微架构模型（非 JIT）
内存                 MemoryRegion/AddressSpace/TLB       memory/ + 分页/TLB + 设备映射    Port/Packet + Cache/Ruby/DRAMCtrl
时间                墙钟 + 虚拟时钟 + icount + timer    指令计数/虚拟时钟 + slowdown     Tick/EventQueue/ClockDomain
设备                 hw/ 大量设备 + virtio + PCI/ACPI    iodev/ 完整 PC 设备 + BIOS       dev/ 研究用设备（不如 QEMU 全）
配置                CLI/QemuOpts + QMP + QOM 属性       .bochsrc + configure 选项        Python 配置脚本 + SCons
控制面              QMP/HMP Monitor、Migration、gdbstub 内置调试器/GUI、GDB stub        Python m5 API、stats/debug/trace
扩展点              QOM 类型/qdev/MemoryRegion/TCG 插件 C++ 类/插件/instrument 回调      SimObject/Port/CPU/ISA/SLICC 协议
主要用户            虚拟化/云/OS 开发/多架构 CI/设备     OS/bootloader/逆向/旧软件/教学    体系结构研究/缓存/流水线/DRAM/论文
```

---

---

## 4. QEMU 架构深析：把“机器”做成可运行、可迁移的兼容契约

### 4.1 第一性原则：先能跑真实软件，再谈其他

```text
QEMU 的第一性原则（从源码结构反推）
1) “能运行真实系统”优先于“周期精确”：
   QEMU 的目标是让 guest OS/驱动/固件/应用正确运行，因此投入在
   ISA 语义、设备模型、固件/ACPI/FDT/ROM、总线/virtio、块/网络/字符后端；
   它不把微架构流水线/缓存时序/DRAM 时序作为核心建模目标。
2) “速度”是产品生命线：
   用 TCG 把 guest 基本块翻译成 host 机器码（TB + 链化 + jmp cache），
   用 KVM/Xen/HVF 等加速器在可用时直接运行 guest；用 MTTCG 并行 vCPU；
   用 AioContext/线程池/协程隐藏 IO 延迟。
3) “兼容”是护城河：
   QOM/qdev 的类型/属性、Machine 类型与 compat 属性、VMState 迁移、
   ACPI/FDT/ROM/固件接口、virtio/PCI/ISA 设备语义，共同保证
   旧 guest/旧驱动/旧机器类型可继续运行与迁移。
4) “可迁移/可控制”是一等能力：
   QMP/QAPI 控制面、Migration/VMState、gdbstub、trace/plugin/replay、
   record/replay、snapshot、dump-guest-memory；VM 不只是“跑起来”，
   还要能被管理、观测、保存、恢复、调试。
5) “多架构/多机器”通过对象模型和构建矩阵扩展：
   同一源码树支持多 guest ISA、多 host 架构、多机器类型；QOM 让
   CPU/设备/总线/后端以类型树组合；configure+meson 选择目标/特性。
```

```text
QEMU 的“精度观”
├── 架构状态（寄存器/内存/异常/中断/设备寄存器）必须足够准确以运行 OS；
├── 设备行为按“真实 guest 能工作”实现（很多设备是功能级模型，不建模
│   每个时钟周期的延迟/流水线）；
├── TCG 的时序不是真实 CPU 周期：icount 提供“虚拟指令计数时间”，
│   record/replay 提供确定性回放，但不是 cycle-accurate；
├── 当需要近原生速度时，用 KVM 把 guest 直接放到 host CPU 执行，
│   QEMU 只保留设备/中断/内存/迁移控制面；
└── 结论：QEMU 的“准确性”是“系统级/功能级兼容”，不是“微架构时序保真”。
```

### 4.2 执行模型：TCG 动态二进制翻译 + 多加速器

```text
TCG（Tiny Code Generator）总体流程（工作区 QEMU 10.2.50）
┌──────────────────────────────────────────────────────────────────────────────┐
│ 1. 取指/查 TB                                                               │
│    cpu_exec() → cpu_exec_loop()                                              │
│      → tb_lookup(cpu, state)：查 cpu->tb_jmp_cache（4096 项）                │
│      → 未命中查 QHT 哈希表（tb_htable_lookup）                                │
│      → 仍未命中 tb_gen_code()                                                │
├──────────────────────────────────────────────────────────────────────────────┤
│ 2. 生成 TB                                                                  │
│    tb_gen_code()：                                                           │
│      phys_pc = get_page_addr_code_hostp()（guest 页表/TLB → 物理页/host 指针）│
│      tb = tcg_tb_alloc()（代码缓存 region）                                  │
│      cs->cc->tcg_ops->translate_code()                                       │
│        → translator_loop()（accel/tcg/translator.c）                         │
│        → target/<arch>/translate.c（Linx: target/linx/translate.c）          │
│        → 生成 TCG IR（TCGOp/TCGTemp）                                        │
│      tcg_gen_code()：TCG 优化/寄存器分配/主机后端编码 → host 机器码          │
│      tb_link_page()：QHT 插入 + 页关联；调用者写 cpu->tb_jmp_cache            │
├──────────────────────────────────────────────────────────────────────────────┤
│ 3. 执行 TB                                                                  │
│    cpu_loop_exec_tb()：跳转到 tb->tc.ptr 执行 host 代码                     │
│      → TB 内 guest 访存经 softmmu TLB 快路径 / MMIO 慢路径                   │
│      → TB 退出（跳转/异常/中断/IO）→ 返回 cpu_exec_loop                       │
│      → TB 链（tb_add_jump 补丁 goto_tb 目标）减少查表/切换开销                │
├──────────────────────────────────────────────────────────────────────────────┤
│ 4. 异常/中断/失效                                                           │
│    cpu_handle_interrupt()：CPU_INTERRUPT_HARD/exit_request → 中断注入         │
│    cpu_handle_exception()：EXCP_* → target do_interrupt                       │
│    TB 失效：tb_invalidate_phys_page/range、tb_flush（自修改代码/页表变更）    │
└──────────────────────────────────────────────────────────────────────────────┘
```

```text
TCG 的关键设计点（源码证据）
├── 前端与主机后端解耦：
│   ├── target/<arch>/translate.c 负责 guest ISA → TCG IR；
│   ├── tcg/tcg.c 做 IR 优化/寄存器分配/代码生成；
│   ├── tcg/<host>/tcg-target.c.inc 生成 host 机器码；
│   └── 无 JIT 后端时可用 TCI（tcg/tci.c）解释 TCG IR；
├── TB 缓存/哈希/链化：
│   ├── TranslationBlock 记录 guest pc/flags/cflags/icount/tc.ptr/page 关联；
│   ├── CPUJumpCache 4096 项 + QHT 全局哈希表；
│   ├── TB chaining 直接补丁跳转，jmp_list 管理入边，失效时重置；
│   └── 页锁/自修改代码检测（tb_invalidate_phys_page/range）；
├── 并发与时间：
│   ├── MTTCG：多 vCPU 线程并行执行 TCG（Linx: mttcg_supported=true）；
│   ├── RR（round-robin）单线程轮转；icount：虚拟指令计数时间；
│   ├── record/replay：确定性记录/回放；replay/ 顶层模块；
│   └── BQL/RCU/AioContext：设备/全局状态与内存地址空间并发保护；
└── Linx 目标（工作区补丁）：
    ├── target/linx/translate.c + decodetree 生成 insn16/32/48/64 解码；
    ├── linx_tcg_ops：translate_code/get_tb_cpu_state/tlb_fill/cpu_exec_interrupt...
    ├── linx_get_tb_cpu_state 返回 flags：in_body/user_mmu/dbg_active/
    │   cosim_precheck/fused_icall/tgt_modified（块/ACR 状态参与 TB 身份）；
    ├── Linx 使用 TCG（无 KVM/HVF 支持）；
    └── hw/linx/virt.c 提供 Linx virt 机器（UART/exit/virtio-mmio/FDT/loader）。
```

```text
加速器框架（AccelClass / AccelOpsClass）
├── QEMU 把“执行 guest”抽象成加速器：
│   ├── TCG：软件动态翻译/执行（跨架构、可调试、可插桩/插件/回放）；
│   ├── KVM：Linux 内核硬件虚拟化（同架构 host/guest 时近原生速度）；
│   ├── Xen/HVF/MSHV：其他平台虚拟化后端；
│   └── qtest：无 guest CPU 的设备测试加速器；
├── AccelOpsClass 提供 create_vcpu_thread/kick_vcpu_thread/handle_interrupt/
│   cpu_reset_hold/supports_guest_debug/insert_breakpoint/remove_breakpoint/
│   get_virtual_clock/get_elapsed_ticks 等回调；
├── 同一 QEMU 二进制可在运行时选 -accel tcg/kvm；同一机器/设备模型复用；
└── 哲学：把“执行方式”做成可插拔策略，设备/内存/控制面与执行方式解耦；
    KVM 模式下 QEMU 从“解释器”变成“VMM + 设备模型 + 迁移控制面”。
```

```text
用户态模拟（linux-user/bsd-user）
├── 只模拟 guest CPU 指令 + syscall 翻译：
│   guest ELF loader → 映射 guest 内存/栈/auxv → 执行 guest 代码；
│   guest syscall → 翻译为 host syscall（参数/返回值/错误码/结构体转换）；
│   信号/线程/共享内存/文件路径等做映射；
├── 不模拟完整机器/设备/MMU 硬件页表（host kernel 管内存映射）；
├── 与 system-mode 共享 TCG/CPU 翻译前端（同一 target/<arch>/translate.c）；
└── 哲学：把“跨架构运行用户程序”从“模拟整台机器”中剥离，减少设备/启动成本，
    适用于构建/测试/CI（本工作区用 qemu-linx64 跑 Linx 用户态 ELF）。
```

### 4.3 内存、设备与对象模型：QOM/qdev/MemoryRegion

```text
QOM（QEMU Object Model）
├── 类型系统：TypeInfo → TypeImpl → ObjectClass/Object；
│   type_register_static() 注册类型；object_new_with_class() 实例化；
│   OBJECT_CHECK/OBJECT_DECLARE_TYPE 做类型安全转换；
├── 属性系统：ObjectProperty/PropertyInfo/DEFINE_PROP_*；
│   -device/-object/qom-set 可通过属性配置对象；
├── 接口：Interface/InterfaceClass；对象可动态实现接口；
└── 哲学：QEMU 的“一切皆对象”不是语言级 OO，而是 C 语言上的运行时类型/
    属性/接口系统；让 Machine/CPU/Device/Bus/Chardev/BlockBackend/NetClient
    等统一配置/查询/迁移/复位，支撑 QMP/qom-list/qom-get。
```

```text
qdev 与 Machine
├── qdev：DeviceState/DeviceClass/BusState；
│   realize/unrealize 生命周期、属性、GPIO/qemu_irq、总线连接；
│   设备通过 qdev 挂到总线（SysBus/PCI/virtio-bus/ISA/SCSI...）；
├── Machine：MachineClass/MachineState；
│   machine_run_board_init() → machine_class->init(machine)；
│   负责创建 RAM/CPU/默认设备/固件/内核装载；
├── 初始化阶段（docs/qemu-architecture.md）：
│   PHASE_NO_MACHINE → MACHINE_CREATED → ACCEL_CREATED →
│   LATE_BACKENDS_CREATED → MACHINE_INITIALIZED → MACHINE_READY；
└── 哲学：机器不是“写死的一段 main”，而是 MachineClass 的可组合初始化函数
    + qdev 设备树 + QOM 属性；这支撑多机器类型/多架构/设备复用/迁移兼容。
```

```text
内存子系统（MemoryRegion/AddressSpace/FlatView/TLB）
├── MemoryRegion：RAM/ROM/MMIO/PIO/alias/container；
│   MemoryRegionOps 提供 read/write/read_with_attrs/write_with_attrs；
├── AddressSpace：系统内存/CPU 内存/DMA 地址空间；
│   MemoryRegion 树 → FlatView（排序 FlatRange + AddressSpaceDispatch）；
├── CPU 快路径：CPUTLBEntry（softmmu TLB）缓存 addr_read/write/code + addend；
│   TLB miss → tcg_ops->tlb_fill → 目标页表遍历 → tlb_set_page；
├── MMIO 慢路径：address_space_translate → memory_region_dispatch →
│   MemoryRegionOps 回调；DMA/IOMMU 复用 AddressSpace 抽象；
├── RAMBlock/Dirty Tracking：迁移/快照/内存热插拔/脏页追踪；
└── 哲学：内存不是“一个大数组”，而是可组合的地址空间/区域树；
    设备/IOMMU/DMA/迁移/调试都通过同一抽象协作。
```

```text
设备/后端与 Linx virt 实例
├── 设备类别：CPU/中断控制器/定时器/串口/PCI/USB/SCSI/virtio/显示/网卡/块...
│   设备通过 qdev 挂总线、通过 MemoryRegion 映射寄存器、通过 qemu_irq 连中断；
├── 块层：BlockBackend → BdrvChild → BlockDriverState → BlockDriver；
│   支持 raw/qcow2/bochs 等格式、协程/AioContext/线程池/io_uring；
├── 字符层：Chardev（stdio/socket/...）↔ CharFrontend（UART/virtio-console）；
├── 网络：NetClientState ↔ netdev（user/slirp/tap/socket）；
├── virtio：VirtIODevice/VirtQueue/virtio-mmio/vhost；virtio-blk/net/console...
├── 固件/装载：ACPI/FDT/ROM/ELF/kernel/initrd；x86 用 OVMF/SeaBIOS，
│   ARM/RISC-V/LoongArch 用 AAVMF/EDK2/OpenSBI，Linx 用 QEMU 内置 MBR ROM；
└── 工作区 Linx virt（hw/linx/virt.c）：
    UART 0x10000000、exit 0x10000004、4×virtio-mmio @0x30001000（IRQ 8..11）、
    load_base=0x10000、可选 initrd、生成/加载 FDT、MBR p1 ELF + p2 ext4 引导。
```

### 4.4 控制面、迁移与可观测性

```text
QAPI/QMP/HMP：生成式控制面
├── qapi/*.json 定义类型/命令/事件；scripts/qapi/（Python）生成
│   qapi-types-*.c/.h、qapi-visit-*.c/.h、qapi-commands-*.c/.h、
│   qapi-events-*.c/.h、qapi-init-commands.c；
├── QObject（QDict/QList/QString/QNum/QBool/QNull）作为 JSON 中间层；
├── Monitor：QMP（JSON）+ HMP（人类可读）；
│   qmp_dispatch → qmp_* 处理函数 → QObject 响应；
│   常用命令：query-status/stop/cont/system_reset/quit/powerdown/
│   device_add/blockdev-add/netdev_add/migrate/dump-guest-memory...
├── 哲学：控制面 schema 化 + 代码生成，让 QMP 协议/命令/事件在 C 侧类型安全、
│   文档一致、易扩展；这是 QEMU 从“命令行模拟器”变成“可管理虚拟化平台”的关键。
```

```text
Migration/VMState：把“机器状态”变成可序列化契约
├── VMStateDescription 描述每个设备/对象的字段/版本/兼容性；
│   VMState 递归保存/恢复对象状态；qemu-file 流式读写；
├── MigrationState 状态机：迁移参数/通道/能力/dirty bitmap/限速/postcopy；
├── 迁移需要：CPU 状态、内存、设备状态、块层、网络/字符后端状态协同；
├── 兼容性：Machine compat 属性、设备版本、迁移 capability 协商；
└── 哲学：虚拟化的“机器”必须可暂停/复制/迁移，因此设备状态模型从设计上
    就要可序列化/版本化；这与纯模拟器（Bochs/gem5）关注点不同。
```

```text
调试/追踪/插桩/回放/安全
├── gdbstub：GDB 通过远程协议读写 CPU 寄存器/内存/断点/单步；
│   QEMU 10.2.50 的 Linx gdbstub 注册 25 寄存器 XML（zero/sp/a0..a7/ra/
│   s0..s8/x0..x3/pc），并处理块头断点/恢复 PC；
├── trace：trace/ 事件/后端（log/stderr/ftrace/simple等），qemu_log；
├── TCG plugin：动态加载插件，在 TB 翻译/执行时插入观测/分析回调；
├── record/replay：记录 guest 执行事件并确定性回放（配合 icount）；
├── qtest：无 CPU/设备级测试；dump-guest-memory；QMP 查询；
├── 安全：seccomp 沙箱、-sandbox、权限分离、设备模型输入校验；
└── 哲学：可观测性主要是“外部控制面 + 运行时服务”（GDB/QMP/trace/plugin），
    而不是把调试器塞进模拟器内核；这与 Bochs 的“内置调试器优先”形成对比。
```

### 4.5 构建、多目标与工程形态

```text
构建系统（QEMU 10.2.50）
├── configure（顶层 shell 脚本）→ 探测 host 工具/依赖/特性；
│   生成 config-host.mak（SRC_PATH/TARGET_DIRS/...）→ meson setup → ninja；
├── 目标矩阵：<target>-<type>，如 linx64-softmmu / linx64-linux-user；
│   configs/targets/<target>.mak 定义 TARGET_ARCH/TARGET_BASE_ARCH/
│   TARGET_LONG_BITS/TARGET_XML_FILES 等；
├── target/<base>/：ISA 翻译/CPU/helper/gdbstub/decodetree；
├── hw/<arch>/：机器/设备；hw/ 通用设备；system/ 入口/主循环/内存；
├── tcg/<host>/：主机后端；tcg/tci.c：TCI 解释器；
├── 构建产物：qemu-system-<target>（system）、qemu-<target>（user）、
│   qemu-img/qemu-nbd/qemu-io 等；
└── 工作区证据：
    build/targets/linx64/host/qemu-system-gtk/qemu-system-linx64（45,059,056 B）；
    build/targets/linx64/host/qemu-static/qemu-linx64（26,341,672 B）；
    config-host.mak 中 TARGET_DIRS=linx64-softmmu / linx64-linux-user。
```

```text
工程形态/治理
├── 语言：C 为主（QEMU 10.2.50 仍以 C 为核心，部分工具/脚本用 Python）；
├── 许可证：GPLv2（COPYING），部分组件宽松许可（COPYING.LIB 等）；
├── 社区：广泛贡献者/维护者，发行版/云厂商/硬件厂商深度使用；
├── 代码规模大、子系统多，但边界清晰（QOM/qdev/Memory/TCG/Block/Net/...）；
└── 工程取舍：以“生产可用 + 兼容 + 可迁移 + 多架构”为目标，接受历史
    复杂性与设备模型维护成本。
```

### 4.6 QEMU 的哲学代价

```text
优势
├── 多架构/多机器/多设备覆盖极广，能运行真实 OS/固件/驱动；
├── TCG + KVM 双模式：既跨架构模拟，又能近原生虚拟化；
├── QOM/qdev/QAPI/VMState 形成成熟的对象/设备/控制/迁移体系；
├── 用户态模拟 + 系统模拟 + 调试/追踪/插件/回放/沙箱，工具链完整；
├── 社区/生态/发行版支持强，LFS 五目标可直接使用；
└── 性能/功能/兼容平衡好，适合作为生产虚拟化与开发/CI 平台。

代价
├── 不是 cycle-accurate 微架构模拟器：不能用于研究流水线/缓存时序/DRAM；
├── 设备模型是功能级近似：设备时序/并发/边界行为可能与真实硬件不同；
├── TCG 与 KVM 行为可能有差异（指令/内存序/异常/调试），需要分别验证；
├── 并发/锁/事件循环复杂（BQL/RCU/AioContext/MTTCG），调试困难；
├── 迁移兼容/设备版本/机器类型带来长期维护负担；
├── 安全面大：设备模拟/网络/块/控制面都是攻击面，需要沙箱/权限分离；
└── 默认执行受 host 调度/时钟影响，非确定性（可用 icount/replay 收敛）。
```

---

## 5. Bochs 架构深析：把“机器”做成可控、可观测的 x86 参考实现

### 5.1 第一性原则：emulator，不是 virtualizer

```text
Bochs 的第一性原则（来自官方 README/项目说明）
1) 可移植的完整 PC 模拟：
   “Bochs is a highly portable open source IA-32 (x86) PC emulator written
    in C++... emulation of the Intel x86 CPU, common I/O devices, and a
    custom BIOS.” 支持从 386 到较新 x86-64 的 CPU 模型。
2) 纯软件解释执行，不依赖 host 虚拟化：
   官方明确：“Bochs is an emulator - not virtualization software. It is
   portable across many architectures: x86, ARM, MIPS, etc. This means it
   must be able to emulate every CPU instruction.”
3) 受控/准确/可调试优先于速度：
   官方说明其提供“controlled, accurate execution environment, at the cost
   of speed/performance”，适用于 OS/bootloader 开发、旧任务关键软件、
   系统级逆向工程。
4) 完整 PC 平台而非裸 CPU：
   包含自定义 BIOS、VGA/VBE、芯片组/PCI、ISA 设备、磁盘/软驱/串口/网络/
   声卡/USB 等；能启动 DOS/Linux/Windows 等真实 OS。
5) 调试/观测/插桩是核心能力：
   内置调试器/GUI 调试器、反汇编、断点/观察点、寄存器/内存/设备/参数树、
   GDB stub、instrumentation 回调、插件；3.0 起发布二进制默认带调试器。
6) 单一 ISA（x86/x86-64）但跨 host 平台：
   用 C++ 实现一套完整 x86 PC 模型，host 可以是 x86/ARM/MIPS/...；
   不追求多 guest ISA，而追求 x86 架构/PC 兼容的深度与可移植性。
```

```text
“Virtualization without direct execution”的哲学
├── Bochs 的论文/项目理念强调：不做直接执行（no direct execution/JIT），
│   而是用可移植的解释执行实现“受控的虚拟机”；
├── 代价是速度（比硬件虚拟化慢几个数量级）；
├── 收益：
│   ├── host 架构无关（可在 ARM/MIPS 等非 x86 上模拟 x86）；
│   ├── 不依赖 VT-x/AMD-V/特权驱动；
│   ├── 每条指令/设备访问都可被调试器/插桩观察；
│   └── 行为确定/可复现（配合虚拟时钟/slowdown），适合 OS 开发/逆向/教学。
└── 这是一种“透明玻璃盒”哲学：模拟器不是尽量隐藏自己，而是让内部状态
    尽可能可检查、可控制、可重复。
```

### 5.2 CPU 架构：解释器、解码缓存与 x86 指令族

```text
Bochs CPU 执行模型（源码结构，公开仓库）
├── cpu/cpu.cc / cpu.h：BX_CPU_C / bx_cpu_c 核心状态与执行入口；
│   CPU 状态：通用寄存器/段寄存器/控制寄存器/CR/DR/MSR/FPU/AVX/APIC/页表/
│   异常/中断/VMX/SVM 状态等；
├── cpu/decoder/：x86 变长指令解码器 → 内部指令表示（bxInstruction_c 等）；
├── cpu/icache.cc：解码后的指令缓存，减少重复解码开销；
├── 指令族实现按类别拆分为多个 .cc：
│   arith8/16/32/64、bit/bit16/32/64、bcd、data_xfer8/16/32/64、
│   ctrl_xfer16/32/64、logical8/16/32/64、mult8/16/32/64、shift8/16/32/64、
│   flag_ctrl、load、paging、protect_ctrl、segment_ctrl、stack、
│   fpu/fpu_emu、mmx、avx/、3dnow、aes、sha/sha512、cet、vmx、svm、mwait...
├── lazy_flags.h：延迟 EFLAGS 计算（把标志计算推迟到需要时，提升解释执行速度）；
├── cpu/fpu + cpu/softfloat3e：软件浮点（Bochs 3.0 用 softfloat3e 替代旧
│   softfloat2a；实现 IEEE754 浮点/x87/AVX512_FP16 等）；
├── cpu/cpudb/：CPU 型号数据库（CPUID/MSR/特性集/缓存信息等）；
│   .bochsrc 可选 cpu: model=<CPUID 名称>, count=<SMP 核数>, ips=...；
├── cpu/apic.cc + iodev/ioapic：本地 APIC/IOAPIC/中断；
├── SMP：多 CPU 对象（bx_cpu_c 数组/线程/时间片轮转），可模拟多处理器；
├── VMX/SVM：模拟 guest 可见的虚拟化扩展（用于在 Bochs 中运行 Hyper-V/
│   其他 guest hypervisor），不是用 host 硬件虚拟化加速 Bochs 自己；
└── 执行方式：取指→解码/查 icache→执行对应 C++ 处理函数→更新状态/访存/IO；
    设备/定时器/中断按指令/虚拟时间推进；Bochs 官方实现以解释执行为核心，
    不依赖 JIT 作为执行路径。
```

```text
Bochs CPU 的“准确观”
├── 目标是“x86 架构行为准确”：指令语义/异常/特权/分段/分页/中断/
│   虚拟化扩展/浮点/向量指令尽量与 Intel/AMD 手册一致；
├── CPU 型号/CPUID/特性可通过 CPUDB 配置，覆盖从 386 到新 x86-64；
├── 不建模微架构时序：流水线/分支预测/乱序执行/缓存层次性能/DRAM 时序
│   不是 Bochs 的目标（OSDev 社区也指出 Bochs 的 cache/TLB 构造不是
│   真实 CPU 的性能模型，行为也可能与硬件不同）；
├── 性能靠“解释器优化”（指令缓存、lazy flags、直接内存访问、trace linking）
│   而不是 JIT/硬件虚拟化；
└── 因此 Bochs 适合“指令/设备/OS 行为是否正确”，不适合“性能/微架构研究”。
```

### 5.3 PC 平台：pc_system、BIOS、iodev 与 .bochsrc

```text
Bochs PC 平台模型
├── main.cc：程序入口/初始化/主循环；
├── config.cc + .bochsrc：配置解析（CPU/内存/设备/显示/启动/调试/日志/
│   clock/slowdown/plugin_ctrl/...）；.bochsrc 语法也可作为命令行参数；
├── pc_system.cc：PC 系统组装（内存/芯片组/设备/BIOS/启动）；
├── bx_devices_c：设备注册/IO 端口/MMIO/IRQ/DMA 分发；
├── memory/：物理内存、分页/TLB、ROM/BIOS 映射、MMIO/PIO 分发；
│   Bochs 内存初始化为 0（OSDev 社区观察：不同于真实机器未初始化内存垃圾值）；
├── bios/：自定义 BIOS/VGA BIOS 镜像（BIOS-bochs-latest、VGABIOS-lgpl 等）；
│   提供实模式/启动/中断服务，使 Bochs 能独立启动 DOS/Linux/Windows；
├── iodev/：PC 设备模型：
│   ├── 显示：VGA/VBE（Bochs VBE）、Cirrus SVGA、bochs-display 接口；
│   ├── 输入：键盘/鼠标（PS/2、USB）；
│   ├── 定时/中断：PIC/PIT/RTC/HPET/APIC/IOAPIC；
│   ├── 存储：软驱、ATA/IDE、CD-ROM、硬盘镜像（hdimage/ 多种格式）；
│   ├── 串并口：serial/parallel；
│   ├── 总线/芯片组：PCI/PCI-to-ISA、ACPI、DMA；
│   ├── 网络：NE2000、e1000、pcipnic 等；
│   ├── 音频：SB16、ES1370、PC speaker；
│   └── USB：UHCI/OHCI/EHCI/XHCI 等；
├── gui/：显示/输入后端（X11/SDL2/wxWidgets/Win32/term/nogui/rfb/VNC）；
│   siminterface/keymap/textconfig 负责 GUI 与配置交互；
└── 插件：可选设备/扩展可编译为插件（plugin.cc / plugin_ctrl / --enable-plugins），
    在 .bochsrc 中按需加载。
```

```text
配置示例（概念化 .bochsrc）
cpu: model=core2_penryn_t9600, count=1, ips=50000000, reset_on_triple_fault=1
memory: guest=256, host=64
romimage: file=$BXSHARE/BIOS-bochs-latest
vgaromimage: file=$BXSHARE/VGABIOS-lgpl-latest
display_library: x, options="gui_debug"
ata0-master: type=disk, path="disk.img", mode=flat
boot: disk
log: bochs.log
clock: sync=slowdown, time0=local
debugger: gui=1
plugin_ctrl: e1000=1, usb_ehci=1
```

```text
Bochs 的“PC 兼容”哲学
├── 不是“只模拟 CPU 指令”，而是模拟一整台 x86 PC：BIOS/芯片组/设备/固件；
├── 自定义 BIOS/VGA BIOS 保证“无外部固件也能启动”，可控/可复现；
├── 设备按真实 PC 架构（ISA/PCI/ACPI/APIC/IOAPIC/HPET）建模，让真实 OS
│   的驱动能工作；
├── 通过 .bochsrc 选择 CPU 型号/内存/设备/显示/启动顺序，配置即“机器说明书”；
└── 代价：完整 PC 模型 + 解释执行 = 慢；设备覆盖不如 QEMU 广（但 x86 经典
    PC 设备足够支持 OS 开发/教学/旧软件）。
```

### 5.4 调试、插桩与观测：Bochs 的“玻璃盒”

```text
Bochs 的调试/观测体系
├── 内置调试器（bx_debug/）：
│   ├── 命令行调试器 + 图形调试器（GUI debugger）；
│   ├── 断点/条件断点/观察点/单步/继续/寄存器/内存/段/页表/设备状态查看；
│   ├── 反汇编（bxdisasm.cc / disasm）；符号表/地址解析；
│   ├── 参数树（param tree）浏览 CPU/设备/内存/TLB 状态；
│   ├── 设备状态查询（info device 等）；内存 dump；
│   └── Bochs 3.0 起所有发布二进制默认包含调试器（官方 CHANGES）；
├── GDB stub（gdbstub.cc）：GDB 通过远程协议连接 Bochs，远程调试 guest；
├── Instrumentation（instrument/）：
│   ├── 在 CPU 指令/事件/设备访问等点调用回调（instrument.h/stubs）；
│   ├── 可编译/链接自定义插桩，做指令跟踪/覆盖率/性能计数/自定义分析；
│   └── 3.0 提供基于内部指令表示的 disasm 支持，方便插桩；
├── 插件（plugin.cc/extplugin.h）：
│   可选设备/扩展动态加载（网络/声卡/USB/用户插件），.bochsrc plugin_ctrl；
├── 状态保存/恢复：save/restore（快照）用于调试/重复实验；
└── 日志：logio.cc / .bochsrc log 配置，按设备/级别记录。
```

```text
哲学解读
├── Bochs 把“可观测性”放进模拟器内核：CPU 执行循环与调试器/插桩紧密协作，
│   可以精确地在每条指令/每次设备访问上停下、查看、修改；
├── 这适合：
│   ├── OS/bootloader 开发（早期启动/实模式/保护模式切换/异常）；
│   ├── 旧软件/驱动逆向（观察寄存器/内存/设备交互）；
│   ├── 教学（x86 架构/PC 硬件/OS 原理）；
│   └── 指令级/设备级验证（对比真实硬件/其他模拟器）；
├── 代价：调试器/插桩与模拟器代码耦合较紧，扩展需要改 Bochs 源码/重编译；
│   性能因调试/插桩进一步下降；
└── 与 QEMU 对比：QEMU 的观测更多通过外部协议（gdbstub/QMP/trace/plugin），
    Bochs 的观测更“内建、指令级、可交互”，两者哲学不同。
```

### 5.5 构建、可移植性与工程形态

```text
Bochs 构建系统（官方文档/源码）
├── configure + make + libtool（autoconf/automake 风格）；
├── 分模块静态库：
│   libcpu.a（cpu/ + cpudb）、libmemory.a（memory/）、libiodev.a（iodev/）、
│   libgui.a（gui/）、libcpudb.a 等；最终链接 bochs 可执行文件；
├── configure 选项选择：
│   --enable-cpu-level=3/4/5/6、--enable-x86-64、--enable-smp、
│   --enable-vmx、--enable-svm、
│   --enable-debugger/--enable-debugger-gui/--enable-x86-debugger、
│   --enable-disasm、--enable-instrumentation=...、--enable-plugins、
│   --enable-pci、--enable-usb、--enable-cdrom、--enable-e1000、
│   --with-x11/--with-sdl2/--with-wx/--with-term...
├── 插件模式：--enable-plugins 把可选设备/扩展编译为动态库，
│   .bochsrc plugin_ctrl 加载/卸载；
├── 可移植性：C++ 代码 + 抽象 OS 层（osdep.cc）+ 多 GUI 后端；
│   支持 Linux/Windows/macOS/BSD 等，host 架构不限 x86；
├── 许可证：LGPL（README 明确 GNU LGPL）；
└── 工程规模/维护：x86 指令集/设备/BIOS 维护量大，但结构相对直接、
    依赖少、构建简单，适合作为可移植参考实现。
```

### 5.6 Bochs 的哲学代价

```text
优势
├── 可移植：纯 C++ 解释执行，不依赖 host 虚拟化/同架构；
├── 受控/确定/可观测：每条指令/设备访问可调试、可插桩、可修改；
├── 完整 PC 平台：自定义 BIOS + 经典 x86 设备，能启动真实 OS；
├── 调试器/插桩/GDB stub/插件/快照齐全，适合 OS/逆向/教学；
├── 配置直观（.bochsrc）+ 构建依赖少；
└── 3.x 持续更新 CPU 指令/softfloat3e/调试器，仍是活跃项目。

代价
├── 慢：解释执行 + 完整 PC 模型，远慢于 KVM/QEMU TCG；
├── 单 ISA：只模拟 x86/x86-64，不能覆盖 ARM/RISC-V/LoongArch/Linx；
├── 无微架构/性能模型：不能研究流水线/缓存一致性/DRAM/功耗；
├── 设备覆盖/现代化不如 QEMU（virtio/PCIe/新平台/迁移等）；
├── 非生产虚拟化：无硬件加速、无热迁移/云管理生态；
├── x86 指令集/设备历史包袱大，正确性维护成本高；
└── 默认非实时（ips/slowdown 可调，但与真实时间不完全一致）。
```

---

---

## 6. gem5 架构深析：把“机器”做成可配置、可测量的离散事件模型

### 6.1 第一性原则：为体系结构研究而生的模拟平台

```text
gem5 的第一性原则（官方 README/About）
1) “模块化计算机系统体系结构研究平台”：
   官方定义：“The gem5 simulator is a modular platform for computer-system
   architecture research, encompassing system-level architecture as well as
   processor microarchitecture.”
2) 目标是“评估新硬件设计/系统软件改动/编译期与运行期优化”，不是“生产虚拟化”：
   关注性能/功耗/缓存一致性/流水线/DRAM/互连等设计空间的量化比较。
3) 模块化/可替换：
   几乎所有组件都是 SimObject，可组合成同构/异构多核、复杂缓存层次、
   不同内存/互连/一致性协议；研究者可替换/扩展任意组件。
4) 多种保真度可选：
   AtomicSimpleCPU/TimingSimpleCPU/MinorCPU/O3CPU/TraceCPU/KVM，
   让研究者在“仿真速度”和“微架构精度”之间按研究问题选择。
5) 多 ISA 解耦：
   ISA 语义与 CPU 模型分离（src/arch/<isa>/），同一 CPU/内存模型可服务
   多个 ISA；官方支持 Alpha/ARM/SPARC/MIPS/POWER/RISC-V/x86（以版本为准）。
6) 事件驱动离散仿真：
   以 Tick/EventQueue/ClockDomain 推进虚拟时间；组件通过 Port/Packet 交互；
   不是二进制翻译执行 guest 代码（KVM CPU 仅作快进/功能辅助）。
7) 可观测性/可复现：
   stats.txt 统计、config.ini/json 配置快照、debug flags/Dprintf、trace/probe；
   Python 配置脚本使“设计空间探索”可编程、可版本化、可复现。
8) 开源/学术治理：
   BSD-3-Clause；M5 + GEMS 合并；学术界/工业界广泛使用（官方称 2900+ 论文）。
```

```text
gem5 的“精度观”
├── 微架构精度：O3CPU 建模流水线/乱序/分支预测/ROB/LSQ/功能单元；
│   MinorCPU 建模顺序流水线；TraceCPU 用弹性 trace 近似 CPU 时序；
├── 内存精度：classic cache（简化 MOESI snooping）vs Ruby（详细一致性协议/
│   互连/目录/令牌/区域一致性）；DRAMCtrl 建模 DRAM 时序/带宽/刷新等；
├── 系统精度：FS 模式启动 Linux（需要内核/固件/磁盘镜像/设备模型）；
│   SE 模式只模拟用户程序 + syscall，跳过完整 OS/设备；
├── 抽象/取舍：不同 CPU 模型/内存模型可组合，研究者按问题选择保真度；
└── 与 QEMU/Bochs 的核心区别：gem5 模拟的是“硬件组件如何随时间/事件推进”，
    而不是“把 guest 指令尽可能快地执行”。
```

### 6.2 事件驱动内核：SimObject、EventQueue、Port

```text
gem5 的核心对象/事件模型（源码结构，官方文档）
┌──────────────────────────────────────────────────────────────────────────────┐
│ SimObject（src/sim/sim_object.{hh,cc}）                                      │
│   ├── 所有模拟组件的基类；由 Python 配置脚本实例化/连接；                    │
│   ├── Python 类声明 Param（src/python/m5/params.py / SimObject.py）；        │
│   ├── 构建时生成 C++ *Params 结构，传给 C++ 构造函数；                       │
│   └── 生命周期：construct/init/startup/...；可注册 stats；                   │
├──────────────────────────────────────────────────────────────────────────────┤
│ EventManager / EventQueue / Event（src/sim/eventq.{hh,cc}）                  │
│   ├── Event 有 process()/schedule()/deschedule()/scheduled()；               │
│   ├── EventQueue 按 Tick 排序事件；EventManager 提供 schedule(Event&, Tick)； │
│   ├── 全局/多事件队列（多线程/多事件队列支持）；                             │
│   ├── Tick 是仿真虚拟时间单位（与 host 墙钟解耦）；                          │
│   └── Simulation::simulate() 循环取最早事件执行，直到 max_ticks/exit 事件；  │
├──────────────────────────────────────────────────────────────────────────────┤
│ ClockDomain / ClockedObject（src/sim/clock_domain.* / clocked_object.*）     │
│   ├── 时钟域定义频率/相位；ClockedObject 按 clockEdge() 调度 tick 事件；      │
│   ├── 支持多时钟域/DVFS/功耗域；                                             │
│   └── 组件的时序行为通过“在某个 clock edge 调度事件”表达；                    │
├──────────────────────────────────────────────────────────────────────────────┤
│ Port / MemObject / Packet（src/mem/port.* / mem_object.* / packet.*）        │
│   ├── MemObject 通过 Port 连接内存系统；                                     │
│   │   新接口：RequestPort / ResponsePort（旧称 MasterPort / SlavePort）；    │
│   ├── Packet 携带 Request/Response/地址/大小/数据/命令/时序信息；            │
│   ├── 访存模式：Atomic（原子，立即返回）/Timing（时序，异步响应）/
│   │   Functional（功能，调试/拷贝）；                                        │
│   └── 请求/响应通过端口 sendTimingReq/recvTimingReq/recvTimingResp 等交互；  │
└──────────────────────────────────────────────────────────────────────────────┘
```

```text
事件驱动的“机器时间”
├── gem5 的时间不是 host 时间，而是 Tick 计数（虚拟时间）；
├── 每个组件的行为被拆成事件：
│   时钟边沿、流水线级推进、cache 命中/缺失、DRAM 访问完成、设备中断...
├── EventQueue 按 Tick 排序，保证事件按虚拟时间顺序处理；
├── 组件之间通过 Port/Packet 发请求/响应，响应作为未来事件返回；
└── 因此仿真速度取决于“建模的事件数量/复杂度”，而不是 guest 指令数本身；
    慢是“建模精度”的代价，不是实现缺陷。
```

### 6.3 双语言架构：Python 配置 + C++ 仿真内核

```text
Python/C++ 分工（gem5 的“配置即代码”哲学）
├── Python 侧：
│   ├── configs/：示例/研究配置脚本（se.py、fs.py、learning_gem5、stdlib 等）；
│   ├── src/python/m5/：SimObject 基类、params、objects、simulate、stats 等；
│   ├── src/python/gem5/：gem5 stdlib 组件（components/boards、processors、
│   │   cachehierarchies、memory 等）；
│   ├── 配置脚本实例化 System/CPU/Cache/Memory/Device/Workload，设置参数、
│   │   连接 Port；调用 m5.instantiate()/m5.simulate() 运行；
│   └── 配置脚本本身就是“设计空间探索程序”（循环/条件/参数扫描）。
├── C++ 侧：
│   ├── SimObject 实现（CPU/内存/设备/系统/工作负载）；
│   ├── EventQueue/事件/时钟/端口/统计/调试；
│   ├── ISA 语义/CPU 流水线/缓存一致性/DRAM 模型；
│   └── 性能关键路径用 C++ 实现，Python 只在配置/控制期参与。
├── 绑定/构建：
│   ├── SimObject Python 类通过 `cxx_header`/`cxx_class`/`Param` 描述；
│   ├── SCons 构建时生成 C++ Params/绑定（Python 解释器嵌入 gem5 可执行文件）；
│   ├── 新增 SimObject：写 Python 描述 + C++ 类 + SConscript；
│   └── 构建产物：gem5.opt（优化）、gem5.fast（更快/少调试）、gem5.debug。
└── 哲学：把“机器配置/实验设计”提升到 Python 编程层，把“时序/性能”留在
    C++ 高性能引擎；这比 CLI/.bochsrc 更灵活，更适合研究设计空间探索，
    但也带来更陡的学习曲线/构建复杂度。
```

```text
gem5 stdlib（现代组件化配置）
├── src/python/gem5/components/：
│   ├── boards/（如 SimpleBoard、ArmBoard、X86Board、RiscvBoard 等）；
│   ├── processors/（CPU/核心/线程配置）；
│   ├── cachehierarchies/（classic/ruby/chi 等缓存层次）；
│   └── memory/（内存/DRAM 配置）；
├── 提供比裸 configs 脚本更高层的“搭积木”接口；
├── 仍可回到底层 Python/SimObject 做完全自定义；
└── 哲学：在“可编程的底层”之上提供“可复用组件库”，降低常见研究配置成本。
```

### 6.4 CPU 模型谱系：精度-速度可调旋钮

```text
gem5 CPU 模型（src/cpu/）
┌──────────────────────────────────────────────────────────────────────────────┐
│ BaseSimpleCPU（src/cpu/simple/）                                             │
│   ├── 保存架构状态（ExecContext/ThreadContext），处理中断/取指/执行/PC 推进； │
│   └── 不能单独运行，派生 AtomicSimpleCPU / TimingSimpleCPU；                 │
├──────────────────────────────────────────────────────────────────────────────┤
│ AtomicSimpleCPU                                                              │
│   ├── 功能级、顺序、单 CPI；访存用 Atomic 模式（立即返回，延迟估算）；        │
│   ├── 最快，适合功能预热（fast-forward）/驱动/测试；                         │
│   └── 不建模流水线/缓存竞争/时序阻塞；                                       │
├──────────────────────────────────────────────────────────────────────────────┤
│ TimingSimpleCPU                                                              │
│   ├── 顺序、单发射；访存用 Timing 模式（发出请求后阻塞等待响应）；           │
│   ├── 比 Atomic 慢，但能反映内存系统时序/竞争；                              │
│   └── 仍不建模流水线/乱序/多发射；                                           │
├──────────────────────────────────────────────────────────────────────────────┤
│ MinorCPU（src/cpu/minor/）                                                   │
│   ├── 可配置的顺序流水线模型（取指/译码/执行/访存/写回等阶段）；             │
│   ├── 比 SimpleCPU 更真实，适合顺序核/嵌入式/能效研究；                     │
│   └── 比 O3CPU 简单/快；                                                     │
├──────────────────────────────────────────────────────────────────────────────┤
│ O3CPU（src/cpu/o3/）                                                         │
│   ├── 详细乱序超标量流水线：fetch/decode/rename/iew/commit；                 │
│   ├── ROB/LSQ/分支预测/功能单元池/寄存器重命名/投机执行/精确异常；           │
│   ├── 最接近真实高性能 CPU，也最慢/最复杂；                                  │
│   └── 适合微架构/性能/功耗/缓存一致性研究；                                  │
├──────────────────────────────────────────────────────────────────────────────┤
│ TraceCPU（src/cpu/trace/）                                                   │
│   ├── 回放“弹性 trace”（由 O3CPU 探针生成、带依赖/时序标注）；               │
│   ├── 不重新建模 CPU 流水线，快速驱动内存系统；                              │
│   └── 适合缓存层次/互连/DRAM 的快速性能探索；                                │
├──────────────────────────────────────────────────────────────────────────────┤
│ KVM CPU（src/cpu/kvm/）                                                      │
│   ├── 利用 host KVM 运行 guest 指令，作为快进/功能辅助；                     │
│   ├── 不是 gem5 的详细 CPU 模型；用于快速跳过非研究区间；                    │
│   └── 受 host/guest 架构与 KVM 支持限制；                                    │
└──────────────────────────────────────────────────────────────────────────────┘
```

```text
CPU 模型对照表
模型             精度/微架构        访存模式       速度        典型用途
──────────────────────────────────────────────────────────────────────────────────────────────────────
AtomicSimpleCPU  功能级/单 CPI       Atomic         最快        功能预热/快速跑通/驱动
TimingSimpleCPU  功能级+时序访存      Timing         较快        内存时序/竞争初步研究
MinorCPU         顺序流水线           Timing         中          顺序核/嵌入式/能效
O3CPU            乱序超标量详细       Timing         慢          微架构/性能/分支预测/功耗
TraceCPU         回放弹性 trace       Timing         较快        内存系统/互连/DRAM 快速探索
KVM CPU          host 虚拟化          host 直接执行  最快        快进/功能辅助（非详细模型）
```

```text
ISA 与 CPU 解耦
├── src/arch/<isa>/：指令解码/语义/寄存器/异常/页表/系统调用（ISA 相关）；
├── CPU 模型通过 ExecContext/ThreadContext/StaticInst 等接口执行 ISA 语义；
├── 同一 CPU/内存模型可服务多个 ISA（如 O3CPU 可配 x86/ARM/RISC-V...）；
├── 新增 ISA：实现 arch/<isa>/（解码/语义/寄存器/OS 支持）+ 配置脚本；
└── 哲学：把“指令做什么（ISA）”与“处理器如何组织（CPU 模型）”分离，
    这是 gem5 能覆盖多 ISA/多微架构研究的架构基础。
```

### 6.5 内存系统：Classic 与 Ruby 的双传统

```text
gem5 内存系统的历史/架构双轨（M5 classic + GEMS Ruby）
┌──────────────────────────────────────────────────────────────────────────────┐
│ Classic 内存系统（src/mem/cache/、src/mem/）                                 │
│   ├── Cache/BaseCache、crossbar、内存控制器（DRAMCtrl/SimpleMemory 等）；    │
│   ├── 简化 MOESI snooping 一致性（与缓存代码耦合，难以替换协议）；            │
│   ├── 配置简单、仿真较快；适合不研究一致性协议的实验；                       │
│   └── 支持多级 cache/异构存储/内存通道等；                                   │
├──────────────────────────────────────────────────────────────────────────────┤
│ Ruby 内存系统（src/mem/ruby/）                                               │
│   ├── 详细缓存一致性/互连模型：
│   │   RubySystem、Sequencer、Controller、MessageBuffer、SM（状态机）等；     │
│   ├── 支持广播/目录/令牌/区域一致性等协议；                                   │
│   ├── 互连网络：Garnet（详细网络模型）/SimpleNetwork；                       │
│   ├── 协议用 SLICC（Specification Language including Cache Coherence）描述： │
│   │   .sm 状态机文件 → Python 实现的 SLICC 编译器 → C++ 状态机/SimObject；    │
│   ├── 适合缓存一致性/互连/多核扩展性研究；                                    │
│   └── 比 classic 慢、配置复杂；                                              │
├──────────────────────────────────────────────────────────────────────────────┤
│ 访存模式                                                                     │
│   ├── Atomic：立即返回 + 延迟估算（功能/预热）；                             │
│   ├── Timing：请求/响应异步事件，建模排队/竞争/延迟；                         │
│   └── Functional：调试/拷贝/检查，不推进时序；                               │
└──────────────────────────────────────────────────────────────────────────────┘
```

```text
内存系统的哲学
├── “内存不是黑盒”：gem5 把 cache 层次、一致性协议、互连、DRAM 控制器/
│   时序都作为可配置/可替换模型；
├── “两套模型并存”是历史合并（M5+GEMS）的结果，也是研究取舍：
│   classic 快而简单，Ruby 慢而详细；
├── “SLICC 作为领域 DSL”：把一致性协议写成状态机，由工具生成 C++，
│   让协议研究者不必手写大量样板代码，也保证协议与模拟器集成；
├── “DRAM 建模”：DRAMCtrl 等模型覆盖 DDR/LPDDR/GDDR/HBM 等时序/带宽/
│   刷新/功耗（具体支持随版本），用于内存系统研究；
└── 代价：Ruby/SLICC/协议配置复杂，模型验证困难；classic/Ruby 两套
    体系长期并存带来学习/维护成本（gem5 官方也把统一内存模型作为长期目标）。
```

### 6.6 模式、ISA、设备与工作负载

```text
两种模拟模式
├── SE（Syscall Emulation）：
│   ├── 只模拟用户程序 + 系统调用（src/kern/ 实现 syscall 仿真）；
│   ├── 不启动完整 OS/设备/固件；配置/启动快；
│   ├── 适合单程序/基准测试/微架构研究；
│   └── configs/example/se.py 等；
├── FS（Full System）：
│   ├── 模拟完整系统：CPU/内存/设备/中断/固件/内核/磁盘；
│   ├── 启动 Linux 等完整 OS；需要内核/磁盘镜像/固件；
│   ├── 适合系统软件/OS/虚拟化/多核/设备研究；
│   └── configs/example/fs.py、gem5 stdlib boards（ArmBoard/X86Board/RiscvBoard 等）；
└── 两者共享 CPU/内存/ISA 模型，区别在“是否模拟完整机器/OS”。
```

```text
ISA/设备/扩展
├── ISA：src/arch/<isa>/；官方 About 列 Alpha/ARM/SPARC/MIPS/POWER/RISC-V/x86；
│   具体可用 ISA/版本以 build_opts 为准；
├── 设备：src/dev/（中断控制器/定时器/串口/PCI/磁盘/网络/显示等）；
│   相比 QEMU，gem5 设备模型更偏研究/FS 启动 Linux，生产设备生态较弱；
├── 工作负载：System/Workload/Process（SE/FS）；m5 伪指令（m5.instantiate/
│   m5.simulate/m5.stats/m5.exit 等）与 guest 交互；
├── 扩展：
│   ├── SystemC 协同仿真（src/systemc/）；
│   ├── GPU 计算模型（src/gpu-compute/）；
│   ├── SST 集成（src/sst/）；
│   ├── 功耗/能量模型（power/energy domain、DVFS）；
│   └── 测试/回归（tests/、util/、system/）。
└── 哲学：gem5 是“研究平台”，不是“产品级虚拟机”；它优先保证可配置/
    可扩展/可观测，而不是设备全覆盖/启动任何 OS/生产性能。
```

### 6.7 观测、统计与构建

```text
统计/调试/追踪（gem5 的“研究可观测性”）
├── stats.txt：
│   ├── 层次化统计（SimObject 层级/命名空间）；
│   ├── 计数器/分布/直方图/带宽/延迟/命中率/流水线停顿等；
│   ├── m5.stats API / --outdir / stats 输出配置；
│   └── 是论文/设计空间探索的核心数据；
├── config.ini / config.json：
│   ├── 仿真结束输出实际配置（SimObject 图/参数/连接）；
│   └── 用于复现实验/审计配置；
├── debug flags / Dprintf：
│   ├── 编译期/运行期开启特定模块调试输出（--debug-flags=...）；
│   ├── 可配合 --debug-start/--debug-end 控制时间窗口；
│   └── 用于理解模型行为/定位 bug（不是生产级调试器）；
├── trace/probe：
│   ├── trace 捕获/回放（protobuf，src/proto/）；
│   ├── SimProbe/探针用于收集特定事件/生成弹性 trace（TraceCPU 输入）；
│   └── 用于详细分析/离线处理；
└── 哲学：gem5 的“观测”以“统计/事件/配置快照”为中心，服务于性能分析/
    研究复现，而不是交互式 OS 调试。
```

```text
构建系统
├── SCons（Python 构建工具）+ site_scons/ + build_opts/；
├── 命令：scons build/ALL/gem5.opt（所有 ISA）或 build/<ISA>/gem5.opt；
├── 构建产物：gem5.opt（优化）、gem5.fast（更快/少调试）、gem5.debug（调试）；
├── 依赖：C++ 编译器、Python、SCons、zlib、m4、protobuf（trace）；
├── 源码目录：src/（C++/Python/SimObject）、configs/、ext/、include/、
│   site_scons/、system/、tests/、util/、build_opts/、build_tools/；
├── 运行：gem5.opt <config.py> [--outdir=...]；内嵌 Python 解释器；
└── 工程代价：构建/链接 gem5.opt 较慢/占空间；Python/C++ 边界/SCons 配置
    对新手有门槛；但可扩展性和研究灵活性高。
```

### 6.8 gem5 的哲学代价

```text
优势
├── 微架构保真：O3CPU/MinorCPU/多种缓存/一致性/DRAM/互连/功耗模型；
├── 可配置/可扩展：SimObject + Python 配置 + Port + SLICC + SCons；
├── 多 ISA/多模式：SE/FS、多个 ISA、同构/异构多核；
├── 可观测/可复现：stats/config/debug/trace/probe；
├── 学术/工业生态广（2900+ 论文引用），模型/工具持续演进；
└── 开源 BSD-3-Clause，便于研究和集成。

代价
├── 慢：事件驱动+详细模型，仿真速度远低于 QEMU/Bochs（尤其 O3CPU/Ruby）；
├── 学习曲线陡：Python 配置/SimObject/EventQueue/Port/SLICC/SCons 概念多；
├── 模型验证难：模拟结果与真实硬件差异需要校准/验证；不同版本模型行为可能变化；
├── 设备/固件/OS 生态不如 QEMU：FS 启动 Linux 需要匹配的内核/镜像/设备；
├── 构建/运行资源消耗大；gem5.opt 体积大、编译慢；
├── Python/C++ 双语言边界/生成绑定/调试复杂；
├── Ruby/classic 两套内存系统并存，协议/配置复杂；
└── 不是生产虚拟化平台：没有 QEMU 的迁移/设备/virtio/云生态/性能。
```

---

## 7. 横向对比矩阵

### 7.1 定位与第一性原则

```text
对比项             QEMU                              Bochs                             gem5
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
本质               emulator + virtualizer             emulator（非 virtualizer）        simulator / modeling platform
第一性原则         速度+覆盖+兼容+可迁移             准确+受控+可观测+可移植           可配置+微架构保真+统计+可扩展
“机器”是什么       可运行真实软件的兼容契约           可控、可步进、可观察的 x86 PC     可参数化、可测量的组件/事件图
成功标准           能跑真实 OS/负载/多架构/可迁移     能准确/可控/可调试地模拟 x86 PC   能支持可信的性能/设计空间研究
谁为正确性负责     系统级/功能级兼容                  架构/设备行为准确                  模型与研究问题匹配/统计可信
用户               云/虚拟化/OS 开发/多架构 CI         OS/逆向/教学/旧软件/x86 验证       体系结构研究者/芯片/软件优化
```

### 7.2 时间与执行模型

```text
对比项             QEMU                              Bochs                             gem5
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
时间基准           墙钟 + 虚拟时钟 + icount + timer    指令计数/虚拟时钟 + slowdown      Tick/EventQueue/ClockDomain
执行方式           TCG 动态二进制翻译（TB/JIT）        C++ 解释执行 + 解码缓存           事件驱动模拟（CPU/内存/设备模型）
                   + KVM/Xen/HVF 等加速器              + 软浮点/指令族处理函数            （非 JIT；KVM CPU 仅快进）
指令处理           guest 基本块 → TCG IR → host 代码  逐条解码 → 内部指令表示 → 执行      ISA 语义 + CPU 微架构模型
时间确定性         默认受 host 调度/时钟影响；         较高（可 slowdown/固定 ips）；      虚拟时间确定（Tick 事件顺序），
                   icount/replay 可收敛               调试器可单步/控制                  host 时间不影响模拟时序
多核/并行          MTTCG 多 vCPU 线程/RR/icount       SMP CPU 对象/时间片/线程           EventQueue 多事件队列/多核模型
加速               KVM 等硬件虚拟化（近原生）         无 host 虚拟化；解释执行            无二进制翻译；KVM 快进辅助
```

### 7.3 抽象层次与保真度

```text
层次/保真度        QEMU                              Bochs                             gem5
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
ISA 语义           高（能运行真实 OS/应用）           高（x86 指令/特权/扩展）          高（多 ISA，SE/FS）
PC/设备行为        高覆盖（功能级）                   高覆盖（x86 经典 PC，自定义 BIOS） 中等（研究/FS 启动 Linux）
微架构/流水线      不建模（非周期精确）               不建模                            高（Minor/O3CPU 流水线）
缓存/一致性        不建模性能/一致性（仅功能 TLB）     不建模性能（cache/TLB 非性能模型） 高（classic/Ruby/SLICC/Garnet）
DRAM/互连          不建模时序/带宽                    不建模                            高（DRAMCtrl/Garnet）
功耗/能量          不建模                             不建模                            有（功耗/能量域/DVFS）
固件/OS 兼容       高（UEFI/ACPI/FDT/OpenSBI/GRUB...） 高（x86 BIOS/旧 OS）               中（FS 需匹配内核/镜像/设备）
迁移/快照          强（VMState/热迁移/postcopy）      有 save/restore（快照）            有限（checkpoint/恢复，非生产迁移）
```

### 7.4 模块化与扩展方式

```text
对比项             QEMU                              Bochs                             gem5
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
核心模块化机制     QOM 运行时对象模型 + qdev 设备     C++ 类层次 + 静态库 + 插件         SimObject + Python 配置 +
                   + MemoryRegion + QAPI/TCG 插件     + instrumentation 回调            EventQueue/Port + SLICC/SCons
扩展新设备         QOM 类型/qdev/总线/VMState         写 C++ 设备类/注册 IO/MMIO/IRQ    写 SimObject（Python+C++）
扩展新 ISA         target/<arch>/ + configs/targets  不支持（仅 x86）                    src/arch/<isa>/ + CPU/内存复用
扩展新 CPU 模型    加速器/T CG/目标定制（非周期模型）  CPU 型号/指令族/CPUDB              新 SimObject CPU/流水线模型
扩展新协议/内存    不适用（功能级）                   不适用                             新 Cache/Ruby/SLICC 协议/DRAM
扩展新控制面       QAPI schema/JSON → 生成 C 代码      .bochsrc/调试器命令/插件           Python m5 API/SimObject/探针
配置方式           CLI/QemuOpts + QMP/QOM 属性         .bochsrc 文本 + configure 选项     Python 配置脚本（编程式）
```

### 7.5 配置、控制与可观测性

```text
对比项             QEMU                              Bochs                             gem5
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
机器描述           CLI/-machine/-device + QOM 属性     .bochsrc 文本（cpu/memory/device） Python 脚本实例化 SimObject 图
配置期/运行期      构建期目标/特性 + 运行期 CLI/QMP   构建期 configure + 运行期 .bochsrc 构建期 SCons + 运行期 Python 配置
控制面             QMP（JSON）/HMP/QAPI、Monitor     内置调试器/命令、GDB stub           m5 API、配置脚本、--outdir
调试               gdbstub（远程）、QMP、trace/plugin 内置命令行/GUI 调试器、GDB stub、   debug flags/Dprintf、trace/probe、
                   replay、dump-guest-memory          instrument 回调、参数树、快照        stats、config 快照
观测重点           运行/管理/迁移/设备/性能概览       指令级/设备级/寄存器/内存/OS 启动    微架构统计/缓存/流水线/DRAM/功耗
可编程扩展         TCG plugin、QAPI 命令、trace 后端   instrument 回调、插件、源码修改      SimObject/探针/SLICC/SystemC
```

### 7.6 性能、适用场景与代价

```text
对比项             QEMU                              Bochs                             gem5
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
速度               快（TCG JIT/MTTCG；KVM 近原生）     慢（解释执行）                     很慢（事件+微架构模型；O3/Ruby 更慢）
典型场景           虚拟化/云/OS 开发/多架构 CI/设备     OS/bootloader/逆向/旧软件/教学/     体系结构研究/缓存一致性/流水线/
                   模拟/迁移/用户态跨架构运行          x86 指令级验证                     DRAM/互连/功耗/设计空间探索
不适合             周期精确微架构/缓存一致性研究       多 ISA/微架构性能/生产虚拟化        生产虚拟化/快速运行真实负载/
                                                                                         设备全覆盖/云迁移
主要代价           设备/TCG/迁移/并发/安全复杂；       慢/单 ISA/无微架构/设备现代性弱     慢/学习曲线/模型验证/非生产
                   非周期精确/默认非确定性
```

### 7.7 许可证、治理与生态

```text
对比项             QEMU                              Bochs                             gem5
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
许可证             GPLv2（部分组件宽松许可）          LGPL                              BSD-3-Clause
治理/社区          广泛社区/厂商/发行版/云生态        小型核心团队/长期维护/学术/OS 社区  学术界+工业界联盟/研究社区
生态位置           生产虚拟化/多架构模拟事实标准        x86 PC 参考/教学/逆向/OS 开发工具   体系结构研究平台/论文工具
兼容性资产         机器类型/设备模型/virtio/迁移/固件  x86 PC 兼容/BIOS/VBE/调试器/插桩    多 ISA/CPU/内存模型/统计/研究脚本
```

### 7.8 复杂度分配矩阵

```text
复杂度来源          QEMU                              Bochs                             gem5
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
指令/ISA            多 guest 前端/TCG 翻译             单 ISA 但 x86 全指令族/扩展        多 ISA 语义 + CPU 模型解耦
执行/时序           TB 缓存/链化/MTTCG/icount/replay   解释循环/解码缓存/lazy flags        事件队列/时钟域/流水线模型
设备/平台           大量设备/总线/固件/virtio/块/网络  完整 x86 PC 设备/BIOS/GUI           研究设备/FS 启动 Linux
内存/缓存           功能 TLB/MMIO/地址空间/IOMMU        物理内存/分页/MMIO（非性能模型）    classic/Ruby 缓存/一致性/DRAM/互连
控制/管理           QAPI/QMP/迁移/监控/沙箱             .bochsrc/调试器/插件                 Python 配置/SimObject/统计/探针
构建/配置           configure+meson/ninja 多目标矩阵    configure+make/libtool 特性开关     SCons/Python/C++ 绑定/多 ISA 构建
```

### 7.9 “一条指令的生命周期”对比

```text
QEMU（TCG，system-mode）
  guest PC
    → cpu_exec_loop → tb_lookup（jmp cache/QHT）
    → 未命中：tb_gen_code → translator_loop → target/<arch>/translate.c
        → TCG IR → tcg_gen_code → host 机器码（TB）
    → cpu_loop_exec_tb 跳转执行 host 代码
    → 访存：CPUTLBEntry 快路径 / MMIO 慢路径 → MemoryRegionOps
    → TB 退出（跳转/异常/中断）→ 回到 cpu_exec_loop
    → 可选：icount/replay/plugin 插桩；GDB/QMP 外部观测

Bochs（解释执行，PC 模拟）
  guest PC
    → 取指/查 icache（未命中则解码 x86 变长指令为内部表示）
    → 执行对应 C++ 指令族处理函数（读寄存器/内存/更新 lazy flags）
    → 访存：memory/ + 分页/TLB → 物理内存 或 iodev MMIO/PIO
    → 设备/中断/定时器按虚拟时间推进
    → 调试器/插桩钩子（若启用）：断点/单步/回调/日志
    → 下一条指令；慢但可控/可观察

gem5（离散事件，微架构模型）
  Python 配置脚本实例化 SimObject 图（System/CPU/Cache/Mem/Device）
    → m5.instantiate() → m5.simulate()
    → EventQueue 取最早事件（Tick）：
        CPU tick/流水线阶段事件（fetch/decode/rename/iew/commit...）
        → ISA StaticInst/ExecContext 执行语义
        → 访存：RequestPort 发 Request/Packet
        → Cache/内存/Ruby/DRAM 模型按事件推进，响应事件返回
        → commit/更新 stats
    → 直到 max_ticks/exit 事件；输出 stats.txt/config.ini
    → 速度慢，但能给出微架构/内存/功耗统计
```

---

---

## 8. 哲学光谱与设计张力

### 8.1 运行 vs 理解 vs 控制：三种“机器关系”

```text
QEMU：机器是“运行环境”
├── 用户关心：我的 OS/应用/驱动/固件能不能跑起来、跑得够快、能不能迁移；
├── 模拟器的内部状态是手段，不是目的；精度服务于“跑对”；
├── 因此 QEMU 愿意用 JIT（TCG）、硬件加速（KVM）、近似设备模型、
│   宽松时序/缓存模型来换速度与覆盖；
└── 典型成功指标：Linux/systemd 启动、UEFI/OpenSBI/GRUB、virtio、热迁移、
    多架构 CI。

Bochs：机器是“可控实验对象”
├── 用户关心：每条指令/每次设备访问发生了什么、能否停下/单步/改寄存器/
│   看内存/看设备/插桩；
├── 模拟器必须“透明”：解释执行、可步进、可插桩、可保存快照；
├── 因此 Bochs 愿意牺牲速度，坚持纯软件解释、完整 PC 模型、内置调试器；
└── 典型成功指标：能调试 bootloader/OS 启动、观察实模式/保护模式切换、
    复现旧软件行为、教学演示、逆向分析。

gem5：机器是“可测量模型”
├── 用户关心：不同流水线/缓存/一致性/DRAM/互连/功耗设计对性能的影响，
│   实验是否可配置、可统计、可复现；
├── 模拟器是“假设检验工具”，模型保真度与研究问题匹配即可；
├── 因此 gem5 提供多种 CPU/内存模型、Python 配置、stats/debug/trace，
│   接受慢仿真与学习成本；
└── 典型成功指标：能产出可信的 cache 命中率/CPI/带宽/能耗统计，
    支持设计空间探索与论文复现。
```

### 8.2 真实时间 vs 虚拟时间

```text
三种时间观
├── QEMU：混合时间
│   ├── 默认跟随 host 墙钟（定时器/中断/设备），vCPU 并行执行；
│   ├── icount 用“虚拟指令计数”替代墙钟，record/replay 做确定性回放；
│   ├── KVM 模式下 guest 时间接近 host 真实时间；
│   └── 时间语义服务于“真实软件运行/迁移/调试”，不是周期精确。
├── Bochs：指令驱动虚拟时间
│   ├── 以解释执行的指令数/虚拟时钟推进设备/定时器；
│   ├── `ips`/`slowdown`/`clock` 选项控制速度/同步；
│   ├── 单线程解释执行，调试器可精确停在指令边界；
│   └── 时间语义服务于“可控/可复现/可调试”。
└── gem5：离散事件虚拟时间
    ├── Tick/EventQueue/ClockDomain 定义虚拟时间；
    ├── 事件按 Tick 排序处理，host 时间与仿真时间解耦；
    ├── 多核/多时钟域/异步事件由事件队列调度；
    └── 时间语义服务于“微架构时序/性能统计”。
```

```text
设计后果
├── QEMU 可以“快”，但默认不一定“确定”（host 调度/时钟影响）；
├── Bochs 可以“确定/可步进”，但慢；适合调试/教学/验证；
├── gem5 可以“可测量/可复现实验”，但最慢；适合研究；
└── 没有一种时间模型能同时满足“快/真实/确定/可测”，这是三者分化的根源。
```

### 8.3 通用平台 vs 单机参考 vs 研究框架

```text
QEMU：通用平台
├── 多 guest ISA、多 host 架构、多机器/设备、多加速器；
├── 以 QOM/qdev/MemoryRegion/QAPI/VMState 为统一骨架；
├── 追求“覆盖广 + 生产可用 + 可迁移”；
└── 代价：子系统多/复杂度高/设备模型维护重。

Bochs：单机参考
├── 单 ISA（x86/x86-64）但完整 PC 平台；
├── 以 C++ 类/静态库/插件/调试器/instrument 为骨架；
├── 追求“x86 行为准确 + 可控 + 可移植”；
└── 代价：单 ISA/慢/无微架构模型/设备现代性弱。

gem5：研究框架
├── 多 ISA、多 CPU/内存模型、SE/FS；
├── 以 SimObject/Python/EventQueue/Port/SLICC 为骨架；
├── 追求“可配置 + 微架构保真 + 统计 + 可扩展”；
└── 代价：慢/学习曲线/模型验证/非生产。
```

### 8.4 性能-精度-可配置性三角

```text
                    精度/保真度
                         ▲
                         │
                       gem5（微架构/缓存/DRAM 详细模型）
                         │
       Bochs（架构/设备准确，非微架构）  QEMU（功能/系统兼容，速度快）
                         │
      ───────────────────┴───────────────────► 速度/覆盖
                         │
                 可配置性/可观测性（gem5 最强；Bochs 调试/插桩强；QEMU 管理/迁移强）
```

```text
三者的取舍
├── QEMU：速度/覆盖优先，精度“够用即可”；用 JIT/加速器换性能，用设备模型
│   换兼容；代价是微架构精度/确定性不足。
├── Bochs：可控/可观测/可移植优先，速度主动牺牲；用解释执行/调试器/插桩
│   换透明性；代价是慢/单 ISA/无微架构模型。
├── gem5：保真度/可配置优先，速度/易用性牺牲；用事件驱动/多模型/Python 配置
│   换研究能力；代价是慢/学习曲线/验证成本。
└── 三者不是同一赛道：QEMU 与 Bochs 更接近“模拟器/虚拟化”，gem5 是“体系结构
    建模平台”；把它们放在同一性能排行榜没有意义。
```

### 8.5 兼容性、可迁移性与可复现性

```text
QEMU 的兼容/迁移资产
├── 机器类型/compat 属性/设备版本：旧 guest/旧驱动可继续运行；
├── VMState/迁移：CPU/内存/设备/块/网络状态可保存/恢复/热迁移；
├── 固件/平台标准：UEFI/ACPI/FDT/OpenSBI/GRUB/virtio；
└── 生态：云/发行版/CI 广泛使用，兼容性经过大量真实负载验证。

Bochs 的兼容/可复现资产
├── x86 PC 兼容：自定义 BIOS/VGA BIOS/VBE/ISA/PCI/ACPI/HPET...
├── CPU 型号/CPUID/指令扩展可配置，覆盖 386→x86-64；
├── 解释执行 + 虚拟时钟 + 调试器/快照，行为可控/可复现；
└── 生态：OS 开发/教学/逆向/旧软件；不是云/生产虚拟化生态。

gem5 的兼容/可复现资产
├── 研究复现：Python 配置脚本 + config.ini/json + stats.txt + 版本化模型；
├── 多 ISA/多 CPU/多内存模型，支持设计空间探索；
├── 开源 BSD-3，学术界/工业界共享模型/工具；
└── 代价：与真实硬件/软件生态的兼容性不是首要目标（设备/固件/OS 支持有限）。
```

### 8.6 抽象泄漏与失败模式

```text
系统        失败模式/抽象泄漏                                 后果/典型场景
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
QEMU        TCG/KVM 行为差异（指令/内存序/异常/调试）          同一 guest 在两种模式下行为/性能不同，需分别测试
            设备模型功能级近似（时序/边界/错误行为）             guest 驱动在真实硬件正常但 QEMU 异常/反之
            非确定性（host 调度/时钟）                          难复现并发/时序 bug；需 icount/replay
            迁移兼容/设备版本/机器类型维护                     旧 VM 迁移到新 QEMU 需要 compat 属性
            设备/控制面安全面大                                 不可信 guest/管理端攻击面；需沙箱/权限分离
Bochs       解释执行慢                                          大 OS/长启动/大规模测试耗时长
            单 ISA（x86）                                       不能模拟 ARM/RISC-V/LoongArch/Linx
            无微架构/性能模型                                  不能研究流水线/缓存一致性/DRAM/功耗
            cache/TLB 构造非真实性能模型                       缓存/TLB 行为可能与硬件不同（OSDev 社区观察）
            x86 指令集/设备/BIOS 维护量大                       新指令/新平台支持滞后；正确性回归压力
            host 时间/ips/slowdown 与真实时间不完全一致         实时性/精确计时实验受限
gem5        事件驱动+详细模型慢                                  长负载/多核/Ruby 仿真耗时巨大
            学习曲线陡（Python/SimObject/Port/SLICC/SCons）      新用户上手成本高
            模型验证难（与真实硬件差异）                        统计结果需校准/验证，不能盲信
            ISA/设备/固件/OS 完整性有限                         FS 启动需匹配内核/镜像/设备；新 ISA/设备支持成本高
            Ruby/classic 两套内存系统并存                       配置/理解/维护复杂
            版本/模型漂移                                       论文复现/跨版本比较需固定版本/配置
```

### 8.7 为什么不是替代关系：组合使用

```text
三者是互补工具，而不是互相替代：
├── QEMU：功能/系统集成/多架构启动/虚拟化/CI/迁移；
│   → 在 LFS 五目标中负责“让系统跑起来/可测试/可调试/可镜像验证”。
├── Bochs：x86 指令级/设备级/启动过程的可控调试与插桩；
│   → 适合分析 x86 bootloader/实模式/保护模式/中断/设备交互；
│   → 也可作为 QEMU x86 功能差异的对照参考。
├── gem5：微架构/缓存一致性/DRAM/互连/功耗研究；
│   → 适合研究“为什么慢/新设计能提升多少/缓存协议是否正确”；
│   → 不适合作为 LFS 启动/日常运行平台。
└── 组合示例：
    1) 用 QEMU 快速启动/功能验证 → 用 Bochs 对 x86 启动关键路径做指令级
       断点/插桩 → 用 gem5 对热点/微架构做性能建模；
    2) 用 QEMU 做多架构功能回归，用 gem5 做特定 ISA 的微架构设计空间探索；
    3) 用 Bochs 调试器/插桩理解 x86 指令语义，用 QEMU 的 x86 设备/固件
       兼容性验证真实 OS 启动；
    4) 用 QEMU 的 icount/replay 做确定性复现，用 gem5 的 stats 做性能归因。
```

---

## 9. 与本工作区（LFS 五目标 / Linx64）的关联

### 9.1 为什么 LFS 五目标选择 QEMU，而不是 Bochs/gem5

```text
LFS 五目标对模拟器的需求
├── 五目标：x86_64 / aarch64 / riscv64 / loongarch64 / linx64；
├── 需要全系统启动：
│   ├── x86_64：Q35 + OVMF + GRUB + ext4；
│   ├── aarch64：virt + AAVMF + GRUB + ext4；
│   ├── riscv64：virt + OpenSBI + EDK2 UEFI + GRUB + ext4；
│   ├── loongarch64：virt + EDK2 LoongArch64 + GRUB + EFI stub + ext4；
│   └── linx64：patched QEMU virt + 内置 MBR 磁盘引导 ROM + FDT + ext4；
├── 需要设备/后端：UART/virtio-mmio/virtio-blk/virtio-net/PCI/ACPI/FDT/
│   块镜像/网络/serial/gdbstub；
├── 需要用户态模拟：qemu-<target> 运行交叉编译的用户程序/测试；
├── 需要可调试/可脚本化：gdbstub、QMP/HMP、日志、退出码、快照；
└── 需要与构建系统集成：configure/meson 目标矩阵、稳定的 CLI/机器名。
```

```text
三者满足度对照
需求                         QEMU                    Bochs                  gem5
────────────────────────────────────────────────────────────────────────────────────────────────────
多 guest ISA（五目标）        支持（多 target）        不支持（仅 x86）        支持多 ISA，但 Linx 不在其列
完整机器/固件/UEFI/ACPI/FDT   支持（五目标启动）        仅 x86 PC/BIOS          有限（FS 需匹配内核/设备）
virtio/PCI/块/网络/串口       丰富                      x86 经典 PC 设备为主     研究设备，生产生态弱
用户态模拟                    linux-user/bsd-user      无                        SE 模式（模拟 CPU/内存）
gdbstub/调试                  gdbstub + QMP/trace      内置调试器/GDB stub      debug flags/stats（非交互 OS 调试）
速度/CI 可用性                快（TCG/MTTCG/KVM）       慢                       很慢
可迁移/快照                   强（VMState/迁移）        有 save/restore          checkpoint 有限
工作区源码/补丁               有（10.2.50 + Linx 补丁）  无                       无
结论                          选择                      仅 x86 参考              研究用途，不替代
```

```text
工作区 QEMU 证据
├── 源码：src/targets/linx64/qemu-linx/（VERSION=10.2.50）
├── 构建产物：
│   build/targets/linx64/host/qemu-system-gtk/qemu-system-linx64（45,059,056 B）
│   build/targets/linx64/host/qemu-static/qemu-linx64（26,341,672 B）
├── 目标配置：configs/targets/linx64-softmmu.mak（TARGET_ARCH=linx64、
│   TARGET_BASE_ARCH=linx、TARGET_LONG_BITS=64、TARGET_XML_FILES=...）
├── Linx 目标：target/linx/{translate.c,cpu.c,cpu.h,helper.c,gdbstub.c,...}
│   hw/linx/virt.c（UART/exit/virtio-mmio/FDT/loader/MBR 磁盘引导）
├── 文档：docs/qemu-architecture.md、docs/qemu-linx64-device-programmable-
│   structures.md、docs/qemu-linx64-mbr-disk-boot.md、docs/qemu-x86_64-*.md 等
└── 结论：QEMU 是工作区五目标 LFS 的唯一可行全系统/多架构平台；
    Bochs 只能覆盖 x86 子集，gem5 不是生产全系统平台且不含 Linx 支持。
```

### 9.2 Bochs 在 QEMU/工作区中的“影子”：参考实现变成兼容标准

```text
工作区 QEMU 源码中与 Bochs 直接相关的兼容资产
├── include/hw/display/bochs-vbe.h：
│   Bochs VESA BIOS Extension（VBE）寄存器接口定义；
├── hw/display/vga.c / hw/display/vga-pci.c / hw/display/bochs-display.c：
│   QEMU 实现 Bochs VBE 接口（PCI VGA 的 Bochs dispi 区域等）；
├── block/bochs.c：
│   QEMU 块层支持 Bochs 磁盘镜像格式（“growing” 类型只读等）；
├── include/hw/acpi/aml-build.h：
│   ACPI_BUILD_APPNAME6 "BOCHS "、ACPI_BUILD_APPNAME8 "BXPC    "；
└── docs/qemu-x86_64-device-programmable-structures.md：
    QEMU x86_64 的 ACPI 表 OEM "BOCHS "/"BXPC"，VGA 的 Bochs VBE
    索引/数据端口 0x1CE/0x1CF、MMIO 0x500 区域等实测/源码记录。
```

```text
哲学解读
├── Bochs 作为 x86 PC 参考实现，定义了若干“事实接口”：
│   Bochs VBE、Bochs BIOS/ACPI 标识、Bochs 磁盘镜像格式；
├── QEMU 为了让真实 guest 驱动/固件/工具工作，选择兼容这些接口；
├── 这说明：模拟器不只是“实现规范”，还会创造/沉淀兼容约定；
│   参考实现的接口可能比规范更早成为生态事实标准；
└── 也说明 QEMU 与 Bochs 并非纯竞争：QEMU 的 x86 兼容性部分继承了
    Bochs/SeaBIOS 生态的历史地层（如 ACPI OEM 标识、VBE 接口）。
```

### 9.3 gem5 在本工作区的位置：研究工具，而非 LFS 运行平台

```text
gem5 与工作区的关系
├── 工作区未保留 gem5 源码/构建脚本；LFS 五目标不使用 gem5；
├── gem5 当前公开 ISA 列表不含 LinxISA（Alpha/ARM/SPARC/MIPS/POWER/
│   RISC-V/x86；具体以 build_opts 为准）；若要用 gem5 研究 Linx 微架构，
│   需要新增 src/arch/linx/（指令语义/寄存器/异常/页表/系统调用）与配置；
├── gem5 的定位是体系结构研究/性能建模，不是 LFS 构建/启动/CI 的运行时；
└── 但 gem5 的方法论对 Linx 有借鉴意义：
    ├── 用 SimObject/Python 配置做设计空间探索；
    ├── 用 stats/debug/trace 做性能归因；
    ├── 用多 CPU 模型（Atomic/Timing/Minor/O3/Trace/KVM）做精度-速度权衡；
    └── 用事件驱动/端口/时钟域把“功能”和“时序”解耦。
```

```text
如果要在 Linx 上做微架构研究（假设性建议，不在当前工作区范围）
├── 先有功能级模型（QEMU 已提供 TCG 功能执行 + Linx ISA/设备/启动）；
├── 若要 gem5 级微架构研究，需要：
│   ├── gem5 src/arch/linx/：ISA 解码/语义/寄存器/异常/页表/系统调用；
│   ├── 配置脚本：CPU 模型（Atomic/Timing/Minor/O3）+ 缓存/内存模型；
│   ├── 工作负载：SE 模式基准或 FS 模式 Linux（需要内核/设备支持）；
│   └── 校准/验证：与 QEMU/真实硬件/硬件模型对比；
├── 这是“从功能模拟到性能建模”的跨越：工作量远大于 QEMU 目标适配；
└── 更现实的组合：QEMU 负责功能/启动/调试，gem5（或自研 trace 模型）
    负责性能研究；两者通过 trace/工作负载/配置对齐。
```

### 9.4 组合使用建议（面向不同问题）

```text
问题/任务                                     推荐工具与用法
──────────────────────────────────────────────────────────────────────────────────────────────────────
“LFS 五目标能不能启动/跑 systemd/内核自测”     QEMU（system-mode + 对应机器/固件/根盘）
“Linx 用户态程序/交叉编译产物能否运行”         QEMU linux-user（qemu-linx64）
“x86 bootloader/实模式/保护模式/中断调试”       Bochs 内置调试器/GUI 调试器/GDB stub/插桩
“x86 旧软件/驱动/设备行为复现”                 Bochs（完整 PC 模型/自定义 BIOS/VBE）
“x86 指令/设备行为与 QEMU 对比”                QEMU vs Bochs 差分测试/双跑
“缓存一致性/流水线/DRAM/互连/功耗研究”          gem5（O3/Minor/Timing + classic/Ruby/Garnet）
“快速功能预热 + 详细性能模拟”                   gem5 AtomicSimpleCPU/KVM 快进 + O3/Ruby 细节
“VM 迁移/快照/云管理/QMP 控制”                  QEMU（VMState/Migration/QMP）
“确定性回放/复现并发 bug”                       QEMU icount/record-replay（或 Bochs 单步/快照）
“教学：x86 架构/PC 硬件/OS 启动”                Bochs（调试器/插桩/可视状态） + QEMU（快速运行）
“论文/设计空间探索/统计复现”                    gem5（Python 配置 + stats.txt/config.ini/json）
```

---

## 10. 结论

### 10.1 三者不可替代的原因

```text
QEMU 不可替代：
├── 多架构/多机器/多设备/固件/用户态/迁移/云生态的组合，目前没有第二个
│   开源项目同时覆盖得如此完整；
├── LFS 五目标（含 Linx64）的全系统/用户态运行依赖 QEMU 的机器/设备/固件/
│   gdbstub/块/网络/显示等完整链路；
└── 它是“生产级虚拟化 + 跨架构模拟”的统一平台。

Bochs 不可替代：
├── 纯 C++ 解释执行、跨 host 可移植、不依赖硬件虚拟化的 x86 PC 参考实现；
├── 内置调试器/GUI 调试器/插桩/插件/参数树/快照，提供“玻璃盒”级可控性；
├── 在 OS/bootloader 开发、旧软件、逆向、教学、x86 指令级验证中有独特价值；
└── 它的 VBE/BIOS/磁盘镜像等接口还成为 QEMU 等生态兼容的事实标准。

gem5 不可替代：
├── 模块化 SimObject/事件驱动/Python 配置 + 多 CPU/内存/一致性/DRAM/功耗
│   模型，是体系结构研究/设计空间探索的标准平台之一；
├── Ruby/SLICC/Garnet/classic/O3/Minor/Trace/KVM 等模型谱系覆盖从功能到
│   微架构的多种保真度；
└── 提供 stats/config/debug/trace 等研究可观测性，支撑论文/实验复现。
```

### 10.2 选择建议（按问题而非按“强弱”）

```text
如果你的问题是：
├── “让真实 OS/固件/驱动在模拟器里正确运行，且要快/可迁移/多架构”
│   → QEMU。
├── “深入理解/控制 x86 指令、启动过程、设备交互，需要逐条指令/设备状态可观察”
│   → Bochs。
├── “评估 CPU 流水线/缓存一致性/DRAM/互连/功耗设计，需要可配置模型和统计”
│   → gem5。
├── “既要快速功能验证又要微架构性能分析”
│   → 组合：QEMU 功能/启动/快进 + gem5 微架构/统计（或 gem5 KVM/Atomic 快进
│     + O3/Ruby 细节），并对齐工作负载/配置。
└── “做 x86 兼容性/行为差分验证”
    → QEMU + Bochs 双跑；用 Bochs 调试器定位指令级差异，用 QEMU 验证完整
      OS/设备/固件兼容性。
```

### 10.3 最终结论

```text
QEMU、Bochs、gem5 代表三种不同的“用软件表示机器”的哲学：
├── QEMU 把机器做成“可运行真实软件的兼容契约”：速度/覆盖/兼容/可迁移优先，
│   用 TCG + KVM + QOM/qdev/MemoryRegion/QAPI/VMState 把“执行、设备、控制、
│   迁移”统一起来；代价是非周期精确、设备模型近似、并发/安全/维护复杂。
├── Bochs 把机器做成“可控、可观测、可移植的 x86 PC 参考实现”：解释执行 +
│   完整 PC + 自定义 BIOS + 内置调试器/插桩；以速度为代价换取透明/确定/
│   可调试；代价是单 ISA、慢、无微架构模型。
└── gem5 把机器做成“可配置、可测量的离散事件模型”：SimObject + Python 配置 +
│   EventQueue/Port + 多 CPU/内存/一致性/DRAM 模型 + stats/debug/trace；
│   以仿真速度/学习成本换取微架构保真与设计空间探索能力；不是生产虚拟化。

在工程选择上，三者不是替代关系：
├── QEMU 是 LFS 五目标/多架构系统集成与虚拟化的底座；
├── Bochs 是 x86 参考/调试/插桩/教学的“玻璃盒”；
├── gem5 是微架构/缓存/DRAM/功耗研究的“可测量模型平台”；
└── 理解它们的差异，关键是看它们对“机器、时间、精度、可观测性、可迁移性”
    的第一性选择——而不是比较谁的模拟速度更快或支持功能更多。
```

---

## 11. 证据与源码索引

### 11.1 路径/资料表

```text
领域/对象              路径/来源                                              说明
──────────────────────────────────────────────────────────────────────────────────────────────────────
QEMU 工作区源码         src/targets/linx64/qemu-linx/                           QEMU 10.2.50（VERSION）
QEMU 版本/许可          src/targets/linx64/qemu-linx/VERSION、COPYING           10.2.50；GPLv2
QEMU 入口/主循环        system/main.c、system/vl.c、system/runstate.c、          qemu_init/qemu_main_loop/
                        system/cpus.c                                           RunState/vCPU 线程
QEMU QOM/qdev/Machine   qom/object.c、include/qom/object.h、hw/core/qdev.c、     Object/TypeInfo/DeviceState/
                        hw/core/machine.c、include/hw/core/boards.h             MachineClass/MachineState
QEMU 内存               system/memory.c、system/physmem.c、                     MemoryRegion/AddressSpace/
                        include/system/memory.h、include/system/ramblock.h       FlatView/CPUTLBEntry/RAMBlock
QEMU TCG/CPU            accel/tcg/cpu-exec.c、translate-all.c、translator.c、   TB 生成/查找/链化/cpu_exec/
                        tcg/tcg.c、tcg/region.c、include/tcg/tcg.h               TCG IR/主机后端/中断异常
QEMU 目标               target/linx/{translate.c,cpu.c,cpu.h,helper.c,gdbstub.c} Linx TCG/CPU/helper/gdbstub
QEMU Linx 机器          hw/linx/virt.c、hw/linx/meson.build、hw/linx/Kconfig    UART/exit/virtio-mmio/FDT/loader
QEMU 设备/块/字符/网络  hw/、block/、chardev/、net/、hw/virtio/                  QOM/qdev 设备、BlockBackend、
                                                                                 CharFrontend、NetClientState、VirtIO
QEMU 控制/迁移/调试     qapi/、monitor/、migration/、gdbstub/、trace/、replay/   QMP/HMP、VMState/迁移、gdbstub、
                                                                                 trace、plugin、record/replay
QEMU 构建               configure、meson.build、configs/targets/*.mak            configure+meson+ninja 目标矩阵
QEMU 工作区文档         docs/qemu-architecture.md、docs/qemu-linx64-*.md、       QEMU 架构/设备/启动链源码分析
                        docs/qemu-{x86_64,aarch64,riscv64,loongarch64}-*.md
Bochs 官方站点          https://bochs.sourceforge.io/                           “portable IA-32 (x86) PC emulator”
Bochs 官方 README       github.com/bochs-emu/Bochs（bochs/README）              “emulator - not virtualization software”
Bochs CHANGES           github.com/bochs-emu/Bochs（bochs/CHANGES）             3.0/3.1 CPU/softfloat3e/调试器变化
Bochs 源码结构          github.com/bochs-emu/Bochs/tree/REL_3_1_FINAL/bochs     cpu/、memory/、iodev/、gui/、bios/、
                                                                                 bx_debug/、instrument/、plugin.cc、
                                                                                 gdbstub.cc、config.cc、pc_system.cc
Bochs 用户手册          bochs.sourceforge.io/doc/docbook/user/                  .bochsrc/configure 选项/调试器/设备
Bochs 调试/插桩          bx_debug/、instrument/、gdbstub.cc、bxdisasm.cc         内置/GUI 调试器、插桩回调、GDB stub
gem5 官方站点           https://www.gem5.org/                                   “modular platform for computer-system
                                                                                 architecture research”
gem5 README             github.com/gem5/gem5（README.md）                        src/ 目录/SCons/ISAs/构建
gem5 源码结构           src/{arch,base,cpu,dev,kern,mem,python,sim,proto,...}   ISA/CPU/内存/设备/事件/配置
gem5 官方文档           gem5.org/documentation/、Learning gem5                   SimObject/EventQueue/CPU models/
                                                                                 Ruby/SLICC/stats
gem5 许可               github.com/gem5/gem5（LICENSE）                          BSD-3-Clause
工作区 Bochs 兼容资产   QEMU include/hw/display/bochs-vbe.h、                   Bochs VBE/ACPI OEM/磁盘格式
                        hw/display/vga.c、hw/display/bochs-display.c、block/bochs.c、
                        include/hw/acpi/aml-build.h（BOCHS/BXPC）
工作区 QEMU 产物        build/targets/linx64/host/qemu-system-gtk/               qemu-system-linx64（45,059,056 B）
                        build/targets/linx64/host/qemu-static/                   qemu-linx64（26,341,672 B）
```

### 11.2 关键数字/事实汇总

```text
数字/事实                         值/内容                                     来源
──────────────────────────────────────────────────────────────────────────────────────────────────────
QEMU 版本                         10.2.50                                     qemu-linx/VERSION
QEMU 系统态二进制                 qemu-system-linx64，45,059,056 B             build/targets/linx64/host/qemu-system-gtk/
QEMU 用户态二进制                 qemu-linx64，26,341,672 B                    build/targets/linx64/host/qemu-static/
QEMU TB jmp cache                 4096 项（TB_JMP_CACHE_BITS=12）              docs/qemu-architecture.md / tb-jmp-cache.h
QEMU 主要模式                     system(softmmu) + user(linux-user/bsd-user)  docs/qemu-architecture.md
QEMU 主要加速器                   TCG/KVM/Xen/HVF/MSHV/qtest                   accel/
Bochs 版本                        3.1（官方当前，2026-08）                      bochs.sourceforge.io / README
Bochs 许可                        LGPL                                        bochs/README
Bochs 3.0 变化                    调试器默认包含；集成 softfloat3e；新指令     bochs/CHANGES
Bochs 源码核心目录                cpu/、memory/、iodev/、gui/、bios/、        bochs/ 源码树
                                  bx_debug/、instrument/、plugin.cc、gdbstub.cc
Bochs CPU 执行方式                纯 C++ 解释执行（非 JIT/非 host 虚拟化）      README/公开资料
gem5 许可                         BSD-3-Clause                                gem5 LICENSE
gem5 起源                         M5（Michigan）+ GEMS（Wisconsin）2011 合并    gem5 About
gem5 构建                         SCons；build/ALL/gem5.opt；多 ISA build_opts  gem5 README
gem5 ISA（官方 About）            Alpha/ARM/SPARC/MIPS/POWER/RISC-V/x86         gem5 About/README
gem5 CPU 模型                     AtomicSimple/TimingSimple/Minor/O3/          gem5 官方文档
                                  Trace/KVM
gem5 内存系统                     classic（简化 MOESI） + Ruby（SLICC/Garnet） gem5 文档/Learning gem5
gem5 模式                         SE（syscall emulation）+ FS（full system）   gem5 README/文档
gem5 统计/配置                    stats.txt、config.ini、config.json           gem5 运行输出
工作区 Bochs 兼容证据             Bochs VBE/ACPI "BOCHS "/"BXPC"/bochs 镜像     QEMU 源码（见 11.1）
```

### 11.3 建议阅读顺序

```text
1) 先建立“三种机器观”：
   本文件 §0、§1、§8、§10；
2) 读 QEMU（工作区有源码，可深入）：
   docs/qemu-architecture.md（§1 总体/§4 内存/§5 TCG/§6 设备/§9 控制面/§10 构建）
   → src/targets/linx64/qemu-linx/{system/vl.c, qom/object.c, hw/core/qdev.c,
     accel/tcg/cpu-exec.c, accel/tcg/translator.c, tcg/tcg.c,
     target/linx/translate.c, hw/linx/virt.c, qapi/, migration/, gdbstub/}
   → 本文件 §4；
3) 读 Bochs（公开源码/文档）：
   bochs/README、CHANGES、.bochsrc、doc/docbook/user/
   → bochs/{cpu/, memory/, iodev/, gui/, bios/, bx_debug/, instrument/,
     pc_system.cc, config.cc, gdbstub.cc, plugin.cc}
   → 本文件 §5；
4) 读 gem5（公开源码/文档）：
   gem5 README/About、Learning gem5（SimObject/EventQueue/CPU models/Ruby）
   → src/{sim/, python/m5/, cpu/, mem/, arch/, dev/, kern/}、configs/、build_opts/
   → 本文件 §6；
5) 回到对比与选择：
   本文件 §7（横向矩阵）、§9（工作区关联）、§10（结论）、§11（索引）。
```

---

## 12. 附：一页速查卡

```text
QEMU：快、全、可迁移
├── 关键词：TCG/KVM、QOM/qdev、MemoryRegion、QAPI/QMP、Migration/VMState、
│   gdbstub、trace/plugin/replay、多架构/多机器/多设备；
├── 适合：虚拟化、LFS/OS 开发、多架构 CI、设备模拟、用户态跨架构运行；
└── 记住：不是 cycle-accurate；默认非确定性；设备模型功能级。

Bochs：慢、准、可调试
├── 关键词：纯 C++ 解释执行、完整 x86 PC、自定义 BIOS/VBE、CPUDB、
│   内置/GUI 调试器、GDB stub、instrument 回调、插件、快照；
├── 适合：OS/bootloader 开发、旧软件、逆向、教学、x86 指令级验证；
└── 记住：emulator not virtualizer；单 ISA；无微架构性能模型。

gem5：慢、可配置、可测量
├── 关键词：SimObject、Python 配置、EventQueue/ClockDomain、Port/Packet、
│   Atomic/Timing/Minor/O3/Trace/KVM、classic/Ruby/SLICC/Garnet、stats/debug；
├── 适合：体系结构研究、缓存一致性、流水线、DRAM/互连/功耗、设计空间探索；
└── 记住：不是二进制翻译器；不是生产虚拟化；速度换保真度/可配置性。
```
