<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU (LFS-linx64) + QEMU virt 内置 MBR 磁盘引导 ROM 场景：相关设备可编程数据结构源码分析

> 版本：V1.1.0（2026-12-26）
> 场景：`qemu-system-linx64 -machine virt` + QEMU virt 内置 MBR 磁盘引导 ROM（无 UEFI/BIOS/GRUB）+ 裸 ELF 内核分区 p1 + ext4 根盘 p2（LFS 13.1-systemd，Linux 7.1.8-linx）
> 主要源码：
> - QEMU 工作区树（`VERSION=10.2.50`）：`src/targets/linx64/qemu-linx/hw/linx/virt.c`、`target/linx/cpu.c`、`target/linx/helper.c`、`target/linx/cpu.h`、`target/linx/first_use.c`、`hw/virtio/virtio-mmio.c`、`include/hw/virtio/virtio-mmio.h`、`hw/block/virtio-blk.c`、`hw/net/virtio-net.c`、`hw/linx/trace-events`
> - Linux 7.1.8-linx（linx64 目标）：`src/targets/linx64/linux-7.1.8-linx/arch/linx/`、`drivers/clocksource/timer-linx.c`、`drivers/irqchip/irq-linx-cpu-intc.c`、`drivers/irqchip/irq-linx-intc.c`、`drivers/tty/serial/linx_virt_uart.c`、`drivers/virtio/virtio_mmio.c`、`drivers/block/virtio_blk.c`、`drivers/net/virtio_net.c`、`fs/ext4/`、`block/partitions/`、`include/uapi/linux/virtio_mmio.h`、`include/uapi/linux/virtio_blk.h`、`include/uapi/linux/virtio_net.h`、`include/uapi/linux/virtio_ring.h`
> - 引导/构建：`patches/targets/linx64/qemu/0009-linx-disk-boot.patch`、`scripts/lfs/stages/chapter11-diskboot.sh`、`build/targets/linx64/L4.done`
>
> 证据来源：
> - `build/targets/linx64/L4.done`（disk SHA256 `449884e35ec9c7a26ada4df3f89b410fe50132bc60fab2645b40988a2ba34a41`、kernel ELF SHA256 `4d0d77260539ede9ee3e6ce3c716bf82a995a2e62e2068d1a36379208ec18bc1`、rootfs SHA256 `aa467da96a3761470d582c286f477865593f3cd1bf1d347e29bfc6bf6e407703`）
> - 实际 L4 启动日志：`logs/targets/linx64/lfs/chapter11-diskboot-boot.log`、`chapter11-diskboot-boot.clean.log`、`chapter11-diskboot-firmware.log`
> - 实际客体探针：`/proc/cpuinfo`、`/proc/cmdline`、`/proc/interrupts`、`/proc/iomem`、`/proc/partitions`、`/proc/device-tree/*`、`/sys/bus/platform/devices/*`、`/sys/bus/virtio/devices/*`、`/sys/class/net/*`、`dmesg`、串口完整日志
> - 实际 DTB：`qemu-system-linx64 -machine virt,dumpdtb=tmp/linx-virt.dtb`（1,750 B，`dtc -I dtb -O dts` 解码）
> - 实际 QEMU 跟踪：`-trace enable=linx_virt_loaded_elf -trace enable=linx_virt_fdt -trace enable=linx_virt_reset` 输出 `entry=0x0 image_end=0xcf5351`、`fdt=0x1ffcf910 size=0x6d6`、`sp=0x1ffefff0 tramp=0x1ffffff0`
> - 实际 QEMU virtio-mmio 调试：`LINX_VIRTIO_MMIO_DEBUG=1` 捕获的寄存器读写、队列大小、特性值与状态机
> - 实际磁盘原始字段：`lfs-linx-disk.img` MBR/分区表、p1 ELF Header/Program Header/Section Header/`.notes`、p2 ext4 superblock/group descriptor/inode/extent
>
> 说明 1：linx64 与其它四目标有本质区别：**没有 UEFI/BIOS 固件、没有 GRUB 移植、没有 ACPI、没有 PCI、没有 FAT32 ESP**。L4 的“引导 ROM”是 QEMU `hw/linx/virt.c` 中 `linx_load_elf_disk()` 实现的**宿主侧 C 代码**：在 `-kernel` 未提供时读取块后端 `vd0` 的 MBR，取分区 1 的裸 ELF，校验 `.note.pto.isa` 后装载到 RAM，再通过 QEMU reset 直接设置 CPU 的 PC/SP/RA/A0-A2。宿主 CPU 从不执行 MBR 中的引导代码（实际 MBR 446 字节引导区全为 0）。
> 说明 2：linx64 客体 `/proc/cpuinfo` 报告 `isa : rv64imac`、`mmu : sv57`，FDT 同时给出 `compatible="linx"`、`riscv,isa="rv64imac"`、`linx,isa="rv64imac"`；Linux 端口复用了大量 RISC-V 风格的 arch 目录/寄存器命名，systemd 日志实际打印 `Detected architecture riscv64.`，而 `uname -a` 打印 `linx64 GNU/Linux`。本文按实际源码与实测值描述，保留这一移植期兼容现象。
> 说明 3：QEMU 工作区源码树 `10.2.50` 与 L4 实际运行的 `build/targets/linx64/host/qemu-system-gtk/qemu-system-linx64` 同源；`qemu-system-linx64 --version` 为 `QEMU emulator version 10.2.50`。所有行号以工作区树为准。
> 说明 4：L4 实际 QEMU 命令**未使用** `-kernel`、**未使用** `-initrd`、**未使用** `-bios default`（传 `-bios none`）；`-machine virt` 默认 RAM 为 128 MiB，L4 显式传 `-m 512M`。`-smp 1` 为单 PE；QEMU machine 仅接受 `-smp 1` 或 `-smp 4`（Core4，`threads=1`）。

## 1. 场景、设备清单与地址/中断总览

### 1.1 启动命令与设备拓扑

```text
QEMU (LFS-linx64) L4 启动命令（scripts/lfs/stages/chapter11-diskboot.sh: 步骤 3）
└── qemu-system-linx64（工作区树 QEMU 10.2.50；patched hw/linx/virt.c）
    ├── -machine virt（TYPE_LINX_VIRT_MACHINE = "virt"，desc = "QEMU LinxISA Virtual Machine"）
    │   ├── 默认 CPU：TYPE_LINX_CPU_LINX（"linx"）
    │   ├── default_cpus = 1；max_cpus = 4
    │   ├── default_ram_size = 128 MiB；default_ram_id = "linx.virt.ram"
    │   ├── linx_virt_init 强制 smp.cpus ∈ {1, 4}；cpus==4 时要求 threads==1
    │   └── L4 传 -m 512M -smp 1 -> pe_count=1，RAM=0x2000_0000
    ├── -display none -serial stdio -monitor none
    │   └── 串口 chardev = serial_hd(0)；没有后端时回退 stdio
    ├── -bios none
    │   └── linx virt 无 BIOS/UEFI；探测无 -kernel/无盘时直接报错
    ├── -no-reboot
    ├── -drive if=none,id=vd0,file=lfs-linx-disk.img,format=raw,snapshot=on
    │   └── -device virtio-blk-device,drive=vd0
    │       └── 实际挂到 virtio-mmio slot 3：0x30001600，IRQ 11（hwirq 11）
    ├── -netdev user,id=n0 -device virtio-net-device,netdev=n0
    │   └── 实际挂到 virtio-mmio slot 2：0x30001400，IRQ 10（hwirq 10）
    ├── -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda2 rw init=/sbin/init'
    │   └── 写入 FDT /chosen/bootargs；Linux 命令行实际即为该字符串
    └── 未传 -kernel / -initrd / -dtb / -machine dumpdtb
        └── machine->kernel_filename == NULL
            └── linx_virt_init 进入 disk_boot 分支
                └── linx_load_elf_disk() 读取 vd0 MBR p1 裸 ELF
                    └── linx_validate_pto_isa_identity() + linx_load_elf64_exec()
                        └── CPU reset 后从物理 0x0 的 _start 执行
```

```text
QEMU linx virt 实际实例化设备（hw/linx/virt.c: linx_virt_init）
├── CPU：1 × Linx CPU（"linx"；GPR 24 个；SSR 4K 索引 + 16 ACR bank）
├── RAM：512 MiB = 0x2000_0000
│   ├── 映射起点 0x0000_0000（memory_region_add_subregion(get_system_memory(), 0, ram)）
│   ├── 内部 MMIO 空洞：UART 0x1000_0000/0x100（对齐后 0x1000_0000..0x1000_0fff）
│   ├── 内部预留空洞：test finisher 0x1000_9000/4（对齐后 0x1000_9000..0x1000_9fff）
│   └── FDT /memory@0 按 4 KiB 对齐拆分（见 1.2）
├── 固件/引导
│   ├── 无 BIOS ROM / 无 UEFI pflash / 无 ACPI 表 / 无 fw_cfg
│   └── 引导逻辑：QEMU C 代码 linx_load_elf_disk()（非客体执行 ROM）
├── 中断与定时器
│   ├── CPU INTC：linx,cpu-intc（FDT phandle=1，#interrupt-cells=1）
│   │   ├── 64 个本地中断号（Linux BITS_PER_LONG=64）
│   │   ├── QEMU linx_virt_set_irq -> IPENDING[irq & 63] + irq_level_acr[1]
│   │   └── Linux EOI：SSR_A1_EOIEI（0x1f0a，写入 hwirq）
│   ├── Timer：linx,linx-timer（无独立 MMIO 设备，使用 CPU SSR）
│   │   ├── SSR_A1_TIMER_TIME 0x1f20（读：QEMU_CLOCK_VIRTUAL 纳秒）
│   │   ├── SSR_A1_TIMER_TIMECMP 0x1f21（写：绝对虚拟时间，调度 QEMUTimer）
│   │   ├── 实际 IRQ：hwirq 4（ECAUSE_TRAPNUM_ACR1_TIMER_INT）
│   │   └── timebase：1,000,000,000 Hz（FDT 0x3b9aca00）
│   └── 无 GIC / 无 PLIC / 无 8259 / 无 IOAPIC / 无外部 linx,intc 节点
├── 串口与调试
│   ├── UART：linx,virt-uart @ 0x1000_0000 / 0x100
│   │   ├── DATA 0x0、STATUS 0x4；TX_READY bit0、RX_READY bit1
│   │   ├── RX ring 256 字节；无中断线（FDT 无 interrupts，Linux ttyS0 irq=0）
│   │   ├── Linux 轮询驱动：10 ms timer；earlycon/console 均支持
│   │   └── 实际设备节点：10000000.serial -> /dev/ttyS0
│   ├── Test finisher（可选，环境变量 LINX_VIRT_TEST_FINISHER 非 0 才映射）
│   │   └── 0x1000_9000 / 4；写 0x5555 PASS、0x3333 FAIL、0x7777 RESET
│   └── DFX（默认关闭）
│       ├── dfx-memwatch-addr/len/stop：RAM 写监视 overlay
│       ├── cross-model-dump / cross-model-tile-dump / address / size
│       └── LINX_CROSS_MODEL_DUMP_MAX = 16 MiB
├── 存储与网络（virtio-mmio 现代传输，4 个 slot）
│   ├── slot 0：0x3000_1000 / 0x200，IRQ 8；空（无后端，device_id=0）
│   ├── slot 1：0x3000_1200 / 0x200，IRQ 9；空（无后端，device_id=0）
│   ├── slot 2：0x3000_1400 / 0x200，IRQ 10；virtio-net-device -> virtio1 -> eth0
│   └── slot 3：0x3000_1600 / 0x200，IRQ 11；virtio-blk-device -> virtio0 -> vda
├── 显示/输入/其它总线
│   └── 无 VGA / 无键盘鼠标 / 无 PCI / 无 USB / 无 RTC / 无 RNG 设备
└── 块盘
    └── lfs-linx-disk.img：4,363,124,736 B = 8,521,728 × 512 B
        ├── MBR LBA 0（446 字节引导代码全 0，分区表 4 项，签名 55 AA）
        ├── p1：type 0xEA，LBA 2048 + 131,072 sectors（64 MiB），裸 ELF 内核
        └── p2：type 0x83，LBA 133,120 + 8,388,608 sectors（4 GiB），ext4 根文件系统
```

### 1.2 物理地址空间、RAM 与 FDT `/memory@0`

```text
QEMU linx virt 物理地址空间（hw/linx/virt.c + 实际 /proc/iomem + 实际 DTB）
地址区间                                 大小/属性        来源/使用者
─────────────────────────────────────────────────────────────────────────────────────
0x0000_0000 .. 0x0FFF_FFFF               256 MiB          RAM 前半（FDT memory@0 第 1 段）
  ├── 0x0000_0000 .. 0x0000_0FFF         4 KiB            内核 .head.text（物理 0，ELF PH0 paddr=0）
  ├── 0x0000_1000 .. 0x0058_3D9F         ~5.5 MiB         内核 code（.text 起点）
  ├── 0x0060_0000 .. 0x0062_F1FB         ~0.2 MiB         .init.text/.exit.text
  ├── 0x0080_0000 .. 0x0081_5DC7         ~87 KiB          .init.data；0x0080_8000 为 early_pg_dir（PA）
  ├── 0x00A0_0000 .. 0x00AD_D6EF         ~0.87 MiB        .rodata
  ├── 0x00AD_D6F0 .. 0x00AD_E12B         ~2.6 KiB         __param/__modver/.notes
  ├── 0x00C0_0000 .. 0x00CA_F54B         ~0.7 MiB         内核 data
  ├── 0x00CB_0000 .. 0x00CF_5350         ~0.27 MiB        内核 bss（loader 清零）
  ├── 0x00CB_8000                        trampoline_pg_dir（PA）
  ├── 0x00CB_C000                        swapper_pg_dir（PA）
  └── 0x0100_0000                        内核镜像后 2 MiB 对齐点（cur=0x1000000；无 initrd）
0x1000_0000 .. 0x1FFF_FFFF               RAM 后半（被 UART/finisher 挖两个 4 KiB 对齐洞）
  ├── 0x1000_0000 .. 0x1000_00FF         UART MMIO（linx-uart，0x100 字节；覆盖 RAM）
  ├── 0x1000_0100 .. 0x1000_0FFF         FDT 对齐空洞（UART 4 KiB 对齐预留）
  ├── 0x1000_1000 .. 0x1000_8FFF         RAM（FDT memory@0 第 2 段，32 KiB）
  ├── 0x1000_9000 .. 0x1000_9003         Test finisher（可选；默认未映射，但 FDT 预留 4 KiB）
  ├── 0x1000_9004 .. 0x1000_9FFF         FDT 对齐空洞（finisher 4 KiB 对齐预留）
  ├── 0x1000_A000 .. 0x1FFF_FFFF         RAM（FDT memory@0 第 3 段，约 255.96 MiB）
  ├── 0x1FFC_F910 .. 0x1FFC_FFE5         实际 DTB（0x6d6 = 1,750 B）
  ├── 0x1FFD_FFF0 .. 0x1FFF_FFEF         1 PE 的 64 KiB 启动栈区（stack_bottom..tramp-1）
  ├── 0x1FFE_FFF0                        初始 SP（sp=0x1ffefff0）
  ├── 0x1FFF_FFF0 .. 0x1FFF_FFF7         exit trampoline（8 字节）
  └── 0x1FFF_FFF8 .. 0x1FFF_FFFF         保留/空闲
0x3000_1000 .. 0x3000_17FF               4 × virtio-mmio，每 slot 0x200，共 0x800
  ├── 0x3000_1000 .. 0x3000_11FF         slot 0（空；无后端）
  ├── 0x3000_1200 .. 0x3000_13FF         slot 1（空；无后端）
  ├── 0x3000_1400 .. 0x3000_15FF         slot 2（virtio-net / virtio1 / IRQ10）
  └── 0x3000_1600 .. 0x3000_17FF         slot 3（virtio-blk / virtio0 / IRQ11）
0x3000_1000 起                            注意：已在 512 MiB RAM（0x2000_0000）之外；
                                           QEMU system memory 仍映射 MMIO，FDT /memory@0 不含该区。
```

```text
实际 /proc/iomem（L4 客体探针，按缩进还原）
00000000-0fffffff : System RAM
  00001000-00cf5350 : Kernel image
    00001000-00583d9f : Kernel code
    00a00000-00bfffff : Kernel rodata
    00c00000-00caf54b : Kernel data
    00cb0000-00cf5350 : Kernel bss
10000000-100000ff : 10000000.serial serial@10000000
10001000-10008fff : System RAM
1000a000-1fffffff : System RAM
30001000-300011ff : 30001000.virtio_mmio
30001200-300013ff : 30001200.virtio_mmio
30001400-300015ff : 30001400.virtio_mmio
30001600-300017ff : 30001600.virtio_mmio
```

```text
实际 FDT /memory@0/reg（3 个 (base, size) 对；#address-cells=2，#size-cells=2）
#0: base=0x0000_0000_0000_0000  size=0x0000_0000_1000_0000   (256 MiB)
#1: base=0x0000_0000_1000_1000  size=0x0000_0000_0000_8000   (32 KiB)
#2: base=0x0000_0000_1000_A000  size=0x0000_0000_0FFF_6000   (255.96 MiB)
   合计：0x1000_0000 + 0x8000 + 0x0FFF_6000 = 0x1FFF_E000 = 536,862,720 B = 524,280 KiB
   （512 MiB = 524,288 KiB 减去 4 KiB UART 对齐洞与 4 KiB finisher 对齐洞）。
   QEMU 生成逻辑（linx_fdt_set_memory_reg）：
   cursor 从 0 开始，依次跳过 [0x1000_0000,0x1000_1000)、[0x1000_9000,0x1000_A000)、
   [0x3000_1000,0x3000_1800)（第三项高于 mem_size=0x2000_0000，被忽略）。
   Linux 日志 `Total pages: 131070` = 131,070 × 4 KiB = 524,280 KiB，完全吻合；
   实际 MemTotal 502,524 KiB（再扣除内核镜像、memblock 保留、DTB/栈等，见 4.7）。
```

### 1.3 MMIO 设备地址总表

```text
linx virt MMIO 可编程窗口（按基址排序）
基址          大小      设备/区域                 访问宽度      中断           Linux 节点/驱动
───────────────────────────────────────────────────────────────────────────────────────────────
0x1000_0000   0x100     linx-uart                 1..4 B       无（irq 0）    /dev/ttyS0；linx_virt_uart
  0x00        1 B       DATA（TX 写 1 字节 / RX 读 1 字节）
  0x04        1..4 B    STATUS（bit0 TX_READY，bit1 RX_READY）
0x1000_9000   0x4       test finisher（可选）     4 B          无             env LINX_VIRT_TEST_FINISHER
  0x00        4 B       写：0x5555 PASS / 0x3333 FAIL / 0x7777 RESET；读恒 0
0x3000_1000   0x200     virtio-mmio slot 0        1..4 B       8             (空)
0x3000_1200   0x200     virtio-mmio slot 1        1..4 B       9             (空)
0x3000_1400   0x200     virtio-mmio slot 2        1..4 B       10            virtio1 / eth0（virtio-net）
0x3000_1600   0x200     virtio-mmio slot 3        1..4 B       11            virtio0 / vda（virtio-blk）
```

```text
CPU 内部“设备”（非 MMIO，通过 SSR 指令访问；详见第 2、3 节）
SSR 地址      名称                 访问宽度/语义                         实测用途
──────────────────────────────────────────────────────────────────────────────────────
0x0000        SSR_TP               thread pointer                         Linux current/thread_info
0x0001        SSR_GP               global pointer                         Linux __global_pointer$
0x0010        SSR_TIME             虚拟时间 ns（QEMU 读）                备用时间源
0x0011        SSR_CYCLE            Linux 定义；QEMU 内部 CYCLE=0x0c00     指令计数（bring-up）
0x0020        SSR_CSTATE           ACR[3:0]、I[4]、E[5]、BI[6]、P[9]      Linux 切 ACR1/中断使能
0x1f00        SSR_A1_ECSTATE       异常保存状态（源 ACR/BI）              trap 入口判定用户/内核
0x1f01        SSR_A1_EVBASE        异常向量基址（handle_exception）        Linux 0xffffffff80008c04
0x1f02        SSR_A1_TRAPNO        异常/中断原因编码                      trap 分发
0x1f03        SSR_A1_TRAPARG0      异常参数 0（中断号为 hwirq）           INTC hwirq=traparg0&63
0x1f05        SSR_A1_ETEMP         thread_info 快照                      用户/内核栈切换
0x1f06        SSR_A1_ETEMP0        用户 TP 暂存                           trap 入口
0x1f07        SSR_A1_ECONFIG       中断使能（bit0 ext/bit1 timer/bit2 sw）Linux INTC/timer 使能
0x1f08        SSR_A1_IPENDING      挂起位图（bit4 timer，bit8..11 virtio）QEMU 置位/Linux 读
0x1f09        SSR_A1_TOPEI         最高优先级挂起中断号                  调试/扩展
0x1f0a        SSR_A1_EOIEI         结束中断（写 hwirq，清 pending）       Linux irq_eoi
0x1f0b..1f0e  SSR_A1_EBPC/EBARG/ETPC/EBPCN 异常块现场（BPC/BARG/TPC/BPCN）  pt_regs 保存
0x1f10        SSR_A1_MMTBASE       页表基址（legacy，PA>>10 形式）        Linux head.S/setup_vm
0x1f11        SSR_A1_MMCONFIG      页表模式配置（legacy enable/mode/Q）   Linux mmtconfig_mode
0x1f20        SSR_A1_TIMER_TIME    虚拟时间（ns，只读）                   clocksource
0x1f21        SSR_A1_TIMER_TIMECMP 定时器绝对比较值（写调度 QEMUTimer）  clockevent
0x1f40..1f47  SSR_A1_ELPR0..7      异常临时寄存器组                       pt_regs elpr0..7
```

### 1.4 中断矩阵（实际值与 QEMU/Linux 映射）

```text
linx virt 中断路由（没有外部中断控制器；全部走每 CPU linx,cpu-intc 的 64 位 IPENDING）
hwirq  触发源              QEMU 注入路径                         Linux virq/名称        实测计数
─────────────────────────────────────────────────────────────────────────────────────────────
0      未使用              -                                    -                     -
1      未使用              -                                    -                     -
2      未使用              -                                    -                     -
3      未使用              -                                    -                     -
4      Timer               linx_timer_cb: IPENDING |= 1<<4      4 / linx-timer        6103（boot 探针）
       （SSR TIMECMP 到期）  linx_irq_kick_if_allowed(acr1)        handle_percpu_devid_irq
5      Software/未使用      (Linux CONFIG_SMP=n，不使用 IPI)      -                     -
6      未使用              -                                    -                     -
7      未使用              -                                    -                     -
8      virtio-mmio slot0    linx_virt_set_irq(irq=8)             未绑定设备             -
9      virtio-mmio slot1    linx_virt_set_irq(irq=9)             未绑定设备             -
10     virtio-mmio slot2    linx_virt_set_irq(irq=10)            10 / virtio1         6（boot 探针）
       -> virtio-net        (FDT interrupts=<0x0a>)              handle_fasteoi_irq
11     virtio-mmio slot3    linx_virt_set_irq(irq=11)            11 / virtio0         942（boot 探针）
       -> virtio-blk        (FDT interrupts=<0x0b>)              handle_fasteoi_irq
12..63 未使用               -                                    -                     -
```

```text
实际 /proc/interrupts（L4 客体探针）
           CPU0
  4:       6075 Linx CPU INTC   4 Edge      linx-timer
 10:          6 Linx CPU INTC  10 Edge      virtio1
 11:        942 Linx CPU INTC  11 Edge      virtio0
```

```text
QEMU 注入与 Linux 响应数据结构
QEMU linx_virt_set_irq(opaque=cpu0, irq, level)
  ├── irq_id = irq & 63；bit = 1ull << irq_id
  ├── level=1:
  │   ├── env->irq_level_acr[1] |= bit
  │   ├── env->ssr_acr[1][LINX_SSR_IPENDING(0xF08)] |= bit
  │   └── cpu_interrupt(cs, CPU_INTERRUPT_HARD)
  └── level=0:
      ├── env->irq_level_acr[1] &= ~bit（电平跟踪）
      └── IPENDING 保持锁存，直到客体写 SSR_A1_EOIEI 清除
Linux linx_intc_irq(regs)
  ├── hwirq = regs->traparg0 & (64 - 1)
  ├── timer/software (hwirq 4/5) -> handle_percpu_devid_irq
  ├── 其它 hwirq -> generic_handle_domain_irq(intc_domain, hwirq) -> handle_fasteoi_irq
  ├── mask/unmask：ssr_clear/ssr_set(SSR_A1_ECONFIG, BIT(d->hwirq))
  └── eoi：ssr_write(SSR_A1_EOIEI, d->hwirq)
QEMU EOIEI（helper.c）
  ├── after = IPENDING & ~bit
  ├── if (irq_level_acr[bank] & bit) after |= bit   # 电平仍高则立即重新挂起
  ├── IPENDING = after
  └── if (IPENDING == 0) cpu_reset_interrupt(HARD) else linx_irq_kick_if_allowed(bank)
```

### 1.5 实际 FDT/DTB 文本树

```text
实际 DTB：tmp/linx-virt.dtb（dumpdtb 输出 1,750 B = 0x6d6；运行时复制到 0x1ffcf910）
/dts-v1/;

/ {
    #size-cells = <0x02>;
    #address-cells = <0x02>;
    compatible = "qemu,linx-virt";

    aliases {
        serial0 = "/soc/serial@10000000";
    };

    soc {
        #size-cells = <0x02>;
        #address-cells = <0x02>;
        compatible = "simple-bus";
        ranges;

        virtio_mmio@30001600 {
            interrupts = <0x0b>;              // IRQ 11（实际 virtio-blk / virtio0）
            interrupt-parent = <0x01>;        // /cpus/cpu@0/interrupt-controller
            reg = <0x00 0x30001600 0x00 0x200>;
            compatible = "virtio,mmio";
        };

        virtio_mmio@30001400 {
            interrupts = <0x0a>;              // IRQ 10（实际 virtio-net / virtio1）
            interrupt-parent = <0x01>;
            reg = <0x00 0x30001400 0x00 0x200>;
            compatible = "virtio,mmio";
        };

        virtio_mmio@30001200 {
            interrupts = <0x09>;              // IRQ 9（空 slot）
            interrupt-parent = <0x01>;
            reg = <0x00 0x30001200 0x00 0x200>;
            compatible = "virtio,mmio";
        };

        virtio_mmio@30001000 {
            interrupts = <0x08>;              // IRQ 8（空 slot）
            interrupt-parent = <0x01>;
            reg = <0x00 0x30001000 0x00 0x200>;
            compatible = "virtio,mmio";
        };

        timer {
            interrupts-extended = <0x01 0x04>; // phandle 1 + hwirq 4
            always-on;
            compatible = "linx,linx-timer";
        };

        serial@10000000 {
            current-speed = <0x1c200>;        // 115200
            reg = <0x00 0x10000000 0x00 0x100>;
            compatible = "linx,virt-uart";
            // 注意：没有 interrupts 属性；Linux ttyS0 irq=0，轮询接收
        };
    };

    cpus {
        timebase-frequency = <0x3b9aca00>;    // 1,000,000,000 Hz
        #size-cells = <0x00>;
        #address-cells = <0x01>;

        cpu@0 {
            status = "okay";
            reg = <0x00>;
            linx,isa = "rv64imac";
            riscv,isa = "rv64imac";
            compatible = "linx";
            device_type = "cpu";

            interrupt-controller {
                phandle = <0x01>;
                #interrupt-cells = <0x01>;
                interrupt-controller;
                compatible = "linx,cpu-intc";
            };
        };
    };

    memory@0 {
        reg = <
            0x00 0x00         0x00 0x10000000   // 0x0000_0000..0x0FFF_FFFF
            0x00 0x10001000   0x00 0x00008000   // 0x1000_1000..0x1000_8FFF
            0x00 0x1000a000   0x00 0x0fff6000   // 0x1000_A000..0x1FFF_FFFF
        >;
        device_type = "memory";
    };

    chosen {
        rng-seed = <0xa7941ca9 0xb2666f7e 0x10f6eb41 0xdee6190
                    0x5e0874c2 0x9da8b8aa 0x5c3aa362 0x559bcfdd>;
        stdout-path = "serial0";
        bootargs = "lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda2 rw init=/sbin/init";
    };
};
```

```text
QEMU linx_virt_build_fdt() 生成顺序与关键属性（hw/linx/virt.c:808-920）
├── / compatible="qemu,linx-virt"；#address-cells=2；#size-cells=2
├── /chosen
│   ├── bootargs = machine->kernel_cmdline（若有）
│   ├── stdout-path = "serial0"
│   ├── rng-seed = 32 字节随机数（qemu_guest_getrandom_nofail）
│   └── 可选 linux,initrd-start / linux,initrd-end（实际 L4 无 initrd，不出现）
├── /memory@0
│   ├── device_type="memory"
│   └── reg 由 linx_fdt_set_memory_reg() 按 UART/finisher/virtio 三个 reserved 区间切分
├── /cpus
│   ├── #address-cells=1；#size-cells=0；timebase-frequency=0x3b9aca00
│   └── /cpus/cpu@0
│       ├── device_type="cpu"；compatible="linx"；reg=0；status="okay"
│       ├── riscv,isa="rv64imac"；linx,isa="rv64imac"
│       └── /interrupt-controller
│           ├── compatible="linx,cpu-intc"
│           ├── interrupt-controller（空属性）
│           ├── #interrupt-cells=1；phandle=1
├── /soc（compatible="simple-bus"，空 ranges，#address-cells=2，#size-cells=2）
│   ├── /soc/serial@10000000：compatible="linx,virt-uart"，
│   │   reg=<0 0x10000000 0 0x100>，current-speed=115200
│   ├── /soc/timer：compatible="linx,linx-timer"，always-on，
│   │   interrupts-extended=<1 4>
│   └── /soc/virtio_mmio@3000_1000 + i*0x200（i=0..3）
│       ├── compatible="virtio,mmio"
│       ├── reg=<0 base 0 0x200>
│       ├── interrupt-parent=1
│       └── interrupts=8+i
└── /aliases serial0="/soc/serial@10000000"
```

### 1.6 与其它四目标（x86_64/aarch64/riscv64/loongarch64）的关键差异

```text
维度            主流四目标（UEFI+GRUB）                 linx64（QEMU virt 内置 MBR 磁盘引导 ROM）
──────────────────────────────────────────────────────────────────────────────────────────────────────────
固件            OVMF / AAVMF / RISC-V EDK2 / LoongArch EDK2   无；`-bios none`；无 BIOS/UEFI pflash
引导程序        GRUB standalone（*EFI）                    无；无 GRUB 移植
引导实现位置    客体 CPU 执行固件/GRUB                      宿主 QEMU C 代码 linx_load_elf_disk()
系统描述表      ACPI（x86/aarch64）或 UEFI+DTB             仅 FDT（无 ACPI）
中断控制器      LAPIC/IOAPIC/GIC/PLIC/IOAPIC-style          仅每 CPU linx,cpu-intc（SSR IPENDING）
定时器          PIT/HPET/ARM timer/ACPI PM/CLINT            仅 CPU SSR TIMER_TIME/TIMECMP（QEMU 虚拟时钟）
串口            16550/PL011/NS16550                          linx,virt-uart（DATA/STATUS，无中断，轮询）
存储/网络总线   PCI/PCIe + virtio-pci（或 AHCI/NVMe）        无 PCI；virtio-mmio ×4（2 个实际使用）
磁盘分区        GPT + FAT32 ESP + ext4                       MBR + p1 裸 ELF + p2 ext4（无 GPT/FAT32）
内核镜像格式    bzImage/Image/PE-EFI/vmlinux.efi            ET_EXEC ELF64 + .note.pto.isa（PTO ISA 0.58.6）
内核入口        固件 LoadImage/EFI stub/GRUB 跳转            QEMU 直接设置 PC=物理 0x0（ELF e_entry 映射）
Linux 架构      arch/x86、arm64、riscv、loongarch            arch/linx（复用 RISC-V 风格的寄存器/页表命名）
```

## 2. CPU（LinxISA / rv64imac / sv57）可编程数据结构

### 2.1 CPU 标识、通用寄存器与 Linux 寄存器视图

```text
实际客体 CPU 标识（/proc/cpuinfo）
processor : 0
hart      : 0
isa       : rv64imac
mmu       : sv57
```

```text
QEMU Linx CPU 模型（target/linx/cpu.h / cpu.c）
QEMU 类型：TYPE_LINX_CPU_LINX = "linx"
实例结构：typedef struct LinxCPU {
    CPUState parent_obj;
    CPULinxState env;                 // CPUArchState
    uint64_t boot_pc;                 // linx_virt_reset 设置
    uint64_t boot_sp;
    uint64_t boot_ra;
    uint64_t boot_a0;
    uint64_t boot_a1;
    uint64_t boot_a2;
    uint32_t boot_pe_id;
    ... DFX watchpoint 字段 ...
} LinxCPU;

CPULinxState / CPUArchState（实际使用到的字段，按结构顺序）
├── uint64_t gpr[LINX_GPR_COUNT=24]           // 通用寄存器组
├── uint64_t tq[4], uq[4]                     // Block 队列/参数暂存（实际块状态）
├── uint64_t vtq/vuq/vmq/vnq[32], vec_p       // VECTOR 队列（bring-up 扩展）
├── uint64_t ssr[0x1000]                      // 非 ACR 作用域 SSR
├── uint64_t ssr_acr[16][0x1000]              // 16 个 ACR 管理 bank
├── uint32_t acr                              // 当前 ACR（0..15）
├── float_status fp_status; uint32_t fcsr     // FPU 状态/fcsr
├── uint64_t tgt; uint32_t cond, carg, tgt_modified, brtype, blocktype
├── body_tpc/body_end/return_pc/in_body       // B.TEXT 解耦块状态
├── tmpl_*                                    // 可重启模板状态
├── uint64_t lb[3], lc[3]                     // B.DIM / C.B.DIM 块参数寄存器
├── LinxAcrBlockState acr_block_state[16]     // 每 ACR 保存的块状态
├── LinxTaskBlockSnapshot task_block_snapshot[...] // 用户块元数据按 task 快照
├── ebarg_stack_depth, ebarg_stack[8][0x11]   // 同 ACR 嵌套 trap 的 EBARG 栈
├── tile_* / tile_reg[64][...]                // Tile 扩展（L4 内核启动未使用）
├── uint64_t bpc, insn_pc_next, pc            // 当前块起点/下一条/PC
├── uint64_t insn_count                       // 动态指令计数（SSR CYCLE bring-up）
├── uint64_t irq_level_acr[16]                // 每 ACR 外部中断线电平位图
├── uint64_t mmu_cache[2048] / bstart_cache[8192] // 软件 MMU/BSTART 缓存
├── QEMUTimer *timer                          // 每 CPU 虚拟定时器
└── ... 调试/跟踪/统计字段 ...
```

```text
Linx GPR 编号（QEMU target/linx/cpu.h:235-262；共 24 个）
编号  名称         ABI/用途（Linux 视图）
──────────────────────────────────────────────────────────────
0     ZERO         恒为 0（reset 强制 0；写入忽略）
1     SP           栈指针
2     A0           参数/返回值 0（boot A0=PE id；Linux syscall 号/返回值）
3     A1           参数 1（boot A1=FDT 物理地址）
4     A2           参数 2（boot A2=0）
5     A3           参数 3
6     A4           参数 4
7     A5           参数 5
8     A6           参数 6
9     A7           参数 7
10    RA           返回地址（boot RA=exit trampoline 0x1ffffff0）
11    S0           保存寄存器 0 / 帧指针（Linux frame_pointer=regs->s0）
12    S1           保存寄存器 1（boot 入口把 DTB 从 A1 复制到 s1）
13    S2           保存寄存器 2
14    S3           保存寄存器 3
15    S4           保存寄存器 4（Linux entry.S 中放 trapno 副本）
16    S5           保存寄存器 5
17    S6           保存寄存器 6
18    S7           保存寄存器 7
19    S8           保存寄存器 8
20    X0           扩展/临时寄存器 0（pt_regs 保存）
21    X1           扩展/临时寄存器 1（trap 入口用于交换 thread_info）
22    X2           扩展/临时寄存器 2
23    X3           扩展/临时寄存器 3
```

```text
Linux 用户态/内核态寄存器数据结构
1) struct user_regs_struct（uapi/asm/ptrace.h；25 × unsigned long = 200 B）
   zero, sp, a0, a1, a2, a3, a4, a5, a6, a7, ra,
   s0, s1, s2, s3, s4, s5, s6, s7, s8,
   x0, x1, x2, x3, pc
   ↳ 与 Linx64 GDB/DWARF 寄存器顺序及 glibc elf_gregset_t 对齐

2) struct pt_regs（uapi/asm/ptrace.h；43 × unsigned long = 344 B；
   entry.S 分配 PT_SIZE_ON_STACK = ALIGN(344,16) = 352 B = 0x160）
   偏移  字段        来源/语义
   ──────────────────────────────────────────────────────────────
   0x000 tpc         异常/中断返回的 TPC（instruction pointer）
   0x008 bpc         当前 Block 起点 BPC
   0x010 bpcn        BPCN（下一条/分支目标块起点）
   0x018 ebarg       EBARG 打包值（blocktype/brtype 等）
   0x020 elpr0       异常临时寄存器 ELPR0
   0x028 elpr1       ELPR1
   0x030 elpr2       ELPR2
   0x038 elpr3       ELPR3
   0x040 elpr4       ELPR4
   0x048 elpr5       ELPR5
   0x050 elpr6       ELPR6
   0x058 elpr7       ELPR7
   0x060 sp          用户/内核栈指针（PT_SP）
   0x068 a0          A0（PT_A0；orig_a0 单独保存）
   0x070 a1          A1
   0x078 a2          A2
   0x080 a3          A3
   0x088 a4          A4
   0x090 a5          A5
   0x098 a6          A6
   0x0A0 a7          A7
   0x0A8 ra          RA
   0x0B0 s0          S0（PT_FP）
   0x0B8 s1          S1
   0x0C0 s2          S2
   0x0C8 s3          S3
   0x0D0 s4          S4
   0x0D8 s5          S5
   0x0E0 s6          S6
   0x0E8 s7          S7
   0x0F0 s8          S8
   0x0F8 x0          X0
   0x100 x1          X1
   0x108 x2          X2
   0x110 x3          X3
   0x118 gp          GP（非 BSTATE 寄存器）
   0x120 tp          TP
   0x128 cstate      CSTATE 快照（user_mode: ACR==2）
   0x130 traparg0    TRAPARG0（中断 hwirq）
   0x138 trapno      TRAPNO（E/ARGV/CAUSE/TRAPNUM）
   0x140 orig_a0     系统调用原始 A0
   0x148 orig_bpc    原始 BPC
   0x150 orig_tpc    原始 TPC
   0x158..0x15F       对齐填充（PT_SIZE_ON_STACK=0x160）

3) struct thread_struct（processor.h）
   ra, sp, s[9], fstate(__riscv_d_ext_state: f[32] u64 + fcsr u32),
   bad_cause
```

### 2.2 SSR 寄存器文件（System Status Registers）

```text
QEMU SSR 访问模型（target/linx/cpu.h + helper.c）
├── 基址 SSR 指令只编码 SSR_ID[11:0]，因此 QEMU 建模：
│   ├── env->ssr[0x1000]              非 ACR 作用域 SSR
│   ├── env->ssr_acr[16][0x1000]      每 ACR 管理 bank（0xnfxx 形式由 HL.SSRGET/SSRSET 选择）
│   └── idx = ssrid & 0xfff；is_manager = ((idx & 0xf00) == 0xf00)
├── HELPER(linx_ssr_read) 特例
│   ├── idx == 0x802 (PEID)  -> env->pe_id（只读）
│   ├── idx == 0x010 (TIME)  -> QEMU_CLOCK_VIRTUAL ns
│   ├── idx == 0xc00 (QEMU LINX_SSR_CYCLE) -> env->insn_count
│   ├── idx == 0xf20 (TIMER_TIME，manager bank) -> QEMU_CLOCK_VIRTUAL ns
│   ├── idx == 0xf80 (DBGID) -> (cps_minus1<<0)|(bps_minus1<<4)|(wps_minus1<<8)
│   │                          实际值：0 | (3<<4) | (3<<8) = 0x330
│   └── 其它 manager idx -> env->ssr_acr[bank][idx]；非 manager -> env->ssr[idx]
├── HELPER(linx_ssr_write) 特例
│   ├── PEID -> 触发 ILLEGAL_INST
│   ├── TIME/CYCLE -> 只读，忽略写
│   ├── CSTATE -> 保存并 env->acr = value & 0xf；若 IPENDING 非 0 则 kick
│   ├── manager bank >= 16 -> 忽略
│   ├── TCR/TTBR0/TTBR1/IOTTBR/IOTCR/IOMAIR/MAIR -> 合法性校验后写并 flush TLB/cache
│   ├── EOIEI -> 清 IPENDING bit，若电平仍高则重挂起
│   ├── TIMER_TIMECMP -> 写绝对值，调度/取消 env->timer，设置 IPENDING bit4
│   ├── ECONFIG -> value &= LINX_ECONFIG_ALLOWED_MASK (0x000000030000000f)
│   └── 其它 -> 直接写入对应 bank/ssr
└── 注意：QEMU LINX_SSR_CYCLE 枚举为 0x0c00，而 Linux asm/ssr.h 定义
    SSR_CYCLE=0x0011；Linux 计时实际使用 SSR_TIMER_TIME(0x1f20)，不受影响。
```

```text
Linux SSR ID 表（arch/linx/include/asm/ssr.h；只列本场景实际使用/相关项）
分类        宏名                ID      说明
──────────────────────────────────────────────────────────────────────────────
通用        SSR_TP              0x0000  Thread Pointer
通用        SSR_GP              0x0001  Global Pointer
通用        SSR_TIME            0x0010  Timer count（QEMU 读返回虚拟 ns）
通用        SSR_CYCLE           0x0011  Cycle Counter（Linux 定义）
通用        SSR_CSTATE          0x0020  Common state（ACR/I/E/BI/P）
通用        SSR_LXLCID          0x0021  Linx Logical Core ID
通用        SSR_VENDOR          0x0022  Vendor ID
通用        SSR_VERSION         0x0023  Core Version
通用        SSR_LCFR            0x0024  Core Feature Register（C/G/V/F、group num）
通用        SSR_LCFR_EN         0x0025  Feature Enable
通用        SSR_SYSCNT          0x0810  System Counter
ACR0        SSR_A0_ECSTATE      0x0f00  ACR0 异常保存状态
ACR0        SSR_A0_EVBASE       0x0f01  ACR0 向量基址
ACR0        SSR_A0_TRAPNO       0x0f02  ACR0 异常原因
ACR0        SSR_A0_TRAPARG0     0x0f03  ACR0 异常参数
ACR0        SSR_A0_ETEMP        0x0f05  ACR0 异常临时（tp）
ACR0        SSR_A0_ECONFIG      0x0f07  ACR0 中断使能
ACR0        SSR_A0_IPENDING     0x0f08  ACR0 挂起位图
ACR0        SSR_A0_EOIEI        0x0f0a  ACR0 EOI
ACR0        SSR_A0_TIMER_TIME   0x0f20  ACR0 定时器时间
ACR0        SSR_A0_TIMER_TIMECMP 0x0f21 ACR0 定时器比较
ACR0        SSR_A0_ELPR0..7     0x0f40..0x0f47 异常临时寄存器
ACR1        SSR_A1_ECSTATE      0x1f00  ACR1 异常保存状态（Linux 实际使用）
ACR1        SSR_A1_EVBASE       0x1f01  ACR1 向量基址 = handle_exception
ACR1        SSR_A1_TRAP_NO      0x1f02  ACR1 异常原因
ACR1        SSR_A1_TRAPARG0     0x1f03  ACR1 异常参数（hwirq）
ACR1        SSR_A1_ETEMP        0x1f05  ACR1 异常临时（thread_info 快照）
ACR1        SSR_A1_ETEMP0       0x1f06  ACR1 第二临时（用户 TP/旧 X1）
ACR1        SSR_A1_FUTO         =1f06   兼容别名
ACR1        SSR_A1_ECONFIG      0x1f07  ACR1 中断使能
ACR1        SSR_A1_IPENDING     0x1f08  ACR1 挂起位图
ACR1        SSR_A1_TOPEI        0x1f09  ACR1 Top interrupt id
ACR1        SSR_A1_EOIEI        0x1f0a  ACR1 结束中断
ACR1        SSR_A1_EBPC         0x1f0b  EBARG：当前 BPC
ACR1        SSR_A1_EBARG        0x1f0c  EBARG：其它 BARG
ACR1        SSR_A1_ETPC         0x1f0d  EBARG：当前 TPC
ACR1        SSR_A1_EBPCN        0x1f0e  EBARG：下一 BPC
ACR1        SSR_A1_MMTBASE      0x1f10  Legacy MMU 页表基址
ACR1        SSR_A1_MMCONFIG     0x1f11  Legacy MMU 配置
ACR1        SSR_A1_TIMER_TIME   0x1f20  ACR1 虚拟时间（ns，只读）
ACR1        SSR_A1_TIMER_TIMECMP 0x1f21 ACR1 定时器比较值
ACR1        SSR_A1_ELPR0..7     0x1f40..0x1f47 异常临时寄存器
```

```text
Linux SSR 访问宏（asm/ssr.h）与硬件指令
ssr_read(ssr)           -> BSTART.sys fall; hl.ssrget ssr, -> reg
ssr_write(ssr,val)      -> BSTART.sys fall; hl.ssrset reg, ssr
ssr_set(ssr,val)        -> ssrget -> or -> ssrset（读改写置位）
ssr_clear(ssr,val)      -> ssrget -> and .not -> ssrset（读改写清零）
ssr_swap(ssr,val)       -> ssrget -> ssrset -> 返回旧值
```

### 2.3 ACR / CSTATE / ECSTATE 与执行环

```text
CSTATE（SSR_CSTATE，0x0020；Linux 定义）
位域          位     含义
────────────────────────────────────────────────────────────
ACR[3:0]      0..3   当前 Access Control Ring（ACR0..ACR15）
I             4      中断使能（1=允许当前环响应中断）
E             5      Endian 控制位
BI            6      EBSTATE 有效位（Linux 定义）
P             9      用户访问许可位（Linux 定义）
```

```text
ACR 使用与 QEMU 模拟（QEMU bring-up profile）
├── env->acr 初值：linx_cpu_reset_hold() 置 0（ACR0）；CSTATE 被 memset 为 0
├── Linux head.S 在完成早期页表/重定位后：
│   ├── ssrget SSR_CSTATE -> t
│   ├── ori t#1, CSTATE_ACR1 -> t       // 0x1
│   └── ssrset t#1, SSR_CSTATE          // QEMU 同步 env->acr = 1
├── Linux 用户态：ACR2（CSTATE_ACR2=2；user_mode() 判断 ACR==2）
├── Linux 内核态：ACR1（CSTATE_ACR1=1）
├── QEMU 取指/访存 mmu_idx：
│   └── ((env->acr & 0xf) == 2) ? 1 : 0
│       ├── mmu_idx=1（用户）要求 PTE.U=1
│       └── mmu_idx=0（内核/ACR1）不检查 U
├── 同步异常目标环：dst_acr = (src_acr == 0) ? 0 : 1（ACR0->ACR0，其它->ACR1）
├── 异步中断目标环：dst_acr = 1（始终投递到 ACR1）
└── 中断许可（linx_irq_allowed）：
    ├── dst_acr < cur_acr -> 允许抢占（更特权环可抢占）
    ├── dst_acr == cur_acr -> 要求 CSTATE.I=1
    └── dst_acr > cur_acr -> 按 I 位（bring-up 简化）
```

```text
ECSTATE（SSR_A1_ECSTATE，0x1f00；异常保存的源状态）
位域          位     含义
────────────────────────────────────────────────────────────
源 ACR[3:0]   0..3   异常发生时的 ACR
I             4      发生前的 CSTATE.I
E             5      发生前的 CSTATE.E
BI            62     EBARG 有效（QEMU LINX_ECSTATE_BI_BIT = 1<<62）
（Linux ECAUSE 布局：E=bit63，BI=bit62，TRAPNO/CAUSE 见 2.4）
```

```text
QEMU 异常投递时保存到管理 ACR bank 的数据（cpu.c: linx_deliver_sync_trap / EXCP_INTERRUPT）
SSR_A1_ECSTATE       = 源 CSTATE（ACR/BI 等）
SSR_A1_EBARG0        = src_state->blocktype & 0x1f
SSR_A1_EBARG_BPC_CUR = 当前块起点 report_bpc
SSR_A1_EBARG_BPC_TGT = 下一条/trap 目标 tpc_next
SSR_A1_EBARG_TPC     = is_trap ? tpc_next : tpc
SSR_A1_EBARG_LRA     = 0
SSR_A1_EBARG_TQ0..3  = src_state->tq[0..3]
SSR_A1_EBARG_UQ0..3  = src_state->uq[0..3]
SSR_A1_EBARG_LB      = pack_u16x3(lb[0],lb[1],lb[2])
SSR_A1_EBARG_LC      = pack_u16x3(lc[0],lc[1],lc[2])
SSR_A1_EBARG_EXT_PTR = 0
SSR_A1_EBARG_EXT_META= 0
SSR_A1_TRAPNO        = linx_trapno_make(...)
SSR_A1_TRAPARG0      = pending_trap_arg0
```

### 2.4 异常/陷阱编码与 Linux 入口

```text
QEMU Linx 异常枚举（target/linx/cpu.h:123-135；exception_index 从 1 开始）
值   名称                         含义
────────────────────────────────────────────────────────────────────
1    LINX_EXCP_BREAKPOINT         EBREAK 指令
2    LINX_EXCP_ILLEGAL_INST       非法指令
3    LINX_EXCP_INST_ACCESS_FAULT  取指访问错误
4    LINX_EXCP_LOAD_ACCESS_FAULT  加载访问错误
5    LINX_EXCP_STORE_ACCESS_FAULT 存储访问错误
6    LINX_EXCP_BAD_BRANCH_TARGET  分支目标不在 Block 起点
7    LINX_EXCP_BLOCK_FAULT        Block 格式违规
8    LINX_EXCP_HW_BREAKPOINT      硬件断点
9    LINX_EXCP_HW_WATCHPOINT      硬件观察点
10   LINX_EXCP_EXEC_STATE_CHECK   ACR_ENTER 目标/状态非法
11   LINX_EXCP_TILE_FAULT         Tile 越界/分配错误
12   LINX_EXCP_EXTENSION_FIRST_USE VECTOR/CUBE 首次使用
13   LINX_EXCP_SYSCALL            Linux ACRC.SYS
```

```text
SSR_TRAPNO 编码（QEMU cpu.c 与 Linux ssr.h 对齐）
位域            位        含义
──────────────────────────────────────────────────────────────────
E               63        1=异常（exception），0=中断（interrupt）
ARGV            62        1=TRAPARG0 有效/带参数
CAUSE[23:0]     47..24    Linux 故障 syndrome（24-bit；v0.3 E_BLOCK 扩展在其内）
TRAPNUM[5:0]    5..0      主陷阱号
公式：trapno = (E<<63) | (ARGV<<62) | ((cause & 0xffffff)<<24) | (trapnum & 0x3f)
```

```text
Linux 异常主类（asm/ssr.h ECAUSE_TRAPNUM_*）
编号  宏                                     含义
─────────────────────────────────────────────────────────────────────
0     ECAUSE_TRAPNUM_INSN_EXP               指令异常
1     ECAUSE_TRAPNUM_DATA_EXP               数据异常
4     ECAUSE_TRAPNUM_BLOCK_EXP              Block 异常
5     ECAUSE_TRAPNUM_FLOAT_EXP              浮点异常
15    ECAUSE_TRAPNUM_ASSERT                 断言异常
16    ECAUSE_TRAPNUM_SCALL_EXP              系统调用（syscall）
17    ECAUSE_TRAPNUM_BREAKPOINT_EXP         ebreak/断点
62    ECAUSE_TRAPNUM_ILLEGAL_SSR_EXP        非法 SSR 访问
63    ECAUSE_TRAPNUM_INVALID_EXP            不支持的异常
0     ECAUSE_TRAPNUM_ACR0_EXT_INT           ACR0 外部中断
1     ECAUSE_TRAPNUM_ACR0_TIMER_INT         ACR0 定时器中断
2     ECAUSE_TRAPNUM_ACR0_SOFT_INT          ACR0 软件中断
3     ECAUSE_TRAPNUM_ACR1_EXT_INT           ACR1 外部中断
4     ECAUSE_TRAPNUM_ACR1_TIMER_INT         ACR1 定时器中断（实际 timer hwirq）
5     ECAUSE_TRAPNUM_ACR1_SOFT_INT          ACR1 软件中断
```

```text
QEMU 中断/异常 trapno 实际生成
├── 同步异常：linx_trapno_make(true, argv, pending_trap_cause, trapnum)
│   ├── E=1、ARGV 视 fault 类型、CAUSE=fault syndrome、TRAPNUM=trapnum
│   └── 例：MMU 缺页 load -> cause=2（EC_LOAD_PAGE_FAULT），store -> 5，
│       取指 -> 5；权限错误 -> 4（指令）/5（数据）
└── 异步中断（EXCP_INTERRUPT）：
    ├── E=0、ARGV=1、CAUSE=0、TRAPNUM=44（LINX_TRAPNUM_INTERRUPT）
    ├── TRAPARG0 = ctz64(IPENDING)（最低置位中断号）
    │   实际 timer 时 bit4 -> TRAPARG0=4；virtio 时 bit10/11 -> TRAPARG0=10/11
    └── dst ACR=1；CSTATE.I 清 0；PC=SSR_A1_EVBASE
```

```text
Linux handle_exception 入口（arch/linx/kernel/entry.S:74-330）
handle_exception
├── 读 SSR_ECSTATE[3:0] 与 SSR_CSTATE[3:0]
├── 相等 -> from_user（用 TASK_TI_USER_SP/TASK_TI_KERNEL_SP 切内核栈）
│   ├── ssrget SSR_TP -> t；sdi sp, [t, TASK_TI_USER_SP]
│   ├── ldi [t, TASK_TI_KERNEL_SP], -> sp
│   └── ssrswap x1, SSR_A0_ETEMP, -> x1
├── 不等 -> from_kernel（ssrswap x1, SSR_TP；保存 kernel sp 到 thread_info）
├── _save_context
│   ├── 交换 x1 / SSR_TP / SSR_A0_ETEMP
│   ├── subi sp, PT_SIZE_ON_STACK(0x160), -> sp
│   ├── 保存 ELPR0..7 到 pt_regs
│   ├── 保存 x0..x3、a0..a7、ra、s0..s8、sp（用户 sp 从 thread_info 取）
│   ├── 保存 SSR_EBPC/EBPCN/EBARG/ETPC -> bpc/bpcn/ebarg/tpc
│   └── 保存 SSR_TRAPNO/TRAPARG0/CSTATE/TP/GP 等
├── 分支：
│   ├── trapno 符号位为 1（E=1 异常）-> handle_exceptions
│   │   ├── trapnum==16 -> handle_syscall
│   │   ├── ebreak 且配置 kprobe -> handle_syscalls/handle_exceptions 互斥
│   │   ├── trapnum 索引 excp_vect_table -> do_trap_*（traps.c）
│   │   └── 越界 -> handle_unknown_exceptions -> do_trap_unknown
│   └── trapno 符号位为 0（中断）-> handle_interrupt
│       └── generic_handle_arch_irq(pt_regs) -> linx_intc_irq(regs)
└── 返回路径 ret_from_exception：恢复 pt_regs，按 ECSTATE/ACR 返回用户/内核
```

```text
Linux trap 处理（arch/linx/kernel/traps.c）
├── die(regs, str)：LINX_DIE 串口转储 + oops/panic 处理
├── do_trap(regs, signo, code, addr)：用户信号/未处理信号报告
├── do_trap_error(regs, ...)：用户态 -> do_trap；内核态 -> fixup_exception 或 die
├── do_trap_unknown(regs)：SIGILL / ILL_ILLTRP
├── skip_over_break(regs)：
│   ├── 若 ECAUSE_TRAPNUM(trapno)==BREAKPOINT_EXP：bpc=bpcn, tpc=bpcn
│   └── 否则 tpc += 指令长度
└── 用户陷阱调试转储：LINX_USER_TRAP + regs tpc/bpc/bpcn/sp/ra/trapno/cstate 等
```

### 2.5 指令/Block 头部数据结构（与引导入口、BSTART 校验相关）

```text
Linx Block Header 通用格式（arch/linx/include/asm/block_head.h）
通用头 128-bit（16 B）：
位域                位范围      说明
──────────────────────────────────────────────────────────────────────
OPCODE              6..0        魔数 0xB（LINX_HEAD_OPCODE_MAGIC_WORD）
TYPE                9..7        STD=0, AUX=1, FP=2, HYP=6, SYS=7
BR_TYPE             12..10      FALL=0, DIRECT=1, CALL=2, COND=3,
                                IND=4, INDCALL=5, RET=6, CONCAT=7
B_OFFSET            29..13      block body 偏移（mask 0x7ffff）
ATTRS               41..32      ATOMIC_NONE=0/RLA=1/AC=2/RLS=0x30/AC_RLS=0x40,
                                REPEAT=0x10, FIXUP=0x20
B_SIZE              51..42      block 大小（mask 0x3ff）
BR_OFFSET           63..52      分支偏移（mask 0xfff）
SET_REGS            95..64      置位寄存器掩码（32-bit）
GET_REGS            127..96     取寄存器掩码（32-bit）
CONCAT 头额外字段（16 B）：
  LINX_HEAD_CONCAT_BR_TYPE -> bits[12:10]
  LINX_HEAD_CONCAT_BR_OFFSET -> 第二 64-bit 的 [31:0]
  LINX_HEAD_CONCAT_B_OFFSET  -> 第二 64-bit 的 [63:32]
```

```text
QEMU 引导入口 BSTART 识别（hw/linx/virt.c:965-1100 linx_is_bstart）
类别                       匹配条件（小端）
──────────────────────────────────────────────────────────────────────
C.BSTART.STD                (hw & 0xc7ff) == 0x0000
C.BSTART DIRECT/COND        (hw & 0x000f) == 0x0002 或 0x0004
32-bit BSTART.STD FALL      (insn & 0x7fff) == 0x1001
32-bit BSTART.STD DIRECT    (insn & 0x7fff) == 0x2001
32-bit BSTART.STD COND      (insn & 0x7fff) == 0x3001
32-bit BSTART.STD CALL      (insn & 0x7fff) == 0x4001
Frame 宏（FENTRY/FEXIT/FRET.*） (insn & 0x7f) == 0x41
64-bit L.BSTART.*           (hw & 0xf)==0xf 且 addr+8 可读，
                            main32[6:0]==0x01 且 ((main32>>12)&7)!=0
48-bit HL.BSTART.{STD,SYS,FP}
                            (insn48 & 0x00007f000f)==0x00000001000e，
                            group=(insn48>>23)&0x1f <=2，brtype=(insn48>>28)&7 ∈1..4
48-bit HL.BSTART.CALL       (insn48 & 0xf83f0000007f)==0x501600000011
```

```text
QEMU 入口修正（hw/linx/virt.c:1080 linx_ensure_bstart）
linx_ensure_bstart(ram, ram_size, addr, section_start)
├── 若 addr 已是 BSTART -> 直接返回 addr
├── 否则从 addr 以 2 字节步长向前搜索到 section_start
├── 找到最近 BSTART -> 返回该地址
└── 未找到 -> 返回 addr（由调用者报 "entry does not point to BSTART instruction"）
实际 L4：ELF e_entry=0xffffffff80000000 映射到物理 0x0，RAM[0] 即 .head.text
_start 的 block_next_direct 指令编码被识别为 BSTART，ensure_bstart 不修正，entry=0x0。
```

### 2.6 MMU 与页表数据结构（实际为 legacy MMTBASE/MMCONFIG 5 级）

```text
实际 MMU 配置路径（arch/linx/mm/init.c + head.S）
├── Linux 64-bit 默认：
│   ├── u64 mmtconfig_mode = MMTCONFIG_DEFAULT
│   │     = (MMTCONFIG_MODE_57<<0) | (MMTCONFIG_Q_LPTE<<7) | (1<<63)
│   │     = (2<<0) | (0<<7) | 0x8000000000000000
│   │     = 0x8000000000000002
│   ├── pgtable_l4_enabled = true；pgtable_l5_enabled = true
│   ├── VA_BITS = 57（5 级）
│   ├── CONFIG_PAGE_OFFSET = 0xff60000000000000
│   ├── KERNEL_LINK_ADDR = 0xffffffff80000000
│   └── head.S 写入：
│       ├── SSR_MMTBASE(0x1f10) = (pg_dir >> 12) << 2 = pg_dir >> 10（16 KiB 对齐）
│       ├── SSR_MMCONFIG(0x1f11) = mmtconfig_mode = 0x8000000000000002
│       └── tlb.iall
├── QEMU legacy MMU 判定（cpu.c: linx_mmu_translate）
│   ├── tcr = ssr_acr[1][LINX_SSR_TCR(0xF12)]；legacy_mmconfig = ssr_acr[1][0xF11]
│   ├── legacy_mmu = (tcr == 0) && (legacy_mmconfig & (1<<63))
│   ├── mode = legacy_mmconfig & 0x3 = 2
│   ├── qpte = (legacy_mmconfig & (1<<7)) != 0 = 0
│   ├── levels = 3 + mode = 5
│   ├── va_bits = qpte ? (36+mode*8) : (39+mode*9) = 39+18 = 57
│   └── MMTBASE PA = (value & 0x000000fffffffffc) << 10
├── 注意：QEMU 也支持 v0.2 TCR/TTBR 路径（TCR bit0 使能、T0SZ/T1SZ=16、4 级、
│   48-bit VA、TTBR0/TTBR1，寄存器索引 0xF10..0xF16 与 legacy 别名），但
│   实际 Linux L4 写 TCR=0 + MMCONFIG bit63 -> 走 legacy 5 级路径。
└── 实际页表符号（System.map 高地址；物理 = 高地址 - 0xffffffff80000000）
    ├── early_pg_dir       0xffffffff80808000 -> PA 0x0080_8000
    ├── trampoline_pg_dir  0xffffffff80cb8000 -> PA 0x00cb_8000
    └── swapper_pg_dir     0xffffffff80cbc000 -> PA 0x00cb_c000
```

```text
Legacy PTE 位布局（Linux asm/pgtable-bits.h；QEMU cpu.c 兼容）
位域          位        含义
──────────────────────────────────────────────────────────────────────
V             0         Present（'1' 有效）
X             1         Executable
W             2         Writable
R             3         Readable
U             4         User（仅 ACR2 / mmu_idx=1 校验）
G             8         Global
MT[3:0]       15..12    存储类型（_PAGE_NOCACHE=0x1<<12，_PAGE_IO=0x3<<12）
SOFT          16        软件位（_PAGE_SPECIAL）
D             21        Dirty（硬件写时置；QEMU 不改写）
A             22        Accessed（QEMU LEGACY_PTE_AF=1<<22）
PFN[31:0]     63..32    物理页帧号（PA = PFN << 12）
─ 表项类型判定：R/W/X 全 0 -> 下一级页表指针；任一置位 -> 叶表项
─ 表项描述符：desc[63:32] = 下一级表 PFN；QEMU 要求低 12 位中除 V 外
  (desc & 0xffe)==0，否则 bad-table-desc
─ 叶表项：out_base = (desc >> 32) << 12；要求 out_base 对齐 block_size
─ 权限检查：mmu_idx==1 要求 U=1；取指要求 X=1；load 要求 R=1；store 要求 W=1
─ QEMU 不为硬件更新 A/D 位（仅读取/校验存在性与权限）
```

```text
5 级页表遍历（QEMU legacy，levels=5；Linux pgtable-64.h）
级      名称     shift  索引位宽  叶块大小（若该级为叶）
──────────────────────────────────────────────────────────────────
L0      PGD      48     9 bit     不允许（level==0 叶 -> fault）
L1      P4D      39     9 bit     512 GiB（1<<39）
L2      PUD      30     9 bit     1 GiB（1<<30）
L3      PMD      21     9 bit     2 MiB（1<<21）
L4      PTE      12     9 bit     4 KiB（1<<12）
遍历公式：table = MMTBASE_TO_PA(SSR_A1_MMTBASE)
for level=0..4:
  shift = 12 + 9*(5-1-level) = 48,39,30,21,12
  idx = (va >> shift) & 0x1ff
  desc = memory[table + idx*8]
  if !(desc & V): fault
  if (desc & (R|W|X)) == 0:
      if (desc & 0xffe) != 0: fault
      table = (desc >> 32) << 12; continue
  if level == 0: fault
  pa = ((desc >> 32) << 12) | (va & ((1<<shift)-1))
  return pa, prot, tlb_size=1<<shift
```

```text
Linux 虚拟地址布局（asm/pgtable.h / page.h；实际 CONFIG）
区域              起始/大小（高地址）         说明
──────────────────────────────────────────────────────────────────────
KERNEL_LINK_ADDR  0xffffffff80000000          内核链接起点（2 GiB 尾部）
ADDRESS_SPACE_END 0xffffffffffffffff          地址空间末端
PAGE_OFFSET       0xff60000000000000          线性映射基址（CONFIG_PAGE_OFFSET）
VMALLOC_END       PAGE_OFFSET-1
VMALLOC_START     PAGE_OFFSET - KERN_VIRT_SIZE/2
FIXADDR_TOP       ...                         固定映射区
TASK_SIZE         用户空间上限（具体值由 page.h / TASK_SIZE_MIN 定义）
实际内核符号：
  _start          0xffffffff80000000 (PA 0x0)
  _start_kernel   0xffffffff800000e0 (PA 0xe0)
  _text/_stext    0xffffffff80001000 (PA 0x1000)
  handle_exception 0xffffffff80008c04 (PA 0x8c04)
  start_kernel    0xffffffff8060027c (PA 0x60027c)
  _end/__bss_stop 0xffffffff80cf5351 (PA 0xcf5351)
```

```text
Linux head.S 页表/重定位关键流程（arch/linx/kernel/head.S）
_start（物理 0x0，链接 0xffffffff80000000）
└── block_next_direct _start_kernel
    └── _start_kernel
        ├── hl.ssrset zero, SSR_ECONFIG；hl.ssrset zero, SSR_IPENDING
        ├── 加载 GP = __global_pointer$
        ├── s0 = a0（PE/hart id）；s1 = a1（DTB 物理地址）
        ├── sdi s0, [boot_cpu_hartid]
        ├── HL.BSTART.CALL setup_vm, 2f, -> ra（a0 = DTB PA）
        │   └── setup_vm():
        │       ├── kernel_map.virt_addr=KERNEL_LINK_ADDR
        │       ├── kernel_map.phys_addr=&_start (PA 0)
        │       ├── kernel_map.page_offset=0xff60000000000000
        │       ├── create_pgd_mapping(early_pg_dir, FIXADDR_START, ...)
        │       ├── create trampoline_pg_dir -> trampoline_p4d/pud/pmd
        │       ├── create_kernel_page_table(early_pg_dir, true)
        │       └── create_fdt_early_page_table(early_pg_dir, dtb_pa)
        ├── sp = init_thread_union + THREAD_SIZE
        ├── 手工强制 trampoline/early 的 PGD/P4D/PUD/PMD 表项与低 13 个 PMD 叶
        ├── 手工建立 early_dtb_p4d/pud/pmd 映射（DTB 2 MiB 对齐超级页）
        ├── CSTATE |= CSTATE_ACR1 -> ACR1
        ├── SSR_EVBASE = handle_exception；SSR_ETEMP = 0
        ├── SSR_TP = init_task；sp = init_thread_union + THREAD_SIZE
        └── 通过 .Lkernel_virt_start_value（KERNEL_LINK_ADDR）切换到高地址
            start_kernel（C 入口）
```

### 2.7 FPU / Core4 / Tile / 调试状态（L4 实际使用与未使用项）

```text
FPU（实际 Linux 内核/用户态会用到）
├── QEMU env->fcsr、fp_status；reset: fcsr=0、round-to-nearest-even、默认 NaN
├── Linux thread_struct.fstate 为 __riscv_d_ext_state：
│   f[32] × u64（双精度 32 个寄存器）+ fcsr u32
├── pt_regs 不含 FP 寄存器；通过 TASK_THREAD_F0..F31/FCSR 偏移保存
└── L4 启动日志/探针未打印 FP 状态；内核启动正常使用 C 代码/glibc/systemd

Core4（-smp 4 才启用；L4 为 -smp 1）
├── LinxCore4State：
│   ├── QemuMutex lock；QemuCond collective_cond
│   ├── LinxCPU *cpu[4]；LinxSharedTileVersion shared_tile[64]
│   ├── collective_bpc/func/dtype/shared_id[4]/count/m/n/k
│   ├── collective_arrived/src[4]/dst[4]/peer[4]/pe_mask/size_code
│   └── collective_resume_pc[4]
└── linx_core4_reset()；linx_virt_init 要求 cpus==4 时 threads==1

Tile 扩展（L4 内核启动未使用）
├── env->tile_reg[64][LINX_TILE_MAX_WORDS=16384]
├── env->tile_hand_live/reserved/order/count；tile_pin_owner
├── tile_iot_desc[4]、tile_ior_desc[16]、tile_shared_binder[4]
├── raw_tile_transport[8]；tile_acc[...]
└── QEMU 自动 first-use：ACR2 首次 VECTOR/CUBE -> LINX_EXCP_EXTENSION_FIRST_USE
    （ECONFIG bit32/33 控制；L4 不涉及）

DFX CPU watchpoint（可选）
├── cpu->dfx_watch_addr/len/flags；cpu_watchpoint_insert
├── 默认 length=8；flags = BP_CPU|BP_STOP_BEFORE_ACCESS|(BP_MEM_ACCESS 或 BP_MEM_WRITE)
└── 与 machine 的 dfx-memwatch overlay 配合（见 5.3）
```

## 3. 中断控制器与定时器可编程数据结构

### 3.1 CPU INTC（`linx,cpu-intc`，实际唯一中断控制器）

```text
FDT 节点
/cpus/cpu@0/interrupt-controller {
    compatible = "linx,cpu-intc";
    interrupt-controller;
    #interrupt-cells = <0x01>;
    phandle = <0x01>;
};
├── 实际 phandle=1；所有 timer/virtio 节点的 interrupt-parent 都指向 1
├── #interrupt-cells=1 -> 只编码 hwirq（0..63）
└── 没有 reg、没有 MMIO；控制器完全由 CPU SSR 实现
```

```text
Linux 驱动（drivers/irqchip/irq-linx-cpu-intc.c）
├── LINX_CPU_INTC_NR_IRQS = BITS_PER_LONG = 64
├── struct irq_chip linx_intc_chip = {
│       .name = "Linx CPU INTC",
│       .irq_mask = linx_intc_irq_mask,
│       .irq_unmask = linx_intc_irq_unmask,
│       .irq_eoi = linx_intc_irq_eoi,
│   }
├── irq_mask:   ssr_clear(SSR_A1_ECONFIG, BIT(d->hwirq))
├── irq_unmask: ssr_set(SSR_A1_ECONFIG, BIT(d->hwirq))
├── irq_eoi:    ssr_write(SSR_EOIEI, d->hwirq)
├── linx_intc_irq(regs):
│   ├── hwirq = regs->traparg0 & (64-1)
│   ├── hwirq==4 (timer) 或 5 (software) -> handle_percpu_devid_irq
│   └── 其它 -> generic_handle_domain_irq(intc_domain, hwirq) -> handle_fasteoi_irq
├── irq_domain: irq_domain_add_linear(node, 64, &linx_intc_domain_ops, NULL)
│   ├── .map = linx_intc_domain_map（timer/software 设 percpu_devid）
│   └── .xlate = irq_domain_xlate_onecell
├── set_handle_irq(&linx_intc_irq)
├── cpuhp：
│   ├── starting: ssr_set(ECONFIG, BIT(ECONFIG_EXTERNAL)=bit0) +
│   │             ssr_set(ECONFIG, BIT(ECONFIG_SOFTWARE)=bit2)
│   └── dying:   清除 bit0/bit2
└── IRQCHIP_DECLARE(huawei_lxcpuintc, "linx,cpu-intc", linx_intc_init)
```

```text
QEMU 端点侧实现（hw/linx/virt.c:586 linx_virt_set_irq + target/linx/cpu.c）
状态数组：
  env->irq_level_acr[16]    // 每个 ACR 的 64 位电平位图（外部线当前电平）
  env->ssr_acr[16][0xF08]   // IPENDING 锁存位图（软件 EOIEI 清除）
  env->ssr_acr[16][0xF07]   // ECONFIG（使能位，QEMU sanitize 到 allowed mask）
注入：
  linx_virt_set_irq(cpu0, irq, level):
    irq_id = irq & 63; bit = 1ull << irq_id
    level=1:
      irq_level_acr[1] |= bit
      ssr_acr[1][IPENDING] |= bit
      cpu_interrupt(cs, CPU_INTERRUPT_HARD)
    level=0:
      irq_level_acr[1] &= ~bit
      if (ssr_acr[1][IPENDING] == 0) cpu_reset_interrupt(cs, HARD)
观察：
  - level=0 不清 IPENDING（保留边沿脉冲直到客体 EOI）
  - linx_irq_kick_if_allowed: 只要 IPENDING!=0 就 generic_handle_interrupt(HARD)
  - 真正投递许可在 cpu_exec_interrupt -> linx_irq_allowed(env,1)（看 CSTATE.I / 环）
  - linx_cpu_exec_interrupt: IPENDING==0 -> 清 HARD 返回 false；
    IPENDING!=0 且允许 -> EXCP_INTERRUPT -> linx_cpu_do_interrupt
```

```text
ECONFIG / IPENDING 位定义对照（注意位号）
Linux asm/ssr.h：
  ECONFIG_EXTERNAL=0  -> BIT(ECONFIG_EXTERNAL)=bit0(0x1)
  ECONFIG_TIMER=1     -> BIT(ECONFIG_TIMER)=bit1(0x2)
  ECONFIG_SOFTWARE=2  -> BIT(ECONFIG_SOFTWARE)=bit2(0x4)
  ECONFIG_VECTOR=32   -> bit32(0x1_0000_0000)
  ECONFIG_CUBE=33     -> bit33(0x2_0000_0000)
  IPENDING_EXTERNAL=0 / IPENDING_TIMER=1 / IPENDING_SOFTWARE=2（宏名如此，
  但 QEMU 实际 IPENDING 位图按 hwirq 置位：timer=bit4，virtio=bit8..11）
QEMU first_use.h：
  LINX_ECONFIG_VECTOR_BIT = 1<<32
  LINX_ECONFIG_CUBE_BIT   = 1<<33
  LINX_ECONFIG_RESET      = 0x0000000300000008（bit3 + bit32 + bit33）
  LINX_ECONFIG_ALLOWED_MASK = 0x000000030000000f（bits 0..3,32,33）
  linx_econfig_sanitize(value) = value & ALLOWED_MASK
  → Linux 写 ECONFIG 时，复位保留的 bit3/bit32/bit33 被保留；
    timer driver 置/清 bit1；INTC cpu_starting 置 bit0/bit2。
```

```text
实际中断控制器映射结果（L4 日志与 /proc/interrupts）
- dmesg：`NR_IRQS: 64, nr_irqs: 64, preallocated irqs: 0`
- dmesg：`linx-intc: 64 local interrupts mapped`
- /proc/interrupts：
    4:  Linx CPU INTC 4 Edge linx-timer      （percpu devid）
   10:  Linx CPU INTC 10 Edge virtio1        （fasteoi）
   11:  Linx CPU INTC 11 Edge virtio0        （fasteoi）
- 注意：FDT 中 UART 没有 interrupts 属性，Linux ttyS0 日志为 `irq = 0`，只是
  “无中断”默认值，不会进入 INTC domain，也不产生中断；UART 接收由 10 ms
  轮询定时器驱动。
- 注意：Linux linx_intc_irq_mask/unmask 用 `BIT(d->hwirq)` 写 ECONFIG；对于
  hwirq 4/10/11 会写 bit4/10/11，超出 QEMU `ECONFIG_ALLOWED_MASK=0x30000000f`
  （bits 0..3,32,33），QEMU sanitize 会丢弃这些位。QEMU 实际投递许可只检查
  IPENDING 非 0 与 `linx_irq_allowed()`（CSTATE.I / 环），不检查 ECONFIG 位；
  timer 驱动另外用 bit1（ECONFIG_TIMER）做使能/清除。因此这套 bit 写法在当前
  bring-up profile 下不影响 timer/virtio 中断工作。
```

### 3.2 Timer（`linx,linx-timer`，无 MMIO，完全基于 SSR）

```text
FDT 节点
/soc/timer {
    compatible = "linx,linx-timer";
    always-on;
    interrupts-extended = <0x01 0x04>;   // phandle 1 (cpu-intc) + hwirq 4
};
├── 没有 reg 属性 -> 没有独立 MMIO 寄存器窗口
├── Linux timer 驱动要求 of_irq args[0] == ECAUSE_TRAPNUM_ACR1_TIMER_INT(4)
└── 实际 dmesg：`linx-timer: timer: timer running at 1000000000 Hz`
```

```text
QEMU 定时器数据路径（target/linx/helper.c + cpu.c）
1) 时钟源读：SSR_A1_TIMER_TIME (0x1f20)
   ├── HELPER(linx_ssr_read): idx==0xF20 -> linx_virtual_time_ns()
   └── linx_virtual_time_ns() = qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL)
2) 比较值写：SSR_A1_TIMER_TIMECMP (0x1f21)
   ├── HELPER(linx_ssr_write): 保存 value 到 ssr_acr[bank][0xF21]
   ├── 仅 bank==1 且 env->timer 非空时操作 QEMUTimer
   ├── value==0:
   │   ├── timer_del(env->timer)
   │   ├── IPENDING &= ~(1<<4)
   │   └── cpu_reset_interrupt(HARD)
   ├── value <= now:
   │   ├── IPENDING |= (1<<4)
   │   └── linx_irq_kick_if_allowed(env,1)
   └── value > now:
       └── timer_mod_ns(env->timer, value)
3) 到期回调：linx_timer_cb(opaque=cpu)
   ├── 若 LINX_DISABLE_TIMER_IRQ=1 -> 直接返回
   ├── before = IPENDING；after = before | (1<<4)
   ├── IPENDING = after
   └── linx_irq_kick_if_allowed(cs, env, 1)
4) QEMUTimer 创建：linx_cpu_realize -> timer_new_ns(QEMU_CLOCK_VIRTUAL,
   linx_timer_cb, cs)；reset_hold 中 timer_del(env->timer)
5) 实际 tick 控制：
   ├── Linux 写 SSR_A1_ECONFIG |= BIT(ECONFIG_TIMER)（bit1）
   ├── Linux 写 SSR_A1_TIMER_TIMECMP = get_cycles64() + delta
   ├── 中断处理：ssr_clear(SSR_A1_ECONFIG, BIT(ECONFIG_TIMER)) + event_handler
   └── QEMU 的 timer_cb 本身不检查 ECONFIG bit1；它按 TIMECMP 调度，
       在 IPENDING bit4 上触发；真正投递仍由 CSTATE.I/环许可控制。
```

```text
Linux timer 驱动数据结构（drivers/clocksource/timer-linx.c）
├── clocksource linx_clocksource = {
│       .name = "linx_clocksource",
│       .rating = 300,
│       .mask = CLOCKSOURCE_MASK(64),
│       .flags = CLOCK_SOURCE_IS_CONTINUOUS,
│       .read = linx_clocksource_rdtime,
│   }
│   └── rdtime() -> get_cycles64() -> ssr_read(SSR_TIMER_TIME)
├── per-CPU clock_event_device linx_clock_event = {
│       .name = "linx_timer_clockevent",
│       .features = CLOCK_EVT_FEAT_ONESHOT,
│       .rating = 100,
│       .set_next_event = linx_clock_next_event,
│   }
│   └── next_event(delta):
│       ├── ssr_set(SSR_A1_ECONFIG, BIT(ECONFIG_TIMER))
│       └── ssr_write(SSR_TIMER_TIMECMP, get_cycles64()+delta)
├── linx_timer_interrupt(irq, dev_id):
│   ├── ssr_clear(SSR_A1_ECONFIG, BIT(ECONFIG_TIMER))
│   └── evdev->event_handler(evdev)
├── linx_timer_init_dt(np):
│   ├── 校验每个 of_irq args[0] == 4
│   ├── linx_timer_irq = irq_of_parse_and_map(np, i)（实际 virq 4）
│   ├── linx_timer_freq = linx_timebase（来自 /cpus/timebase-frequency）
│   ├── clocksource_register_hz(&linx_clocksource, 1e9)
│   ├── sched_clock_register(linx_sched_clock, 64, 1e9)
│   ├── request_percpu_irq(linx_timer_irq, linx_timer_interrupt, "linx-timer", ...)
│   └── cpuhp -> linx_timer_starting_cpu：enable_percpu_irq + clockevents_config_and_register
│       （min_delta=100, max_delta=0x7fffffff）
└── TIMER_OF_DECLARE(linx_timer, "linx,linx-timer", linx_timer_init_dt)
```

```text
实际时钟源/定时器日志
[0.000000] linx-timer: timer: timer running at 1000000000 Hz
[0.000000] clocksource: linx_clocksource: mask: 0xffffffffffffffff
           max_cycles: 0x1cd42e4dffb, max_idle_ns: 881590591483 ns
[0.323719] clocksource: Switched to clocksource linx_clocksource
/sys/devices/system/clocksource/clocksource0/available_clocksource:
  linx_clocksource
```

### 3.3 外部 INTC 驱动（`linx,intc`）未实例化说明

```text
drivers/irqchip/irq-linx-intc.c 存在，但本场景不实例化：
├── 内核配置：CONFIG_LINX_INTC_DRIVER=y，但 # CONFIG_LINX_INTC is not set
├── FDT 中没有 compatible="linx,intc" 节点（只有每 CPU 的 linx,cpu-intc）
├── 实际中断全部由 linx,cpu-intc + SSR IPENDING/EOIEI 处理
└── 因此 irq-linx-intc.c 中的外部 INTC 寄存器组（CTL_PENDING/ENABLE/TYPE/
    SETVEC/CLRVEC/ENVEC/DISVEC/THRESHOLD/IPI/SETTYPE/SETDOM/GETDOM、ACR0/ACR1
    两个 domain、255 IRQ、MSI domain）在本场景均未映射、未探测、未使用。
```

### 3.4 实际中断/定时器启动时序（源码→日志）

```text
1. QEMU machine init：不创建任何外部中断控制器，只创建 4 个 virtio-mmio 的
   qemu_irq（8..11）和 UART（无 IRQ）；每个 virtio_irq 绑定 linx_virt_set_irq(cpu0, irq)
2. QEMU 虚拟时钟 QEMU_CLOCK_VIRTUAL 从 0 开始；CPU timer 对象在 realize 时创建
3. Linux head.S：ECONFIG=0、IPENDING=0（屏蔽全部中断）
4. Linux init_IRQ() -> irqchip_init() -> 解析 linx,cpu-intc：
   - 创建 64 IRQ 线性 domain；set_handle_irq(linx_intc_irq)
   - cpu_starting 置 ECONFIG bit0(ext)/bit2(sw)；timer 稍后置 bit1(timer)
5. Linux time_init()：读取 /cpus/timebase-frequency=0x3b9aca00 -> linx_timebase
   - timer OF init 注册 clocksource/clockevent/per-CPU irq4
   - clockevent next_event 写 TIMECMP = now + delta
6. QEMU timer_mod_ns 到期 -> linx_timer_cb -> IPENDING bit4 -> HARD
7. CSTATE.I=1（Linux 开中断后）-> EXCP_INTERRUPT -> TRAPNO(interrupt,trapnum=44,
   traparg0=4) -> ACR1 -> handle_exception -> handle_interrupt ->
   generic_handle_arch_irq -> linx_intc_irq(hwirq=4) -> linx_timer_interrupt
8. Linux EOI -> ssr_write(SSR_EOIEI, 4) -> QEMU 清 IPENDING bit4
（virtio 中断 10/11 同理：设备写 isr -> virtio_update_irq -> linx_virt_set_irq）
```

## 4. 固件/引导与 FDT 可编程数据结构

### 4.1 无 UEFI/BIOS/GRUB 与固件探测

```text
L4 固件探测（scripts/lfs/stages/chapter11-diskboot.sh 步骤 0；日志 chapter11-diskboot-firmware.log）
命令：timeout 5s qemu-system-linx64 -machine virt -bios default \
        -display none -monitor none -serial stdio
结果：
  linx virt: missing -kernel <linxisa kernel image> and no boot disk (vd0)
判定：
  - linx virt 没有内置 BIOS/UEFI 固件，也没有 GRUB 移植
  - 不传 -kernel 且不接 vd0 时，linx_load_elf_disk() 直接 error_setg 该消息并退出
  - L4 不使用 -kernel，而是接入 vd0 磁盘，由 linx_load_elf_disk() 读 MBR p1
  - L4 最终命令显式传 -bios none
差异：
  - 主流目标 x86_64/aarch64/riscv64/loongarch64 的 pflash/firmware 是客体 CPU
    执行的固件镜像；linx64 的“内置 MBR 磁盘引导 ROM”是 QEMU 机器初始化阶段的
    C 函数，不是可执行 ROM 镜像，也没有对应的 ROM 地址区间 / 复位向量
```

```text
QEMU linx virt 引导模式分支（hw/linx/virt.c: linx_virt_init）
if (!machine->kernel_filename) {
    disk_boot = true;
    trace_linx_virt_load_kernel("<disk:vd0>");
} else {
    disk_boot = false;
    trace_linx_virt_load_kernel(machine->kernel_filename);
}
...
if (disk_boot)
    linx_load_elf_disk(ram, machine->ram_size, &s->cpu[pe]->env,
                       load_base, &pe_entry, &pe_image_end, &error_fatal);
else
    linx_load_elf(machine->kernel_filename, ...);
```

### 4.2 内置 MBR 磁盘引导 ROM 实现（`linx_load_elf_disk`）

```text
linx_load_elf_disk(ram, ram_size, env, load_base=0x10000, entry, image_end, errp)
（hw/linx/virt.c:3516-3573；patch 0009-linx-disk-boot.patch）
├── blk = blk_by_name("vd0")
│   └── 必须存在由 -drive if=none,id=vd0,... 创建的 BlockBackend；否则报
│       "linx virt: missing -kernel <linxisa kernel image> and no boot disk (vd0)"
├── 读取 LBA 0 的 512 字节到 uint8_t mbr[512]（blk_pread(blk, 0, 512, mbr, 0)）
├── 校验 MBR 签名：mbr[510]==0x55 && mbr[511]==0xaa
│   └── 失败："linx virt: boot disk has no MBR signature"
├── 取第一个分区表项（偏移 446 起 16 字节）
│   ├── 检查分区类型 mbr[446+4] != 0
│   │   └── 失败："linx virt: boot disk partition 1 is empty"
│   ├── start_lba = ldl_le_p(mbr + 446 + 8)     // 小端 u32，LBA 起点
│   ├── sectors   = ldl_le_p(mbr + 446 + 12)    // 小端 u32，扇区数
│   └── 要求 start_lba != 0 && sectors != 0
│       └── 失败："linx virt: invalid boot partition geometry"
├── boot_off = start_lba * 512
├── boot_len = sectors * 512
│   ├── 要求 boot_len > 0 && boot_len <= 256 * MiB
│   └── 失败："linx virt: invalid boot partition size ..."
├── buf = g_try_malloc(boot_len)；blk_pread(blk, boot_off, boot_len, buf, 0)
│   └── 一次性把整个 p1（实际 64 MiB）读入宿主缓冲区
└── ok = linx_load_elf_buf(buf, boot_len, ram, ram_size, env, load_base,
                           entry, image_end, errp)
    └── 校验并通过后释放 buf
注意：
  - 不校验 MBR 引导标志（0x80）、不校验 CHS、不读取分区 2/3/4
  - 不解析文件系统、不执行 MBR 代码、不加载 GRUB/EFI 程序
  - 分区 1 必须是裸内核 ELF（不是 ext4/FAT 中的文件）
```

```text
实际 MBR 原始内容（lfs-linx-disk.img LBA 0）
偏移 0x000..0x1BD（446 字节）：全部 0x00（无 x86 引导代码）
偏移 0x1BE..0x1CD（分区 1，16 字节）：
  00 fe ff ff ea fe ff ff 00 08 00 00 00 00 02 00
  ├── 0x00: 状态 0x00（非活动）
  ├── 0x01..0x03: CHS 起始 0xFE 0xFF 0xFF（占位/最大值）
  ├── 0x04: 类型 0xEA（raw ELF kernel）
  ├── 0x05..0x07: CHS 结束 0xFE 0xFF 0xFF
  ├── 0x08..0x0B: LBA 起始 = 0x00000800 = 2048
  └── 0x0C..0x0F: 扇区数 = 0x00020000 = 131,072（64 MiB）
偏移 0x1CE..0x1DD（分区 2，16 字节）：
  00 fe ff ff 83 fe ff ff 00 08 02 00 00 00 80 00
  ├── 类型 0x83（Linux ext4 root）
  ├── LBA 起始 = 0x00020800 = 133,120
  └── 扇区数 = 0x00800000 = 8,388,608（4 GiB）
偏移 0x1DE..0x1FD（分区 3/4）：全 0
偏移 0x1FE..0x1FF：55 AA
```

```text
实际 p1 起点（LBA 2048 = 文件偏移 0x100000）前 64 字节
7f 45 4c 46 02 01 01 00 00 00 00 00 00 00 00 00   // \x7fELF, ELF64, LE
02 00 e9 00 01 00 00 00 00 00 00 80 ff ff ff ff   // ET_EXEC, e_machine=0x00e9
40 00 00 00 00 00 00 00 78 f9 e2 00 00 00 00 00   // phoff=64, shoff=0x00e2f978
00 00 00 00 40 00 38 00 0d 00 40 00 20 00 1f 00   // flags=0, phentsize=0x40,
                                                  // phnum=0x0d, shentsize=0x40,
                                                  // shnum=0x20, shstrndx=0x1f
```

### 4.3 ELF 校验与装载数据结构

```text
linx_load_elf_buf(buf, len, ram, ram_size, env, load_base, entry, image_end, errp)
（hw/linx/virt.c:3452-3485）
├── linx_validate_pto_isa_identity(buf, len, errp)
│   ├── 检查 ELF magic / ELFDATA2LSB / EI_CLASS(32/64)
│   ├── 遍历 section header table，找 SHT_NOTE 段
│   ├── 逐条解析 note：namesz(4) descsz(4) type(4) name(pad4) desc(pad4)
│   ├── 若 name 以 "PTO" 开头：
│   │   ├── 必须 namesz==4 && name[3]=='\0'
│   │   ├── type == PTO_NT_ISA_IDENTITY (1)
│   │   ├── descsz == strlen(identity)=0xa5 (165)
│   │   └── desc == 固定 JSON 字符串（逐字节）
│   ├── 要求 identity_count >= 1 且无 note_problem
│   └── 失败："Linx ELF does not carry one consistent PTO ISA 0.58.6 identity"
├── ET_REL（e_type==1）-> linx_load_elf64_rel()
└── 其它（ET_EXEC/ET_DYN）-> linx_load_elf64_exec()
```

```text
固定 PTO identity（hw/linx/virt.c:179-183；实际 .note.pto.isa 内容完全匹配）
{"encoding_abi":"pto-isa-0.58.6-mode-function-v1",
 "encoding_projection_sha256":
 "a757f2e50ec8050d2131b6b9ad38657511df80cf3f9424d5f009ea6e0cc35839",
 "release":"0.58.6"}
（实际 JSON 为单行无空格；descsz=0xa5=165）
```

```text
实际内核 ELF 头部（vmlinux-7.1.8-linx；14,877,048 B；SHA256 4d0d7726...）
ELF Header：
  Class:      ELF64
  Data:       2's complement, little endian
  Type:       EXEC (Executable file)
  Machine:    <unknown>: 0xe9（LinxISA ELF machine 233）
  Version:    1
  Entry:      0xffffffff80000000
  Phoff:      64 (0x40)
  Shoff:      14,875,000 (0xe2f978)
  Flags:      0x0
  Ehsize:     64
  Phentsize:  56
  Phnum:      13
  Shentsize:  64
  Shnum:      32
  Shstrndx:   31
```

```text
实际 Program Headers（readelf -lW；13 个）
#  Type       Offset    VirtAddr            PhysAddr            FileSiz  MemSiz   Flg Align
0  LOAD       0x001000  0xffffffff80000000  0x0000000000000000  0x583da0 0x583da0 R E 0x1000
1  LOAD       0x600000  0xffffffff80600000  0x0000000000600000  0x02eb38 0x02eb38 R E 0x200000
2  LOAD       0x62eb38  0xffffffff8062eb38  0x000000000062eb38  0x0006c4 0x0006c4 R E 0x1000
3  LOAD       0x630000  0xffffffff80800000  0x0000000000800000  0x015dc8 0x015dc8 RW  0x4000
4  LOAD       0x646000  0xffffffff80a00000  0x0000000000a00000  0x0dd6f0 0x0dd6f0 RW  0x1000
5  LOAD       0x7236f0  0xffffffff80add6f0  0x0000000000add6f0  0x000898 0x000898 R   0x1000
6  LOAD       0x723f88  0xffffffff80addf88  0x0000000000addf88  0x000090 0x000090 R   0x1000
7  LOAD       0x724020  0xffffffff80ade020  0x0000000000ade020  0x00010c 0x00010c R   0x1000
8  LOAD       0x725000  0xffffffff80c00000  0x0000000000c00000  0x09eb20 0x09eb20 RW  0x1000
9  LOAD       0x7c3b20  0xffffffff80c9eb20  0x0000000000c9eb20  0x010a2c 0x010a2c RW  0x1000
10 LOAD       0x004000  0xffffffff80cb0000  0x0000000000cb0000  0x000000 0x045351 RW  0x4000
11 GNU_STACK  0x000000  0x0000000000000000  0x0000000000000000  0x000000 0x000000 RW  0
12 NOTE       0x724020  0xffffffff80ade020  0x0000000000ade020  0x00010c 0x00010c R   0x4
说明：
  - PH0 覆盖 .head.text + .text；p_vaddr 高地址，p_paddr=0 -> use_phys_layout=true
  - PH10 为 .bss：p_filesz=0，p_memsz=0x45351；loader 在 RAM[0xcb0000..0xcf5350] 清零
  - 所有 PT_LOAD 的 p_paddr 即装载物理地址；最大结束 = 0xcb0000+0x45351 = 0xcf5351
```

```text
实际关键 Section Headers（readelf -SW）
[Nr] Name          Type      Address            Off      Size     ES Flg Lk Inf Al
[ 1] .head.text    PROGBITS  ffffffff80000000   001000   0008d4   00 AX  0   0   8
[ 2] .text         PROGBITS  ffffffff80001000   002000   582da0   00 AX  0   0   16
[ 3] .init.text    PROGBITS  ffffffff80600000   600000   02eb38   00 AX  0   0   2097152
[ 6] .exit.text    PROGBITS  ffffffff8062eb38   62eb38   0006c4   00 AX  0   0   2
[ 7] .init.data    PROGBITS  ffffffff80800000   630000   015dc8   00 WA  0   0   16384
[10] .rodata       PROGBITS  ffffffff80a00000   646000   0dd6f0   00 WAMS 0  0   64
[19] __param       PROGBITS  ffffffff80add6f0   7236f0   000898   00 A   0   0   8
[20] __modver      PROGBITS  ffffffff80addf88   723f88   000090   00 A   0   0   8
[22] .notes        NOTE      ffffffff80ade020   724020   00010c   00 A   0   0   4
[23] .data         PROGBITS  ffffffff80c00000   725000   09eb20   00 WA  0   0   4096
[24] __bug_table   PROGBITS  ffffffff80c9eb20   7c3b20   010a28   00 WA  0   0   1
[25] .sdata        PROGBITS  ffffffff80caf548   7d4548   000004   00 WA  0   0   4
[27] .bss          NOBITS    ffffffff80cb0000   7d8000   045351   00 WA  0   0   16384
[28] .comment      PROGBITS  0000000000000000   7d454c   0000da   01 MS  0   0   1
[29] .symtab       SYMTAB    0000000000000000   7d4628   5835a8   18     30  228313 8
[30] .strtab       STRTAB    0000000000000000   d57bd0   0d7c5a   00     0   0   1
[31] .shstrtab     STRTAB    0000000000000000   e2f82a   000147   00     0   0   1
说明：disk boot 对 vmlinux 执行 `strip --strip-debug`；因原 ELF 无 .debug_* 段，
      文件大小仍为 14,877,048 B，.symtab/.strtab 仍保留（非 strip --strip-all）。
```

```text
实际 .notes 段（文件偏移 0x724020，VMA 0xffffffff80ade020，0x10c 字节）
0x00: 06 00 00 00 01 00 00 00 00 01 00 00 "Linux\0..."  // namesz=6, descsz=1, type=0x100
      desc @0x14 = 00；下一 note @0x18
0x18: 06 00 00 00 04 00 00 00 01 01 00 00 "Linux\0..."  // namesz=6, descsz=4, type=0x101
      desc @0x2C = 00 00 00 00；下一 note @0x30
0x30: 04 00 00 00 a5 00 00 00 01 00 00 00 "PTO\0"       // namesz=4, descsz=0xa5, type=1
      desc @0x40 = 7b 22 65 6e 63 6f 64 69 6e 67 ...（单行 JSON，165 字节，
      对齐填充到 0xa8；下一 note @0xE8）
0xE8: 04 00 00 00 14 00 00 00 03 00 00 00 "GNU\0"       // namesz=4, descsz=0x14, type=3
0xF8: 81 83 79 19 3b 3a 95 95 19 db e4 33 ff a4 1a 00 bc ce aa d9  // Build ID（20 字节）
  Build ID: 818379193b3a959519dbe433ffa41a00bcceaad9
  QEMU 校验只看 owner=="PTO\0"、type==1、descsz==0xa5 且 desc 精确等于固定 JSON；
  其余 Linux/GNU note 被忽略。
```

```text
linx_load_elf64_exec()（hw/linx/virt.c:3276-3448）
├── 校验 e_ident / ELFCLASS64 / ELFDATA2LSB / e_type∈{ET_EXEC,ET_DYN}
├── 校验 e_phoff/e_phentsize/e_phnum 与 program header 表范围
├── 遍历 PT_LOAD（p_memsz != 0）：
│   ├── if (p_paddr != 0 || p_vaddr != p_paddr) use_phys_layout = true
│   ├── addr = use_phys_layout ? p_paddr : p_vaddr
│   └── min_load = min(min_load, addr)
├── ET_DYN 且 min_load < load_base(0x10000) -> bias = load_base - min_load
├── 再次遍历 PT_LOAD：
│   ├── 校验 p_offset+p_filesz <= len；p_filesz <= p_memsz
│   ├── seg_addr = use_phys_layout ? p_paddr : p_vaddr
│   ├── seg_start = seg_addr + bias；seg_end = seg_start + p_memsz
│   ├── 校验 seg_end <= ram_size（512 MiB）
│   ├── memcpy(ram+seg_start, buf+p_offset, p_filesz)
│   ├── if p_memsz > p_filesz: memset(ram+seg_start+p_filesz, 0, memsz-filesz)
│   └── end = max(end, seg_end)
├── entry_addr = e_entry + bias
├── 若 use_phys_layout：
│   ├── 找包含 e_entry 的 PT_LOAD（p_vaddr <= e_entry < p_vaddr+p_memsz）
│   ├── entry_addr = p_paddr+bias + (e_entry - p_vaddr)
│   └── 找不到 -> "entry point does not map to a PT_LOAD segment"
├── 校验 entry_addr+2 <= ram_size
├── 找 entry 所在 PT_LOAD 的 seg_start 作为 entry_seg_start
├── *entry = linx_ensure_bstart(ram, ram_size, entry_addr, entry_seg_start)
│   └── 要求 *entry 处是 BSTART，否则 "entry does not point to BSTART instruction"
└── *image_end = end
实际 L4：
  use_phys_layout = true（PH0 p_paddr=0 != p_vaddr=0xffffffff80000000）
  bias = 0（ET_EXEC）
  装载：PH0..PH10 按 p_paddr 拷贝/清零 -> RAM[0..0xcf5350]
  entry_addr = PH0.p_paddr(0) + (0xffffffff80000000 - 0xffffffff80000000) = 0
  *entry = 0x0（RAM[0] 为 .head.text _start，是 BSTART）
  *image_end = 0xcf5351
```

### 4.4 QEMU 复位与 CPU 初始寄存器状态

```text
linx_virt_reset(opaque=LinxVirtMachineState)（hw/linx/virt.c:3575-3610）
├── if (!s->entry_valid) error_report + exit
├── trace_linx_virt_reset(s->entry, s->initial_sp, s->exit_trampoline)
├── linx_core4_reset(&s->core4)
└── for pe in 0..pe_count-1:
    ├── cpu_reset(CPU(s->cpu[pe])) -> linx_cpu_reset_hold():
    │   ├── memset(env, 0, offsetof(CPULinxState, end_reset_fields))
    │   ├── linx_first_use_reset(env)（ECONFIG 复位值等）
    │   ├── gpr[ZERO]=0；pc=boot_pc；SP=boot_sp；RA=boot_ra；
    │   │   A0/A1/A2=boot_a0/a1/a2；pe_id=boot_pe_id
    │   ├── fcsr=0；acr=0；FPU 默认舍入/NaN；exception_index=-1；halted=0
    │   └── if (env->timer) timer_del(env->timer)
    ├── env->pc = s->entry                         // 实际 0x0
    ├── env->gpr[SP] = s->initial_sp - pe*0x10000  // PE0: 0x1ffefff0
    ├── env->gpr[RA] = s->exit_trampoline          // 0x1ffffff0
    ├── env->gpr[ZERO] = 0
    ├── env->gpr[A0] = pe                          // PE0: 0
    ├── env->gpr[A1] = s->fdt_addr                 // 0x1ffcf910
    ├── env->gpr[A2] = 0
    └── env->pe_id = pe
实际 trace 输出：
  linx_virt_loaded_elf entry=0x0 image_end=0xcf5351
  linx_virt_fdt fdt=0x1ffcf910 size=0x6d6
  linx_virt_reset entry=0x0 sp=0x1ffefff0 tramp=0x1ffffff0
```

```text
实际 exit trampoline（写入 RAM[0x1ffffff0]，8 字节）
00 08          C.BSTART (FALL)
2b 10 10 00    EBREAK imm=0
00 00          C.BSTOP
```

### 4.5 RAM / 栈 / FDT 布局计算（`linx_virt_init` 实际值）

```text
常量（hw/linx/virt.c）
  LINX_VIRT_PE_STACK_SIZE = 0x10000（64 KiB）
  LINX_LINUX_PMD_ALIGN    = 0x200000（2 MiB）
  fdt_gap                 = 0x10000（64 KiB）
  load_base               = 0x10000（仅 ET_REL/ET_DYN 使用；本场景 ET_EXEC 不用）
  ram_size                = 0x2000_0000（512 MiB）

计算步骤与实际值
1) entry=0x0；image_end=0xcf5351（linx_load_elf_disk 返回）
2) cur = align_up(image_end, 0x200000)
       = align_up(0xcf5351, 0x200000)
       = 0x1000000（无 initrd 时 cur 仅用于 FDT 不重叠校验）
3) fdt = linx_virt_get_fdt(...)；fdt_totalsize = 0x6d6 (1,750 B)
4) tramp = (ram_size - 8) & ~0xf
       = (0x20000000 - 8) & ~0xf
       = 0x1ffffff0
5) sp = (tramp - 0x10000) & ~0xf
       = (0x1ffffff0 - 0x10000) & ~0xf
       = 0x1ffefff0
6) stack_bottom = sp - pe_count * 0x10000
       = 0x1ffefff0 - 0x10000 = 0x1ffdfff0
7) fdt_addr = (stack_bottom - fdt_size - fdt_gap) & ~0xf
       = (0x1ffdfff0 - 0x6d6 - 0x10000) & ~0xf
       = 0x1ffcf910
8) memcpy(ram + fdt_addr, fdt, fdt_size)；qemu_fdt_randomize_seeds 注册 reset 回调
9) cur = align_up(fdt_addr + fdt_size, 0x10) = align_up(0x1ffcffe6, 0x10) = 0x1ffcfff0
   （fdt_addr+size=0x1ffcffe6 -> 实际 fdt 覆盖 0x1ffcf910..0x1ffcffe5）
10) 校验 image_end <= stack_bottom（0xcf5351 <= 0x1ffdfff0）通过
```

```text
实际 RAM 布局图（512 MiB，地址从低到高；PE=1）
0x0000_0000  ┌────────────────────────────────────────────┐
             │ .head.text (0x0..0x8d3)                    │
0x0000_1000  │ .text/.rodata/data/.bss（至 0x00cf_5350）  │  Kernel image
0x00cf_5351  ├── image_end（下一个 2 MiB 对齐点 0x0100_0000）│
             │ 空闲（~240 MiB）                           │
0x1000_0000  ├── UART MMIO 0x100 字节                     │
0x1000_1000  │ RAM（32 KiB，FDT 第 2 段）                 │
0x1000_9000  ├── finisher 预留（4 KiB 对齐洞）             │
0x1000_a000  │ RAM（至 0x1fff_ffff）                      │
             │ ...                                        │
0x1ffc_f910  ├── DTB（0x6d6 = 1,750 B）                    │
0x1ffc_ffe6  │ 填充至 0x1ffd_fff0（含 64 KiB fdt_gap）    │
0x1ffd_fff0  ├── stack_bottom（PE0 64 KiB 栈区起点）        │
0x1ffe_fff0  │ SP 初值（向低地址增长）                    │
0x1fff_fff0  ├── exit trampoline（8 字节）                │
0x1fff_fff8  │ 保留/空闲                                  │
0x2000_0000  └────────────────────────────────────────────┘
```

### 4.6 QEMU FDT 生成与内存预留细节

```text
linx_fdt_set_memory_reg(fdt, mem_size)（hw/linx/virt.c:753-806）
├── reserved[] =
│   ├── { LINX_UART_BASE(0x10000000), LINX_UART_SIZE(0x100) }
│   ├── { LINX_VIRT_FINISHER_ADDR(0x10009000), LINX_TEST_FINISHER_SIZE(4) }
│   └── { LINX_VIRTIO_MMIO_BASE(0x30001000), LINX_VIRTIO_MMIO_TOTAL_SIZE(0x800) }
├── LINX_MMIO_RESERVED_ALIGN = 0x1000（按 4 KiB 对齐挖洞）
├── cursor = 0
├── 对每个 reserved：
│   ├── hole_base = align_down(base, 0x1000)
│   ├── hole_end  = align_up(base+size, 0x1000)
│   ├── if hole_base >= mem_size -> 忽略（virtio 0x30001000 > 0x20000000）
│   ├── if hole_base > cursor -> 添加 [cursor, min(hole_base,mem_size))
│   ├── cursor = min(hole_end, mem_size)
│   └── cursor >= mem_size -> break
├── if cursor < mem_size -> 添加 [cursor, mem_size)
└── qemu_fdt_setprop_sized_cells_from_array(fdt, "/memory@0", "reg", ...)
实际生成：
  [0, 0x10000000)                  // 0x0..0x0fffffff（含内核镜像/RAM）
  [0x10001000, 0x8000)             // 0x10001000..0x10008fff
  [0x1000a000, 0xfff6000)          // 0x1000a000..0x1fffffff
```

```text
FDT 生成/装载关键属性（linx_virt_build_fdt + linx_virt_get_fdt）
├── machine->dtb 非空时：load_device_tree() 覆盖内置生成，并补写 /chosen 属性
├── machine->dtb 为空（L4）：linx_virt_build_fdt() 全量生成
├── fdt_totalsize -> fdt_pack(fdt) -> 再取 fdt_totalsize（实际 0x6d6）
├── 拷贝到 ram + fdt_addr；machine->fdt = fdt
├── qemu_register_reset_nosnapshotload(qemu_fdt_randomize_seeds, ram + fdt_addr)
│   └── 每次 reset 会随机化 /chosen/rng-seed（32 字节）
└── FDT 不包含：/reserved-memory、interrupt-map、pci、acpi、efi、gic/plic、clocks 节点
```

### 4.7 Linux 侧早期启动与实测日志

```text
Linux 链接/入口地址（System.map）
_start            0xffffffff80000000  // .head.text 起点；QEMU 物理 entry=0
_start_kernel     0xffffffff800000e0
_text/_stext      0xffffffff80001000
handle_exception  0xffffffff80008c04
_etext            0xffffffff80583da0
__init_begin      0xffffffff80600000
start_kernel      0xffffffff8060027c
early_pg_dir      0xffffffff80808000
__init_end/_sdata 0xffffffff80816000
init_thread_union 0xffffffff80c00000
init_task         0xffffffff80c06500
_edata            0xffffffff80caf54c
__bss_start       0xffffffff80cb0000
trampoline_pg_dir 0xffffffff80cb8000
swapper_pg_dir    0xffffffff80cbc000
__bss_stop/_end   0xffffffff80cf5351
```

```text
Linux 启动路径（arch/linx/kernel/head.S -> setup.c -> init/main.c）
QEMU reset: PC=0, SP=0x1ffefff0, RA=0x1ffffff0, A0=0, A1=0x1ffcf910, A2=0
  -> _start(0xffffffff80000000 / PA 0x0)
     -> block_next_direct _start_kernel (PA 0xe0 / VA 0xffffffff800000e0)
        -> _start_kernel:
           ├── 屏蔽 ECONFIG/IPENDING；加载 GP
           ├── 保存 hartid(A0)->s0、DTB PA(A1)->s1、boot_cpu_hartid
           ├── setup_vm(dtb_pa=s1): 建立 early_pg_dir/trampoline_pg_dir/
           │   early_dtb_* 映射、fixmap、kernel 映射
           ├── 手工强制 trampoline/early 低地址 & 高内核 & DTB 页表项
           ├── CSTATE.ACR=1；SSR_EVBASE=handle_exception；SSR_ETEMP=0
           ├── SSR_TP=init_task；SP=init_thread_union+THREAD_SIZE
           └── 切换到高地址 start_kernel
              -> start_kernel()
                 ├── setup_arch(&command_line)
                 │   ├── parse_dtb(): early_init_dt_scan(dtb_early_va, dtb_early_pa)
                 │   │   -> 打印 "Machine model: qemu,linx-virt"
                 │   ├── setup_initial_init_mm(_stext,_etext,_edata,_end)
                 │   ├── early_ioremap_setup(); jump_label_init(); parse_early_param()
                 │   ├── paging_init() -> setup_vm_final()，建立 swapper_pg_dir
                 │   ├── unflatten_device_tree()
                 │   ├── init_resources() -> /proc/iomem 内核资源树
                 │   └── lisc_init(); riscv_fill_hwcap()
                 ├── time_init(): /cpus/timebase-frequency=0x3b9aca00
                 │   -> linx_timebase=1e9；timer_probe() -> linx_timer_init_dt()
                 ├── init_IRQ(): irqchip_init() -> linx_intc_init()
                 ├── console/serial: earlycon(0x10000000) + linx_vuart_probe
                 ├── virtio-mmio 平台设备探测 -> virtio0/virtio1
                 ├── VFS: 挂载 ext4 /dev/vda2（root=）
                 ├── run /sbin/init -> systemd
                 └── systemd: serial-getty@ttyS0 -> login
```

```text
实际启动日志关键行（`loglevel=7` 详细串口日志；L4 默认使用 `loglevel=2`）
[0.000000] Linux version 7.1.8 (builder@buildhost) (clang version 23.0.0git ...) #1
[0.000000] Machine model: qemu,linx-virt
[0.000000] earlycon: linx_vuart0 at MMIO 0x0000000010000000 (options '')
[0.000000] printk: legacy bootconsole [linx_vuart0] enabled
[0.000000] OF: reserved mem: Reserved memory: No reserved-memory node in the DT
[0.000000] Zone ranges:
[0.000000]   DMA32    [mem 0x0000000000000000-0x000000001fffffff]
[0.000000]   Normal   empty
[0.000000] Early memory node ranges
[0.000000]   node   0: [mem 0x0000000000000000-0x000000000fffffff]
[0.000000]   node   0: [mem 0x0000000010001000-0x0000000010008fff]
[0.000000]   node   0: [mem 0x000000001000a000-0x000000001fffffff]
[0.000000] Power by LISC.
[0.000000] riscv: ISA extensions acim
[0.000000] riscv: ELF capabilities acim
[0.000000] Kernel command line: lpj=1000000 loglevel=7 console=ttyS0 earlycon panic=-1 root=/dev/vda2 rw init=/sbin/init
[0.000000] Built 1 zonelists, mobility grouping on.  Total pages: 131070
[0.000000] NR_IRQS: 64, nr_irqs: 64, preallocated irqs: 0
[0.000000] linx-intc: 64 local interrupts mapped
[0.000000] linx-timer: timer: timer running at 1000000000 Hz
[0.000000] clocksource: linx_clocksource: mask: 0xffffffffffffffff max_cycles: 0x1cd42e4dffb, max_idle_ns: 881590591483 ns
[0.000241] sched_clock: 64 bits at 1000MHz, resolution 1ns, wraps every 4398046511103ns
[0.010123] Calibrating delay loop (skipped) preset value.. 200.00 BogoMIPS (lpj=1000000)
[0.146485] ASID allocator using 24 bits (16777216 entries)
[0.163577] Memory: 497824K/524280K available (5643K kernel code, 2661K rwdata, 2048K rodata, 2136K init, 276K bss, 23892K reserved, 0K cma-reserved)
[0.323719] clocksource: Switched to clocksource linx_clocksource
[0.472846] 10000000.serial: ttyS0 at MMIO 0x10000000 (irq = 0, base_baud = 0) is a linx-virt-uart
[0.476325] printk: legacy console [ttyS0] enabled
[0.572096] virtio_blk virtio0: 1/0/0 default/read/poll queues
[0.591696] virtio_blk virtio0: [vda] 8521728 512-byte logical blocks (4.36 GB/4.06 GiB)
[0.638895]  vda: vda1 vda2
[0.813957] check access for rdinit=/init failed: -2, ignoring
[1.105993] EXT4-fs (vda2): mounted filesystem 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10 r/w with ordered data mode. Quota mode: disabled.
[1.109297] VFS: Mounted root (ext4 filesystem) on device 254:2.
[1.293244] Run /sbin/init as init process
[3.609516] systemd[1]: Detected architecture riscv64.
```

```text
实际 /proc/meminfo（L4 探针）
MemTotal: 502524 kB
MemFree:  338964 kB
（与 dmesg Memory: 497824K/524280K available 的差异来自 memblock 保留/内核释放时序）
```

### 4.8 启动全流程时间线（QEMU C -> Linux -> systemd）

```text
阶段 A：QEMU 主机侧机器初始化（guest CPU 尚未开始执行）
1. qemu 解析命令行：-machine virt -m 512M -smp 1 -drive vd0 -device virtio-blk-device
   -device virtio-net-device -append ... -bios none
2. linx_virt_init()
   ├── 校验 smp.cpus ∈ {1,4}；pe_count=1
   ├── RAM 512M 映射到 system memory 0x0
   ├── 创建 1 个 LinxCPU；设置 core4 指针
   ├── linx_uart_init(): 映射 UART 0x10000000；接 serial_hd(0)；可选 finisher
   ├── 创建 4 个 virtio-mmio 设备：0x30001000+i*0x200，IRQ 8+i
   │   └── qdev_prop_set_bit(force-legacy=false, ioeventfd=false,
   │       format_transport_address=true)
   ├── disk_boot=true -> linx_load_elf_disk()
   │   ├── 读 MBR -> p1 ELF -> PTO note 校验 -> PT_LOAD 拷贝 -> entry=0
   │   └── image_end=0xcf5351
   ├── fdt=linx_virt_build_fdt(); fdt_size=0x6d6
   ├── 计算 tramp=0x1ffffff0, sp=0x1ffefff0, stack_bottom=0x1ffdfff0,
   │   fdt_addr=0x1ffcf910；拷贝 FDT
   ├── 写入 exit trampoline
   └── 设置 boot_pc=0, boot_sp=0x1ffefff0, boot_ra=0x1ffffff0,
       boot_a0=0, boot_a1=0x1ffcf910, boot_a2=0；注册 qemu_register_reset
3. QEMU 启动 vCPU，执行 reset -> linx_virt_reset -> CPU 开始从物理 0x0 取指

阶段 B：Linux 早期汇编（物理地址低别名 + 高地址映射）
4. _start(PA 0) -> _start_kernel(PA 0xe0)
5. setup_vm() 建立 early/trampoline 页表；手工补低/高/DTB 映射
6. 写 SSR_MMTBASE/trampoline_pg_dir + SSR_MMCONFIG=0x8000000000000002
7. 切 ACR1、SSR_EVBASE=handle_exception、SSR_TP=init_task
8. 跳转高地址 start_kernel(VA 0xffffffff8060027c)

阶段 C：Linux C 初始化
9. start_kernel -> setup_arch -> parse_dtb（Machine model: qemu,linx-virt）
10. paging_init -> setup_vm_final -> swapper_pg_dir
11. init_resources -> /proc/iomem（Kernel image/code/rodata/data/bss）
12. time_init -> timebase 1GHz -> linx_clocksource/linx_timer_clockevent
13. init_IRQ -> linx,cpu-intc（64 local IRQs）
14. earlycon/console -> linx,virt-uart 0x10000000 -> ttyS0
15. virtio-mmio probe：
    - 0x30001600 -> virtio0（blk，IRQ11）-> [vda] 8521728 sectors
    - 0x30001400 -> virtio1（net，IRQ10）-> eth0
    - MBR 扫描 -> vda1（vda2）
16. VFS: root=/dev/vda2 -> ext4 挂载 UUID 5b1e7a3c-... -> /sbin/init
17. systemd[1] 启动 -> serial-getty@ttyS0 -> "linx login:"
```

## 5. 串口、测试 Finisher、DFX 与 virtio-mmio 设备可编程数据结构

### 5.1 UART（`linx,virt-uart` @ 0x10000000）

```text
QEMU UART 设备模型（hw/linx/virt.c: 常量/struct/ops，约 99-110, 448-605）
常量：
  LINX_UART_BASE        0x10000000
  LINX_UART_SIZE        0x100
  LINX_UART_DATA_REG    0x0
  LINX_UART_STATUS_REG  0x4
  LINX_UART_STATUS_TX_READY 0x1
  LINX_UART_STATUS_RX_READY 0x2
  LINX_UART_RX_BUFSZ    256
状态结构 LinxUARTState：
  ├── MemoryRegion mmio; MemoryRegion finisher_mmio;
  ├── QemuMutex lock; LinxCPU *cpu;
  ├── bool *cross_model_dump_pending;
  ├── CharFrontend chr;
  ├── uint8_t rx_buf[256];
  └── uint32_t rx_head, rx_tail;
MMIO 操作（linx_uart_ops，little-endian，valid 1..4 字节）：
  ├── read(addr=0x0, size 1..4): 从 rx_buf[rx_tail] 取 1 字节（若非空），
  │   tail=(tail+1)%256；调用 qemu_chr_fe_accept_input；空则返回 0
  ├── read(addr=0x4..0x7): 返回 st = TX_READY(0x1) | (RX_READY(0x2) 若 rx 非空)
  ├── write(addr=0x0): c=value&0xff；trace；qemu_chr_fe_write_all(&chr,&c,1)，
  │   未连接 chardev 时 fputc(c, stdout)+fflush
  └── write(addr!=0): 忽略
接收回调：
  ├── linx_uart_can_receive(): 计算环形缓冲区空闲空间（最多 255 字节）
  ├── linx_uart_receive(buf,size): 按 rx_head 顺序写入 rx_buf，满则停止
  └── qemu_chr_fe_set_handlers(..., linx_uart_can_receive, linx_uart_receive,
                               NULL, NULL, s, NULL, true)；set_echo(false)
初始化（linx_uart_init）：
  ├── memory_region_init_io(&s->mmio, ..., "linx-uart", 0x100)
  ├── add_subregion(system_memory, 0x10000000, &s->mmio)
  ├── if env LINX_VIRT_TEST_FINISHER -> 映射 finisher 0x10009000/4（overlap priority=1）
  ├── rx_head=rx_tail=0
  ├── chr = serial_hd(0); if !chr -> qemu_chr_new("linx-uart","stdio",NULL)
  └── qemu_chr_fe_init(&s->chr, chr, &err)
中断：
  └── 无 qemu_irq；UART 状态/数据均不触发 CPU INTC；FDT 节点无 interrupts 属性
```

```text
Linux UART 驱动（drivers/tty/serial/linx_virt_uart.c）
常量：
  LINX_VUART_DATA_REG   0x0
  LINX_VUART_STATUS_REG 0x4
  LINX_VUART_BASE       0x10000000
  LINX_VUART_SIZE       0x1000（驱动常量；DTB reg size 为 0x100）
  LINX_VUART_STATUS_TX_READY 0x1
  LINX_VUART_STATUS_RX_READY 0x2
  LINX_VUART_RX_BUFSZ   256
数据结构：
  struct linx_vuart_port {
      struct uart_port port;
      struct timer_list poll_timer;
      bool poll_enabled;
  };
  static struct linx_vuart_port linx_vuart_port_storage[1];
  static struct linx_vuart_port *linx_vuart_ports[1];
  static bool linx_vuart_port_inuse[1];
  static struct uart_driver linx_vuart_uart_driver = {
      .driver_name = "linx-virt-uart", .dev_name = "ttyS", .major = TTY_MAJOR,
      .minor = 64, .nr = 1, .cons = &linx_vuart_console,
  };
  static const struct uart_ops linx_vuart_uart_ops = {
      .tx_empty = linx_vuart_tx_empty,
      .set_mctrl = no-op, .get_mctrl = TIOCM_CAR|TIOCM_DSR|TIOCM_CTS,
      .stop_tx = no-op, .start_tx = linx_vuart_start_tx,
      .stop_rx = no-op, .break_ctl = no-op,
      .startup = linx_vuart_startup, .shutdown = linx_vuart_shutdown,
      .set_termios = linx_vuart_set_termios,
      .type = linx_vuart_type ("linx-virt-uart"),
      .release_port = no-op, .request_port = 0,
      .config_port = (UART_CONFIG_TYPE -> port->type = PORT_16550),
      .verify_port = 0,
  };
probe（linx_vuart_probe）：
  ├── of_alias_get_id("serial") -> id=0（/aliases/serial0）
  ├── platform_get_resource(IORESOURCE_MEM,0) -> 0x10000000..0x100000ff
  ├── devm_ioremap_resource -> port.membase
  ├── port.iotype=UPIO_MEM；fifosize=1；flags=UPF_BOOT_AUTOCONF；line=0
  ├── timer_setup(&lport->poll_timer, linx_vuart_poll_timer, 0)
  ├── poll_enabled=false
  └── uart_add_one_port(&linx_vuart_uart_driver, &lport->port)
startup / 轮询：
  ├── linx_vuart_startup: 若 TX_READY 则写 'S'；poll_enabled=true；
  │   mod_timer(jiffies + 10ms)
  ├── linx_vuart_poll_timer -> linx_vuart_rx_poll:
  │   ├── 循环读 STATUS，若 RX_READY 则 read DATA
  │   ├── port->icount.rx++；uart_handle_sysrq_char；uart_insert_char
  │   ├── pushed -> tty_flip_buffer_push
  │   └── 重新 mod_timer(10ms)
  └── linx_vuart_shutdown: poll_enabled=false；timer_delete_sync
发送：
  └── linx_vuart_start_tx: 等待 TX_READY；从 x_char/xmit_fifo 取字节写 DATA，
      port->icount.tx++
console / earlycon：
  ├── console .name="ttyS"，.index=-1（由 uart_add_one_port / console 初始化使用）
  ├── earlycon：OF_EARLYCON_DECLARE(linx_vuart, "linx,virt-uart", setup)
  │   .write = linx_vuart_early_write -> uart_console_write(..., putchar)
  └── console setup: 默认 baud=115200, bits=8, parity='n', flow='n'
实际日志/设备：
  ├── [0.000000] earlycon: linx_vuart0 at MMIO 0x0000000010000000 (options '')
  ├── [0.472846] 10000000.serial: ttyS0 at MMIO 0x10000000 (irq = 0, base_baud = 0)
  │   is a linx-virt-uart
  ├── /sys/bus/platform/devices/10000000.serial
  └── Linux ttyS0 的 RX 完全靠 10 ms 轮询；无 IRQ 负载
```

### 5.2 Test Finisher（可选，`LINX_VIRT_TEST_FINISHER`）

```text
FDT/内存预留
├── 0x10009000（LINX_VIRT_FINISHER_ADDR，target/linx/cpu.h:27）
├── 大小 4 字节（LINX_TEST_FINISHER_SIZE）
├── FDT /memory@0 无论是否映射都会预留 4 KiB 对齐洞 0x10009000..0x10009fff
└── 仅当环境变量 LINX_VIRT_TEST_FINISHER 存在且非 "0" 时映射 MemoryRegion：
    memory_region_init_io(&s->finisher_mmio, ..., &linx_finisher_ops, s,
                          "linx-test-finisher", 4)
    memory_region_add_subregion_overlap(..., 0x10009000, ..., 1)
```

```text
linx_finisher_ops（4 字节访问，little-endian）
├── read: 恒返回 0
└── write(addr==0):
    linx_finish_guest(s, value):
    ├── status = value & 0xffff
    ├── status == 0x7777 (LINX_VIRT_FINISHER_RESET):
    │   ├── qemu_system_reset_request(SHUTDOWN_CAUSE_GUEST_RESET)
    │   └── cpu_exit(cpu)
    ├── status == 0x5555 (PASS): exit_code = 0
    ├── status == 0x3333 (FAIL): exit_code = 1
    ├── 其它值：qemu_log_mask(LOG_GUEST_ERROR, "ignored invalid finisher value ...")
    ├── if cross_model_dump_pending: * = true
    ├── 可选打印 insn_count（环境变量 LINX_PRINT_INSN_COUNT=1 -> stderr 输出 LINX_INSN_COUNT=...）
    ├── qemu_system_shutdown_request(...) / exit_code 设置
    └── trace_linx_virt_exit_write(value)
L4 实际情况：
  ├── 未设置 LINX_VIRT_TEST_FINISHER -> 0x10009000 不创建 finisher MemoryRegion；
  │   RAM 仍映射在该地址，但 FDT /memory@0 已挖掉 4 KiB 对齐洞，Linux 不会把
  │   它当作普通内存分配；对 0x10009000 的访问落到 RAM 而非 finisher 回调
  └── L4 的正常关机不走 finisher：
      1) systemd 调用 reboot(LINUX_REBOOT_CMD_POWER_OFF=0x4321fedc)
      2) kernel/reboot.c 打印 `LINX_REBOOT sys magic1=0xfee1dead magic2=0x28121969
         cmd=0x4321fedc`、`LINX_REBOOT kernel_power_off`、`LINX_REBOOT shutdown_prepare ...`
      3) machine_power_off -> pm_power_off = lisc_shutdown()：
         - 串口打印 `LINX_REBOOT lisc_shutdown`
         - 执行 `BSTART.std fall; ebreak 1; c.bstop`
      4) QEMU HELPER(linx_ebreak) 检测到 ACR!=2 且 imm==1：
         - qemu_system_shutdown_request(SHUTDOWN_CAUSE_GUEST_SHUTDOWN)
         - cpu_loop_exit_noexc(cs)
         - QEMU 以退出码 0 结束（L4 脚本校验 qemu_rc==0）
```

### 5.3 DFX 内存监视与跨模型转储（默认关闭）

```text
QEMU machine 属性（hw/linx/virt.c: instance_init / struct LinxVirtMachineState）
属性名                 类型     作用
──────────────────────────────────────────────────────────────────────────────
dfx-memwatch-addr      uint64   RAM memwatch overlay 物理起始地址
dfx-memwatch-len       uint32   overlay 长度（0 禁用；上限受 RAM 约束）
dfx-memwatch-stop      bool     命中 write 时停止 VM（RUN_STATE_DEBUG）
cross-model-dump       str      测试结束（finisher）后转储 guest RAM 区间到文件
cross-model-tile-dump  str      测试结束后转储架构可见 Tile 状态到文件
cross-model-address    uint64   跨模型结果物理起始地址
cross-model-size       uint32   跨模型结果长度（最大 LINX_CROSS_MODEL_DUMP_MAX=16 MiB）
```

```text
数据结构与约束（hw/linx/virt.c）
├── LinxVirtMachineState 字段：
│   ├── uint64_t dfx_memwatch_addr; uint32_t dfx_memwatch_len;
│   │   bool dfx_memwatch_stop; MemoryRegion dfx_memwatch; uint8_t *dfx_ram_ptr;
│   ├── char *cross_model_dump; char *cross_model_tile_dump;
│   ├── uint64_t cross_model_address; uint32_t cross_model_size;
│   ├── bool cross_model_dump_pending;
│   └── Notifier cross_model_shutdown_notifier;
├── memwatch 约束：
│   ├── len!=0 时要求 [addr, addr+len] 不溢出且 <= machine->ram_size
│   ├── memory_region_init_io(&s->dfx_memwatch, ..., "linx.memwatch", len)
│   └── memory_region_add_subregion_overlap(system_memory, addr, ..., 1)
│       优先级 1，覆盖 RAM，捕获 CPU + DMA 写（linx_memwatch_write）
├── memwatch 属性打包 linx_memwatch_pack_attrs(MemTxAttrs)：
│   ├── bit0 secure；bit1 user；bit2 debug；bit3 memory；bit4 unspecified
│   └── bits[31:16] = attrs.requester_id
├── cross-model 约束：
│   ├── cross_model_dump 与 cross_model_size 必须同时设置或同时为空
│   ├── size > 0 && size <= 16 MiB && end<=ram_size
│   └── cross_model_dump/tile_dump 任一非空 -> 注册 shutdown notifier
└── 默认实例值（instance_init）：addr=0,len=0,stop=false 等全 0/NULL
L4 实际情况：上述属性均未传 -> DFX 全部关闭，不影响正常启动。
```

### 5.4 virtio-mmio 传输层（4 slot，modern v2）

```text
QEMU 设备创建（hw/linx/virt.c:4070-4098）
for i in 0..3:
  base = 0x30001000 + i*0x200
  irq  = 8 + i
  vdev = qdev_new(TYPE_VIRTIO_MMIO)
  SysBusDevice *sbd = SYS_BUS_DEVICE(vdev)
  qdev_prop_set_bit(vdev, "force-legacy", false)
  qdev_prop_set_bit(vdev, "ioeventfd", false)
  qdev_prop_set_bit(vdev, "format_transport_address", true)
  sysbus_realize_and_unref(sbd, &error_fatal)
  sysbus_mmio_map(sbd, 0, base)
  s->virtio_irq[i] = qemu_allocate_irq(linx_virt_set_irq, s->cpu[0], irq)
  sysbus_connect_irq(sbd, 0, s->virtio_irq[i])
实际调试输出（LINX_VIRTIO_MMIO_DEBUG=1）：
  LINX_VIRTIO_MMIO_SLOT index=0 base=0x30001000 size=0x200 irq=8
  LINX_VIRTIO_MMIO_SLOT index=1 base=0x30001200 size=0x200 irq=9
  LINX_VIRTIO_MMIO_SLOT index=2 base=0x30001400 size=0x200 irq=10
  LINX_VIRTIO_MMIO_SLOT index=3 base=0x30001600 size=0x200 irq=11
槽位实际绑定：
  slot 0 (0x30001000, IRQ8): 空（无 virtio device；读 magic/version/vendor 正常，
                              device_id=0，Linux 不绑定驱动）
  slot 1 (0x30001200, IRQ9): 空
  slot 2 (0x30001400, IRQ10): virtio-net-device -> Linux virtio1 -> eth0
  slot 3 (0x30001600, IRQ11): virtio-blk-device -> Linux virtio0 -> vda
为什么顺序是 3=blk、2=net：
  - QEMU 先创建 4 个 virtio-mmio proxy（i=0..3）；-device virtio-blk-device 与
    virtio-net-device 通过 virtio-bus 自动挂接，实际落到最高两个可用 proxy
    （slot 3、slot 2）；Linux 按设备树/探测顺序将 slot 3 记为 virtio0、slot 2
    记为 virtio1。实际 sysfs 映射为准：
      virtio0 -> /sys/devices/platform/soc/30001600.virtio_mmio/virtio0
      virtio1 -> /sys/devices/platform/soc/30001400.virtio_mmio/virtio1
```

```text
virtio-mmio 常量（include/hw/virtio/virtio-mmio.h / hw/virtio/virtio-mmio.c）
VIRT_MAGIC        0x74726976（'virt' 小端）
VIRT_VERSION      2（modern；force-legacy=false）
VIRT_VERSION_LEGACY 1
VIRT_VENDOR       0x554D4551（'QEMU' 小端）
VIRTQUEUE_MAX_SIZE 1024（VIRTQUEUE_MAX_SIZE in include/hw/virtio/virtio.h）
```

```text
virtio-mmio 寄存器映射（include/uapi/linux/virtio_mmio.h；实际 Linux 驱动使用）
偏移     名称                        访问  说明
──────────────────────────────────────────────────────────────────────────────
0x000    MAGIC_VALUE                 R     0x74726976
0x004    VERSION                     R     2（legacy=1）
0x008    DEVICE_ID                   R     0=空；1=net；2=blk
0x00C    VENDOR_ID                   R     0x554d4551
0x010    DEVICE_FEATURES             R     32-bit 特性字（按 DEVICE_FEATURES_SEL 选择高/低 32 位）
0x014    DEVICE_FEATURES_SEL         W     0=低 32 位，1=高 32 位
0x020    DRIVER_FEATURES             W     驱动已协商特性字（按 DRIVER_FEATURES_SEL 选择）
0x024    DRIVER_FEATURES_SEL         W     0/1
0x028    GUEST_PAGE_SIZE             W     legacy-only（modern 写会报 guest error）
0x030    QUEUE_SEL                   W     选择 virtqueue 编号（0..VIRTIO_QUEUE_MAX-1）
0x034    QUEUE_NUM_MAX               R     当前队列最大项数（存在队列时返回 1024=0x400）
0x038    QUEUE_NUM                   W     队列项数（Linux 实际写 0x400=1024）
0x03C    QUEUE_ALIGN                 W     legacy-only
0x040    QUEUE_PFN                   R/W   legacy-only
0x044    QUEUE_READY                 R/W   modern：写 1 启用队列；读 enabled 状态
0x050    QUEUE_NOTIFY                W     写 virtqueue 索引，触发 QEMU virtio_queue_notify
0x060    INTERRUPT_STATUS            R     ISR 位图（bit0=VRING，bit1=CONFIG）
0x064    INTERRUPT_ACK               W     写 1 清对应 ISR 位
0x070    STATUS                      R/W   virtio 状态机（见下）
0x080    QUEUE_DESC_LOW              W     描述符表物理地址低 32 位
0x084    QUEUE_DESC_HIGH             W     描述符表物理地址高 32 位
0x090    QUEUE_AVAIL_LOW             W     avail ring 物理地址低 32 位
0x094    QUEUE_AVAIL_HIGH            W     avail ring 物理地址高 32 位
0x0A0    QUEUE_USED_LOW              W     used ring 物理地址低 32 位
0x0A4    QUEUE_USED_HIGH             W     used ring 物理地址高 32 位
0x0AC    SHM_SEL                     W     共享内存 region 选择（未实现）
0x0B0    SHM_LEN_LOW/HIGH            R     返回 UINT64_MAX（表示不存在共享内存）
0x0B8    SHM_BASE_LOW/HIGH           R
0x0FC    CONFIG_GENERATION           R     modern 配置原子性 generation
0x100..  CONFIG                      R/W   设备配置空间（virtio_blk_config / virtio_net_config）
```

```text
QEMU virtio-mmio 读写行为要点（hw/virtio/virtio-mmio.c）
├── 空 slot（无后端 vdev）：返回 MAGIC/VERSION/VENDOR，其它读 0；
│   DEVICE_ID 读 0 -> Linux virtio-mmio 不绑定驱动
├── 非 legacy 模式：
│   ├── DEVICE_FEATURES 读 = (host_features & ~legacy_features) >> (32*sel)
│   ├── DRIVER_FEATURES 写：proxy->guest_features[sel] = value
│   ├── STATUS 写：
│   │   ├── 清 DRIVER_OK 时 stop_ioeventfd
│   │   ├── 置 FEATURES_OK 时 virtio_set_features(guest_features[1]<<32 |
│   │   │   guest_features[0])
│   │   ├── virtio_set_status(vdev, value & 0xff)
│   │   └── status==0 -> virtio_mmio_soft_reset(proxy)
│   ├── QUEUE_NUM 写：virtio_queue_set_num(vdev, sel, value) +
│   │   virtio_init_region_cache + proxy->vqs[sel].num = value
│   ├── QUEUE_READY 写 1：virtio_queue_set_num(proxy->vqs[sel].num) +
│   │   virtio_queue_set_rings(desc, avail, used)；enabled=1
│   ├── QUEUE_NOTIFY 写：virtio_queue_notify(vdev, vq_idx)
│   └── INTERRUPT_ACK 写：vdev->isr &= ~value；virtio_update_irq(vdev)
└── Linux 驱动（drivers/virtio/virtio_mmio.c）
    ├── vm_find_vqs：对每个队列读 QUEUE_NUM_MAX，vring_create_virtqueue(num)
    ├── 写 QUEUE_NUM、QUEUE_DESC/AVAIL/USED_LOW/HIGH、QUEUE_READY=1
    ├── vm_notify：写 QUEUE_NOTIFY
    ├── 中断处理：读 INTERRUPT_STATUS，写 INTERRUPT_ACK，按 bit0/bit1 分发
    └── 设备匹配：of_device_id compatible="virtio,mmio"
```

```text
实际 QEMU 调试捕获的 Linux 协商过程（LINX_VIRTIO_MMIO_DEBUG=1）
BLK（device_id=2，slot 3 / 0x30001600）：
  READ  magic=0x74726976, version=2, device_id=2, vendor=0x554d4551
  host_features=0x0000010139006e54
  STATUS 写序列：0x0 -> 0x1(ACK) -> 0x3(DRIVER) -> 0xb(FEATURES_OK) -> 0xf(DRIVER_OK)
  guest_features 最终=0x0000000130006e54
  QUEUE_SEL=0；QUEUE_NUM_MAX=0x400(1024)；QUEUE_NUM 写 0x400(1024)
  QUEUE_READY=1；queues: 1（default/read/poll 实际日志 1/0/0）
NET（device_id=1，slot 2 / 0x30001400）：
  READ  magic=0x74726976, version=2, device_id=1, vendor=0x554d4551
  host_features=0x0000010139bf8064
  STATUS 写序列同：0x0 -> 0x1 -> 0x3 -> 0xb -> 0xf
  guest_features 最终=0x0000000130af8024
  QUEUE_SEL=0,1,2（rx/tx/ctrl）均 QUEUE_NUM_MAX=0x400；QUEUE_NUM 均写 0x400；
  三个队列 QUEUE_READY 均写 1
实际 sysfs：
  virtio0: vendor=0x554d4551 device=0x0002 status=0x0000000f
           -> /sys/devices/platform/soc/30001600.virtio_mmio/virtio0
  virtio1: vendor=0x554d4551 device=0x00000001 status=0x0000000f
           -> /sys/devices/platform/soc/30001400.virtio_mmio/virtio1
```

```text
Virtqueue 内存数据结构（include/uapi/linux/virtio_ring.h；现代 split ring）
描述符表（desc，16 字节/项）：
struct vring_desc {
    __virtio64 addr;     // guest physical address
    __virtio32 len;      // 长度
    __virtio16 flags;    // VRING_DESC_F_NEXT=1, WRITE=2, INDIRECT=4
    __virtio16 next;     // 下一个描述符索引（flags&NEXT 时有效）
};
avail ring：
struct vring_avail {
    __virtio16 flags;    // VRING_AVAIL_F_NO_INTERRUPT=1
    __virtio16 idx;
    __virtio16 ring[num];// 描述符链头索引数组
};
used ring：
struct vring_used_elem {
    __virtio32 id;       // 完成的链头 desc 索引
    __virtio32 len;      // 实际写入的总字节数
};
struct vring_used {
    __virtio16 flags;    // VRING_USED_F_NO_NOTIFY=1
    __virtio16 idx;
    struct vring_used_elem ring[num];
};
实际 Linux 布局（virtio_mmio）：
  VIRTIO_MMIO_VRING_ALIGN = PAGE_SIZE(4096)
  vring_create_virtqueue(index, num=1024, align=4096, ...)
  → desc 表 1024×16=16 KiB；avail 1024×2+4=2052 B（对齐到 4096）；
    used 1024×8+4=8196 B（对齐到 4096）；队列总占用按页对齐分配
注意：QEMU 侧 QUEUE_NUM_MAX 返回 1024（非 QEMU virtio-blk 默认 queue_size=256），
      实际 Linux 写入 QUEUE_NUM=1024；virtio-blk 配置空间中的 seg_max 仍由 QEMU
      conf.queue_size=256 推导为 254（见 5.5）。
```

### 5.5 virtio-blk 设备数据结构（`virtio0` / `/dev/vda`）

```text
QEMU 后端参数（hw/block/virtio-blk.c）
├── -drive if=none,id=vd0,file=lfs-linx-disk.img,format=raw,snapshot=on
└── -device virtio-blk-device,drive=vd0
    ├── queue_size 默认 256（QEMU 属性；但 transport QUEUE_NUM_MAX=1024，Linux 实际写 1024）
    ├── num_queues 默认 1（VIRTIO_BLK_AUTO_NUM_QUEUES -> 1）
    ├── seg_max_adjust 默认 true -> seg_max = queue_size-2 = 254
    └── device_id = VIRTIO_ID_BLOCK = 2
```

```text
virtio_blk_config（include/uapi/linux/virtio_blk.h；packed；实际 QEMU 填充）
偏移  字段                     大小  值/条件
──────────────────────────────────────────────────────────────────────────────
0x00  capacity                 u64   0x00820800 = 8,521,728 扇区（512 B/扇区）
                                 实际 = 4,363,124,736 / 512 = 8,521,728 = 0x0082_0800
0x08  size_max                 u32   0（未声明 VIRTIO_BLK_F_SIZE_MAX）
0x0C  seg_max                  u32   254（queue_size 256 - 2）
0x10  geometry.cylinders       u16   由 blkconf_geometry()->hd_geometry_guess() 自动推导
       geometry.heads           u8    （L4 未显式指定 cyls/heads/secs）
       geometry.sectors         u8    
0x14  blk_size                 u32   512（logical_block_size）
0x18  physical_block_exp       u8    0
0x19  alignment_offset         u8    0
0x1A  min_io_size              u16   0
0x1C  opt_io_size              u32   0
0x20  wce                      u8    blk_enable_write_cache 结果（实际 QEMU 默认）
0x21  unused                   u8    0
0x22  num_queues               u16   1
0x24  max_discard_sectors      u32   0（未声明 DISCARD）
0x28  max_discard_seg          u32   0
0x2C  discard_sector_alignment u32   0
0x30  max_write_zeroes_sectors u32   0（未声明 WRITE_ZEROES）
0x34  max_write_zeroes_seg     u32   0
0x38  write_zeroes_may_unmap   u8    0
0x39  unused1[3]               3 B   0
0x3C  max_secure_erase_sectors u32   0
0x40  max_secure_erase_seg     u32   0
0x44  secure_erase_sector_alignment u32 0
0x48  zoned                    ...   model=0（BLK_Z_NONE），其余 0
（实际 config_size 由 virtio_get_config_size(host_features) 决定并按已声明特性裁剪；
  Linux 只读已声明特性覆盖字段）
说明：capacity 8,521,728 = p1(131,072) + p2(8,388,608) + LBA 0 前导区(2,048)；
      即整盘 4,363,124,736 B。
```

```text
virtio-blk 请求结构（include/uapi/linux/virtio_blk.h）
struct virtio_blk_outhdr {      // 请求头（out descriptor）
    __virtio32 type;            // VIRTIO_BLK_T_IN=0, OUT=1, FLUSH=4, GET_ID=8,
                                // DISCARD=11, WRITE_ZEROES=13, ...
    __virtio32 ioprio;
    __virtio64 sector;          // 起始 512B 扇区号
};
// 数据 buffer 描述符（out/in，flags=VRING_DESC_F_WRITE 表示设备写回）
// 状态 byte（device 写回，0=OK, 1=IOERR, 2=UNSUPP）
设备特性 host_features（实测）：
  blk: 0x0000010139006e54
  guest 协商: 0x0000000130006e54
  （含 VIRTIO_F_VERSION_1 bit32 = 0x1_0000_0000；其它位为 QEMU blk 支持集合）
实际 Linux 日志：
  virtio_blk virtio0: 1/0/0 default/read/poll queues
  virtio_blk virtio0: [vda] 8521728 512-byte logical blocks (4.36 GB/4.06 GiB)
  vda: vda1 vda2
实际 /proc/partitions：
  major minor  #blocks  name
  254     0    4260864 vda
  254     1      65536 vda1
  254     2    4194304 vda2
```

### 5.6 virtio-net 设备数据结构（`virtio1` / `eth0`）

```text
QEMU 后端（-netdev user,id=n0 -device virtio-net-device,netdev=n0）
├── device_id = VIRTIO_ID_NET = 1
├── 默认 MAC：52:54:00:12:34:56（QEMU 默认网卡 MAC）
├── 默认 MTU：1500
└── max_queue_pairs：1（实际 3 个队列：rxq0、txq0、ctrlq）
```

```text
virtio_net_config（include/uapi/linux/virtio_net.h；packed）
偏移  字段                          大小  实际值/说明
──────────────────────────────────────────────────────────────────────────────
0x00  mac[6]                       6 B   52:54:00:12:34:56（VIRTIO_NET_F_MAC）
0x06  status                       u16   链路状态（bit0 LINK_UP；user net 后端）
0x08  max_virtqueue_pairs          u16   1（VIRTIO_NET_F_MQ）
0x0A  mtu                          u16   1500（VIRTIO_NET_F_MTU）
0x0C  speed                        u32   0/未知（除非 VIRTIO_NET_F_SPEED_DUPLEX）
0x10  duplex                       u8    0/未知
0x11  rss_max_key_size             u8    0
0x12  rss_max_indirection_table_length u16 0
0x14  supported_hash_types         u32   0
```

```text
virtio-net 数据包头（include/uapi/linux/virtio_net.h）
struct virtio_net_hdr_v1 {
    __u8  flags;            // NEEDS_CSUM=1, DATA_VALID=2
    __u8  gso_type;         // NONE=0, TCPV4=1, UDP=3, ECN=0x80, ...
    __virtio16 hdr_len;
    __virtio16 gso_size;
    __virtio16 csum_start;
    __virtio16 csum_offset;
    __virtio16 num_buffers; // mergeable rx
};
实际特性：
  host_features = 0x0000010139bf8064
  guest_features = 0x0000000130af8024
Linux 实际网络设备：
  /sys/class/net/eth0 -> .../30001400.virtio_mmio/virtio1/net/eth0
  address = 52:54:00:12:34:56
  mtu     = 1500
  type    = 1 (ARPHRD_ETHER)
队列：
  queue 0：rx（QUEUE_NUM=1024）
  queue 1：tx（QUEUE_NUM=1024）
  queue 2：ctrl（QUEUE_NUM=1024）
中断：
  hwirq 10 -> /proc/interrupts virtio1；实际启动阶段仅少量中断（探针 6 次）
```

### 5.7 本场景未实例化/不存在的设备

```text
未实例化设备清单（避免与通用 virt 机器混淆）
├── 无 BIOS/UEFI pflash、无 ACPI 表、无 fw_cfg
├── 无 PCI 主机桥/PCIe ECAM/PCI 设备（virtio 不用 PCI，用 virtio-mmio）
├── 无 GIC/PLIC/IOAPIC/8259/PIC；仅每 CPU linx,cpu-intc
├── 无独立 timer MMIO（无 CLINT/HPET/PIT）；仅 CPU SSR timer
├── 无外部 linx,intc（CONFIG_LINX_INTC 未启用，FDT 无节点）
├── 无 VGA/显示设备、无 USB、无 PS/2、无 RTC、无 RNG PCI 设备
├── 无第二个 UART（只有 serial_hd(0)）
├── 无 virtio-console/balloon/9p/fs 等其它 virtio 设备
└── 无网络 PHY/PCI 网卡；virtio-net 走 user-mode 网络栈（-netdev user）
```

## 6. 块盘、MBR、ELF 与 ext4 可编程数据结构

### 6.1 磁盘镜像几何与 MBR 分区表

```text
磁盘镜像：build/targets/linx64/lfs-build/chapter11-diskboot/lfs-linx-disk.img
├── 大小：4,363,124,736 B = 8,521,728 扇区 × 512 B
├── SHA256：449884e35ec9c7a26ada4df3f89b410fe50132bc60fab2645b40988a2ba34a41
├── 构造：truncate 到 TOTAL_BYTES；dd 写入 p1 ELF；dd 写入 p2 rootfs；
│   python3 写入 512 B MBR（只有分区表 + 55AA）
└── 分区表：MBR，4 个 16 字节表项，无 GPT、无 FAT32 ESP、无备份分区表
```

```text
MBR 布局（LBA 0，512 B）
偏移      大小    内容
──────────────────────────────────────────────────────────────
0x000     446 B   引导代码区：实际全 0x00（未使用；QEMU 不执行）
0x1BE     16 B    分区表项 1（p1，raw ELF kernel）：
                  00 fe ff ff ea fe ff ff 00 08 00 00 00 00 02 00
                  status=0x00, CHS first=0xfeffff, type=0xea,
                  CHS last=0xfeffff, lba_start=0x00000800(2048),
                  sectors=0x00020000(131072)
0x1CE     16 B    分区表项 2（p2，ext4 root）：
                  00 fe ff ff 83 fe ff ff 00 08 02 00 00 00 80 00
                  status=0x00, CHS first=0xfeffff, type=0x83,
                  CHS last=0xfeffff, lba_start=0x00020800(133120),
                  sectors=0x00800000(8388608)
0x1DE     16 B    分区表项 3：全 0（未使用）
0x1EE     16 B    分区表项 4：全 0（未使用）
0x1FE     2 B     55 AA（MBR 签名）
```

```text
磁盘物理布局
LBA 0            0x0000_0000     MBR（4 KiB 前导区内其余字节为 0）
LBA 1..2047      0x0000_0200..0x000F_FFFF  未使用（~1 MiB 对齐间隙）
LBA 2048         0x0010_0000     p1 起点：裸 ELF vmlinux-7.1.8-linx
LBA 133120       0x0410_0000     p2 起点：ext4 根文件系统
                 计算：133120 * 512 = 68,157,440 = 0x0410_0000
p1 范围          [0x0010_0000, 0x0410_0000) 64 MiB
p2 范围          [0x0410_0000, 0x10410_0000) 4 GiB = 4,294,967,296 B
磁盘末尾         0x10410_0000 = 4,363,124,736 B（与 p2 末尾重合）
```

```text
p1 内容实际特征
├── 文件偏移 0x0：ELF magic 7f 45 4c 46；ELF64/ET_EXEC/EM_LINX(0xE9)
├── 大小：p1 分区 64 MiB；ELF 实际 14,877,048 B（剩余扇区为 0）
├── 与 p2 关系：p1 只放 ELF 裸文件，不做文件系统；Linux 不挂载 p1
├── Linux 块层可见：vda1（p1）无文件系统，实际只使用 vda2
└── QEMU 引导 ROM 只读 p1，不读 p2
```

### 6.2 p1 内 ELF 与物理装载对应关系

```text
ELF 物理装载映射（p_paddr = 物理地址；p_vaddr = 链接/运行虚拟地址）
段        物理范围                 虚拟范围                   内容/说明
──────────────────────────────────────────────────────────────────────────────────────
PH0       0x0000_0000..0x0058_3DA0  0xffffffff80000000..+0x583da0  .head.text+.text
PH1       0x0060_0000..0x0062_EB38  0xffffffff80600000..+0x2eb38   .init.text
PH2       0x0062_EB38..0x0062_F1FC  0xffffffff8062eb38..+0x6c4     __soc_* tables + .exit.text
PH3       0x0080_0000..0x0081_5DC8  0xffffffff80800000..+0x15dc8   .init.data
PH4       0x00A0_0000..0x00AD_D6F0  0xffffffff80a00000..+0xdd6f0   .rodata
PH5       0x00AD_D6F0..0x00AD_DF88  0xffffffff80add6f0..+0x898     .rodata1/__param 等
PH6       0x00AD_DF88..0x00AD_E018  0xffffffff80addf88..+0x90      __modver
PH7       0x00AD_E020..0x00AD_E12B  0xffffffff80ade020..+0x10c     .notes（PTO/GNU note）
PH8       0x00C0_0000..0x00C9_EB20  0xffffffff80c00000..+0x9eb20   .data
PH9       0x00C9_EB20..0x00CA_F54C  0xffffffff80c9eb20..+0x10a2c   __bug_table/.sdata
PH10      0x00CB_0000..0x00CF_5350  0xffffffff80cb0000..+0x45351   .bss（memsz）
```

```text
装载边界与 /proc/iomem 的对应
- ELF e_entry=0xffffffff80000000 经 use_phys_layout 映射为物理 0x0
- loader 将 PH0 的 .head.text 放在物理 0..0x8d3；.text 起点 0x1000
- Linux /proc/iomem Kernel image 从 0x1000 开始（_text = 0xffffffff80001000），
  因为 .head.text（0..0xfff）不被计入 “Kernel code” 资源，但仍在内核映像内
- Kernel image 结束 0x00cf5350（最后 1 字节 = 0xcf5351-1）
- loader image_end=0x00cf5351（exclusive），与 trace 完全一致
- .bss 由 loader 清零（PH10 filesz=0）；Linux head.S 在 __LINX__ 路径跳过
  BSS clear loop（避免低身份映射窗口下越界）
```

### 6.3 p2 ext4 根文件系统数据结构

```text
p2 起始：LBA 133,120；分区内偏移 1024 处为 ext4 superblock
实际 superblock（dumpe2fs -h / 原始字段）
├── s_inodes_count        = 262,144（0x00040000）
├── s_blocks_count_lo     = 1,048,576（0x00100000；4 GiB / 4 KiB）
├── s_r_blocks_count_lo   = 52,428（0x0000CCCC）
├── s_free_blocks_count_lo= 843,958（原始 b6 e0 0c 00 = 0x000CE0B6）
├── s_free_inodes_count   = 251,525（0x0003D685 = 251,525）
├── s_first_data_block    = 0
├── s_log_block_size      = 2 -> 4096 B（0x1000）
├── s_log_cluster_size    = 2 -> 4096 B
├── s_blocks_per_group    = 32,768（0x8000）
├── s_clusters_per_group  = 32,768（0x8000）
├── s_inodes_per_group    = 8,192（0x2000）
├── s_magic               = 0xEF53
├── s_state               = 1（clean）
├── s_errors              = 1（continue）
├── s_rev_level           = 1（dynamic）
├── s_first_ino           = 11
├── s_inode_size          = 256
├── s_feature_compat      = 0x0000103c（has_journal 0x4 | ext_attr 0x8 |
│                            resize_inode 0x10 | dir_index 0x20 | orphan_file 0x1000）
├── s_feature_incompat    = 0x000022c2（filetype 0x2 | extent 0x40 | 64bit 0x80 |
│                            flex_bg 0x200 | metadata_csum_seed 0x2000）
├── s_feature_ro_compat   = 0x0000046b（sparse_super 0x1 | large_file 0x2 |
│                            huge_file 0x8 | dir_nlink 0x20 | extra_isize 0x40 |
│                            metadata_csum 0x400）
├── s_uuid                = 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10
├── s_volume_name         = "linx-lfs"
├── s_last_mounted        = 空
├── s_desc_size           = 64（64-bit group descriptors）
├── s_default_mount_opts  = 0x000c（user_xattr | acl；dumpe2fs 显示 user_xattr acl）
├── s_journal_inode       = 8
├── s_orphan_file_inode   = 12
├── s_inode_size          = 256
├── s_required_extra_isize= 32
├── s_desired_extra_isize = 32
├── s_checksum_type       = crc32c
├── s_checksum            = 0x98db292e
├── s_checksum_seed       = 0xf209fcdf
├── s_hash_seed           = 34bcfcb4-270d-4a3b-8a2a-fe390abec858
└── journal：Journal inode 8；64 MiB（16,384 blocks）；sequence 1；start 0
```

```text
ext4 块组 0（原始 64 字节 group descriptor @ p2+4096）
字段                              值           说明
──────────────────────────────────────────────────────────────────────
bg_block_bitmap_lo / hi           513 (0x201)  块位图块号
bg_inode_bitmap_lo / hi           529 (0x211)  索引节点位图块号
bg_inode_table_lo / hi            545 (0x221)  索引节点表起始块
bg_free_blocks_count_lo           0            组 0 无空闲块
bg_free_inodes_count_lo           0            组 0 无空闲 inode
bg_used_dirs_count_lo             382
bg_flags                          ITABLE_ZEROED
bg_exclude_bitmap_lo ...
bg_block_bitmap_csum_lo           0xee1bfac0
bg_inode_bitmap_csum_lo           0x70bc954d
bg_itable_unused_lo               0
bg_checksum                       0xe4fd（64 字节 GDT 的 bg_checksum 字段，偏移 0x1E）
```

```text
ext4 inode / extent 关键文件（rootfs-disk.img，即写入 p2 的副本）
路径                   inode  类型/模式   大小        数据块/extent
──────────────────────────────────────────────────────────────────────────────
/                       2     dir 0755     4096       -
/etc/fstab             62     file 0644    192         extent (0):9038
/sbin/init             124    symlink 0777 26          fast link: "../usr/lib/systemd/systemd"
/boot/vmlinux-...      10588  file 0755    14,877,048  多 extent，起始 extent 块 174267...
/usr/lib/systemd/systemd 7046 file 0755    682,184     -
/etc/os-release        81     file 0644    99         extent (0):9194
```

```text
/etc/fstab 实际内容（p2 中的副本；实际 192 字节）
/dev/vda2 / ext4 defaults 0 0
proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devpts /dev/pts devpts gid=5,mode=620 0 0
tmpfs /tmp tmpfs defaults 0 0
tmpfs /run tmpfs mode=0755 0 0
（构建脚本 chapter11-diskboot.sh 将 rootfs 原镜像中的 "/dev/vda /" 改为
  "/dev/vda2 /"，再通过 debugfs 写回副本，最后 e2fsck -fn 验证）
```

```text
Linux 挂载/块层实际日志与 /proc
[0.572096] virtio_blk virtio0: 1/0/0 default/read/poll queues
[0.591696] virtio_blk virtio0: [vda] 8521728 512-byte logical blocks (4.36 GB/4.06 GiB)
[0.638895]  vda: vda1 vda2
[1.105993] EXT4-fs (vda2): mounted filesystem 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10 r/w with ordered data mode. Quota mode: disabled.
[1.109297] VFS: Mounted root (ext4 filesystem) on device 254:2.
/proc/partitions：
  major minor  #blocks  name
  254     0    4260864 vda
  254     1      65536 vda1
  254     2    4194304 vda2
```

```text
Linux 块设备/分区数据结构（与本场景相关）
├── virtio_blk 驱动：
│   ├── struct virtio_blk_config（capability/seg_max/blk_size...，见 5.5）
│   ├── virtqueue：1 个队列，队列项数 Linux 写 1024；描述符链：
│   │   req0(outhdr, out) -> req1(data, in/out) -> req2(status, in)
│   └── gendisk：disk_name="vda"，major=254，first_minor=0，capacity=8521728
├── 分区扫描（block/partitions/msdos.c）：
│   ├── 读取 LBA0 512B，校验 0x55AA
│   ├── 解析 4 个 MBR 表项（起始 LBA/扇区数/类型）
│   ├── 登记 vda1（type 0xEA，起始 2048，大小 131072 扇区）
│   ├── 登记 vda2（type 0x83，起始 133120，大小 8388608 扇区）
│   └── 实际 /proc/partitions 显示 vda1=65,536 KB、vda2=4,194,304 KB
├── EXT4（fs/ext4）：
│   ├── ext4_super_block（s_magic=0xEF53、s_log_block_size=2、s_desc_size=64、
│   │   s_feature_incompat 含 64bit/extent/flex_bg/metadata_csum...）
│   ├── ext4_group_desc（64 字节；块位图 513、inode 位图 529、inode 表 545）
│   ├── ext4_inode（256 字节；i_mode/i_size/i_flags=0x80000 EXTENTS_FL）
│   ├── ext4_extent_header / ext4_extent（fstab inode 62 的 extent 映射到块 9038）
│   └── 挂载 root=/dev/vda2 -> UUID 5b1e7a3c-... -> systemd /sbin/init
└── 根目录布局（ext4 根 inode 2）：
    bin->usr/bin、sbin->usr/sbin、lib->usr/lib、boot、etc、proc、sys、dev、
    run、tmp、var、usr、root、home、lost+found
```

### 6.4 磁盘访问路径与引导/根盘关系

```text
访问路径 A：QEMU 主机侧（引导阶段，不经 guest 文件系统）
- QEMU linx_load_elf_disk(blk_by_name("vd0")) -> blk_pread(0,512)
- 解析 MBR p1 -> blk_pread(LBA2048, 64MiB) -> ELF header/PT_LOAD
- 装载到 guest RAM；guest 此时尚未运行，也无 virtio 驱动

访问路径 B：guest Linux（运行阶段）
- virtio-blk device (slot3 @0x30001600, IRQ11) -> vda
- Linux MBR 分区扫描 -> vda1/vda2
- root=/dev/vda2 -> ext4 挂载 -> /sbin/init -> systemd
- 此时 p1（vda1）只是普通块设备分区，不挂载、不用于启动
- p2 的 /boot 下也保留一份 vmlinux/config/System.map，但引导读取的是 p1 ELF
```

## 7. 源码位置索引、实测证据与结论

### 7.1 QEMU 源码索引（工作区 `src/targets/linx64/qemu-linx/`）

```text
文件/行号（约）                               函数/内容
────────────────────────────────────────────────────────────────────────────────────────
hw/linx/virt.c:99-119                         常量：UART/finisher/virtio/timebase/SSR IPENDING
hw/linx/virt.c:128-170                        R_LINX_* 重定位 ABI 枚举（ET_REL 路径）
hw/linx/virt.c:176-345                        PTO identity 校验：linx_validate_pto_isa_identity
hw/linx/virt.c:366-410                        linx_finish_guest（finisher PASS/FAIL/RESET）
hw/linx/virt.c:411-478                        UART RX ring / status / data 读写
hw/linx/virt.c:482-542                        linx_uart_write / finisher ops
hw/linx/virt.c:544-606                        linx_uart_init（MMIO、chardev、finisher）
hw/linx/virt.c:586-611                        linx_virt_set_irq（IPENDING/irq_level）
hw/linx/virt.c:613-640                        LinxVirtMachineState（cpu[4]、uart、DFX 字段）
hw/linx/virt.c:753-806                        linx_fdt_set_memory_reg（4K 对齐挖洞）
hw/linx/virt.c:808-920                        linx_virt_build_fdt（完整 FDT 生成）
hw/linx/virt.c:922-960                        linx_virt_get_fdt（-dtb 覆盖/补 chosen）
hw/linx/virt.c:965-1100                       linx_is_bstart / linx_find_bstart_backward /
                                              linx_ensure_bstart
hw/linx/virt.c:3276-3448                      linx_load_elf64_exec（PT_LOAD/bias/entry）
hw/linx/virt.c:3452-3485                      linx_load_elf_buf（PTO 校验 -> rel/exec）
hw/linx/virt.c:3516-3573                      linx_load_elf_disk（MBR p1 -> ELF buffer）
hw/linx/virt.c:3575-3610                      linx_virt_reset（PC/SP/RA/A0-A2）
hw/linx/virt.c:3963-4250                      linx_virt_init（RAM/CPU/UART/virtio/loader/FDT）
hw/linx/virt.c:4252-4278                      machine class（default CPU/cpus/RAM）
target/linx/cpu.h:123-135                      LINX_EXCP_* 异常枚举
target/linx/cpu.h:235-262                      GPR 编号（LINX_REG_*/LINX_GPR_COUNT=24）
target/linx/cpu.h:281-321                      SSR/ACR/Tile/EBARG 常量
target/linx/cpu.h:462-700                      CPUArchState（gpr/ssr/ssr_acr/acr/fp/tq/...）
target/linx/cpu.h:26-30                        finisher 地址与 PASS/FAIL/RESET 值
target/linx/cpu.c:800-890                      TRAPNO 位域/异常 trapnum/故障 syndrome
target/linx/cpu.c:1309-1321                    timer IRQ 开关与 LINX_IRQ_TIMER0=4
target/linx/cpu.c:1705-1745                    linx_irq_kick_if_allowed / linx_timer_cb
target/linx/cpu.c:1839-1865                    linx_cpu_exec_interrupt（IPENDING/许可）
target/linx/cpu.c:1871-2145                    linx_deliver_sync_trap
target/linx/cpu.c:2147-2450                    linx_cpu_do_interrupt（EXCP_INTERRUPT 等）
target/linx/cpu.c:3026-3330                    linx_mmu_translate（legacy 5 级 + v0.2 TCR）
target/linx/cpu.c:3884-3920                    linx_cpu_reset_hold
target/linx/helper.c:5140-5204                SSR/EBARG 内部索引枚举
target/linx/helper.c:6890-6943                 linx_irq_allowed / irq_kick
target/linx/helper.c:7022-7085                 linx_virtual_time_ns / linx_ssr_read
target/linx/helper.c:7200-7475                 linx_ssr_write（CSTATE/MMU/EOIEI/TIMECMP/ECONFIG）
target/linx/first_use.c:10-60                  linx_econfig_sanitize / first-use reset
target/linx/first_use.h:20-30                  ECONFIG allowed mask/reset
hw/virtio/virtio-mmio.c:100-680                 virtio-mmio 读写/status/queue/feature
include/hw/virtio/virtio-mmio.h:39-42           VIRT_MAGIC/VERSION/VENDOR
hw/block/virtio-blk.c:1135-1225                 virtio_blk_update_config
hw/block/virtio-blk.c:1700-1790                 queue_size/num_queues 默认与队列创建
hw/net/virtio-net.c:108-230                     virtio_net_config 布局与 get/set_config
trace-events:9-13                               linx_virt_reset/loaded_elf/fdt trace 点
patches/targets/linx64/qemu/0009-linx-disk-boot.patch  MBR 磁盘引导补丁
```

### 7.2 Linux 7.1.8-linx 源码索引

```text
文件/函数                                              用途
────────────────────────────────────────────────────────────────────────────────────────
arch/linx/kernel/head.S: _start/_start_kernel/relocate/setup_trap_vector
arch/linx/kernel/setup.c: parse_dtb/setup_arch/add_kernel_resources/init_resources
arch/linx/kernel/time.c: time_init（读取 /cpus/timebase-frequency）
arch/linx/kernel/entry.S: handle_exception/from_user/from_kernel/_save_context
arch/linx/kernel/traps.c: die/do_trap/do_trap_error/do_trap_unknown/skip_over_break
arch/linx/kernel/lisc.c: lisc_shutdown（ebreak 1 + c.bstop）/lisc_init pm_power_off
arch/linx/kernel/reset.c: machine_restart/machine_halt/machine_power_off
arch/linx/kernel/irq.c: init_IRQ -> irqchip_init
arch/linx/kernel/asm-offsets.c: TASK_TI_* / PT_* 偏移
arch/linx/mm/init.c: mmtconfig_mode/MMTCONFIG_DEFAULT/setup_vm/setup_vm_final
arch/linx/include/asm/ssr.h: SSR IDs/CSTATE/ECONFIG/IPENDING/MMTCONFIG 位域
arch/linx/include/asm/ptrace.h + uapi/asm/ptrace.h: user_regs_struct / pt_regs
arch/linx/include/asm/processor.h: thread_struct / user_mode / wait_for_interrupt
arch/linx/include/asm/pgtable.h: KERNEL_LINK_ADDR/PAGE_OFFSET/VA_BITS/页表权限
arch/linx/include/asm/pgtable-bits.h: PTE 位布局（V/X/W/R/U/G/MT/D/A/PFN）
arch/linx/include/asm/pgtable-64.h: PGDIR_SHIFT_L3/L4/L5、P4D/PUD/PMD
arch/linx/include/asm/page.h: PAGE_SHIFT/PAGE_OFFSET/kernel_mapping
arch/linx/include/asm/block_head.h: Block Header 128-bit 编码
arch/linx/include/asm/image.h: riscv_image_header 兼容定义（本场景未用）
arch/linx/include/asm/timex.h: get_cycles/get_cycles64/read_current_timer
drivers/clocksource/timer-linx.c: linx_clocksource/linx_clock_event/linx_timer_init_dt
drivers/irqchip/irq-linx-cpu-intc.c: linx_intc_chip/linx_intc_irq/linx_intc_init
drivers/irqchip/irq-linx-intc.c: 外部 INTC 驱动（本场景未实例化）
drivers/tty/serial/linx_virt_uart.c: linx_vuart_port/ops/poll_timer/earlycon/console
drivers/virtio/virtio_mmio.c: vm_find_vqs/vm_notify/virtio_mmio_probe
drivers/block/virtio_blk.c: virtblk_probe/请求处理
drivers/net/virtio_net.c: virtnet_probe/配置
include/uapi/linux/virtio_mmio.h: MMIO 寄存器偏移定义
include/uapi/linux/virtio_blk.h: virtio_blk_config/outhdr/请求类型
include/uapi/linux/virtio_net.h: virtio_net_config/virtio_net_hdr_v1
include/uapi/linux/virtio_ring.h: vring_desc/avail/used 结构
block/partitions/msdos.c: MBR 分区扫描（vda1/vda2）
fs/ext4/: superblock/group_desc/inode/extent 解析与挂载
```

### 7.3 构建脚本、证据与探针命令

```text
构建脚本
scripts/lfs/stages/chapter11-diskboot.sh
├── 步骤 0：固件探测（-machine virt -bios default，无 kernel/disk）
├── 步骤 1：strip --strip-debug vmlinux；复制 rootfs；debugfs 写 /etc/fstab
│            把 "/dev/vda /" 改为 "/dev/vda2 /"；e2fsck -fn
├── 步骤 2：truncate 生成磁盘；dd 写 p1@1MiB、p2@LBA133120；python3 写 MBR；
│            python3 校验 55AA/p1 ELF/p2 ext4 0xef53；记录 SHA256
└── 步骤 3：QEMU 启动（无 -kernel；-bios none）；等待 "linx login:"；
            输入 root/linx；检查 CMDLINE/ROOT_SRC/ROOT_FSTYPE/SYSTEM_STATE/VDA2_PART；
            检查无 Oops/panic；QEMU poweroff 退出 0

证据文件
build/targets/linx64/L4.done
├── disk_image: build/targets/linx64/lfs-build/chapter11-diskboot/lfs-linx-disk.img
├── disk_image_sha256: 449884e35ec9c7a26ada4df3f89b410fe50132bc60fab2645b40988a2ba34a41
├── rootfs_image_sha256: aa467da96a3761470d582c286f477865593f3cd1bf1d347e29bfc6bf6e407703
├── disk_rootfs_copy_sha256: 4c08637a273cb8f60e52506e46e5aa42fe9afd46cec4d3d04034fc46f4102c35
├── kernel_elf_sha256: 4d0d77260539ede9ee3e6ce3c716bf82a995a2e62e2068d1a36379208ec18bc1
├── partitions: p1=raw ELF kernel LBA=2048 sectors=131072 ; p2=ext4 root LBA=133120 sectors=8388608
├── cmdline: lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda2 rw init=/sbin/init
└── result: PASS

标准构建与启动证据日志
logs/targets/linx64/lfs/chapter11-diskboot-firmware.log
logs/targets/linx64/lfs/chapter11-diskboot-boot.log
logs/targets/linx64/lfs/chapter11-diskboot-boot.clean.log
```

```text
复现命令（只读、不修改仓库）
# 1) 抓取实际 DTB
qemu-system-linx64 -display none -serial null -monitor none -machine virt,dumpdtb=tmp/linx-virt.dtb \
  -m 512M -smp 1 -drive if=none,id=vd0,file=.../lfs-linx-disk.img,format=raw,snapshot=on \
  -device virtio-blk-device,drive=vd0 -append '...' -bios none
dtc -I dtb -O dts tmp/linx-virt.dtb

# 2) 抓取 QEMU 装载/FDT/reset 地址（实际输出见 4.4）
qemu-system-linx64 ... -D tmp/linx_trace.log \
  -trace enable=linx_virt_loaded_elf -trace enable=linx_virt_fdt -trace enable=linx_virt_reset
cat tmp/linx_trace.log
# -> entry=0x0 image_end=0xcf5351
# -> fdt=0x1ffcf910 size=0x6d6
# -> entry=0x0 sp=0x1ffefff0 tramp=0x1ffffff0

# 3) 抓取 virtio-mmio 寄存器协商
LINX_VIRTIO_MMIO_DEBUG=1 qemu-system-linx64 ... >tmp/linx_virtio.log 2>&1
grep -E 'LINX_VIRTIO_MMIO_(SLOT|READ.*(version|device-id|queue-num-max)|WRITE.*(queue-num|status))' tmp/linx_virtio.log

# 4) 磁盘/ELF/ext4 原始字段检查
dd if=lfs-linx-disk.img bs=1 skip=446 count=70 | od -An -tx1
readelf -h -lW -SW -n vmlinux-7.1.8-linx
dumpe2fs -h rootfs-disk.img
debugfs -R 'cat /etc/fstab' rootfs-disk.img
```

### 7.4 实际可编程数据结构汇总（按设备/层）

```text
设备/层            可编程数据结构/寄存器                                实际关键值
──────────────────────────────────────────────────────────────────────────────────────────────
CPU (Linx)         24 GPR；SSR[0x1000]；ACR[16][0x1000]；CSTATE/ECSTATE；  GPR24；CSTATE.ACR1/ACR2；
                   TRAPNO(E/ARGV/CAUSE/TRAPNUM)；pt_regs 43 字段           trapnum=44(irq)、4(timer)
CPU INTC           IPENDING(0x1f08)、EOIEI(0x1f0a)、ECONFIG(0x1f07)、     timer=bit4；virtio=10/11；
                   irq_level_acr[16]；64 个 hwirq                          ECONFIG allowed 0x30000000f
Timer              TIMER_TIME(0x1f20)、TIMER_TIMECMP(0x1f21)、QEMUTimer； timebase=1e9；IRQ4；
                   clocksource/clockevent（rating 300/100）                oneshot；next=now+delta
UART               DATA 0x0、STATUS 0x4（TX_READY=1/RX_READY=2）、        ttyS0 irq=0；轮询 10ms；
                   RX ring 256；无 IRQ；Linux poll timer                  earlycon/console 0x10000000
Finisher           0x10009000/4；PASS=0x5555/FAIL=0x3333/RESET=0x7777      默认未启用
virtio-mmio        4 slot（0x30001000+i*0x200，IRQ8+i）；v2 modern；       slot3=blk/virtio0/IRQ11；
                   QUEUE_NUM_MAX=1024；desc/avail/used 地址；status         slot2=net/virtio1/IRQ10；
                   ACK/DRIVER/FEATURES_OK/DRIVER_OK；ISR/ACK             status=0x0f
virtio-blk         capacity=8521728；blk_size=512；seg_max=254；           [vda] 4.06GiB；
                   num_queues=1；1 个 virtqueue（1024）                    vda1 64MiB + vda2 4GiB
virtio-net         mac=52:54:00:12:34:56；mtu=1500；mq=1；3 个 virtqueue   eth0；IRQ10
MBR/磁盘           LBA0 512B；p1 type 0xEA LBA2048 sectors131072；        p1 raw ELF 64MiB；
                    p2 type 0x83 LBA133120 sectors8388608                  p2 ext4 4GiB
ELF kernel         ELF64 ET_EXEC machine 0xE9 entry 0xffffffff80000000； e_entry 映射物理 0；
                   .note.pto.isa PTO 0.58.6；13 PHDR；32 SHDR             entry=0；image_end=0xcf5351
FDT                /memory@0 三段；/cpus timebase；/soc UART/timer/4 virtio；  size 0x6d6；装载 0x1ffcf910
                   /chosen bootargs/stdout-path/rng-seed                    bootargs 见 L4.done
ext4               superblock 0xEF53；blocksize 4096；inodes 262144；     UUID 5b1e7a3c...；
                   group desc 64B；inode 256B；extent；fstab inode 62      /dev/vda2 / 192B，extent 9038
```

### 7.5 结论与注意事项

```text
1. 本场景唯一“设备”总线是 CPU 内部 SSR + 4 个 virtio-mmio；无 PCI/ACPI/UEFI/GRUB。
2. 引导 ROM 是宿主 QEMU C 代码，不是客体可执行固件：它只解析 MBR p1 的裸 ELF，
   校验 .note.pto.isa，按 p_paddr 装载并映射 e_entry 到物理地址。
3. 实际内核 ET_EXEC 的 p_paddr 布局从物理 0 开始，e_entry 0xffffffff80000000
   映射到物理 0；Linux 通过 head.S 建立低/高页表、写 legacy MMTBASE/MMCONFIG
   （0x8000000000000002，5 级/sv57）后跳到高地址 start_kernel。
4. 中断只有每 CPU linx,cpu-intc（64 位 IPENDING + EOIEI）；timer 通过 SSR 定时，
   无独立 timer MMIO；UART 无中断，Linux 依赖 10 ms 轮询。
5. virtio-mmio 现代传输实际被 Linux 协商为 queue-num=1024（尽管 QEMU virtio-blk
   conf.queue_size=256、seg_max=254）；slot3=virtio-blk/virtio0/IRQ11，
   slot2=virtio-net/virtio1/IRQ10，slot0/1 为空。
6. 磁盘是 MBR 双分区：p1 裸 ELF（type 0xEA）、p2 ext4（type 0x83）；无 GPT、
   无 FAT32 ESP；p2 的 /etc/fstab 由构建脚本改为 /dev/vda2。
7. 实际 guest 报告 isa=rv64imac、mmu=sv57，systemd 日志显示 Detected architecture
   riscv64；这是 Linx Linux 端口复用 RISC-V 风格命名/ABI 的实测现象，文档按
   实际值记录，不将其误写成标准 RISC-V 或标准 UEFI 启动链。
```

```text
限制/未覆盖项（与 L4 实际一致）
- 仅验证 -smp 1；Core4（-smp 4）未在 L4 使用。
- 未启用 DFX memwatch/cross-model-dump/tile-dump、finisher（LINX_VIRT_TEST_FINISHER）。
- 未启用外部 linx,intc；未创建 PCI/ACPI/第二 UART。
- 未使用 -dtb 覆盖、未使用 -initrd；FDT 全部由 linx_virt_build_fdt 生成。
- 内核源码为基于官方 Linux 7.1.8 的 Linx 7.1.8-linx 补丁树；标准 Linux 主线不包含 arch/linx 这些结构与 QEMU 设备。
```



