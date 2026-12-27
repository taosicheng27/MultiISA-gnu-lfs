<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU (LFS-loongarch64) EDK2 LoongArch64 + GRUB + EFI stub 场景：相关设备可编程数据结构源码分析

> 版本：V1.1.0（2026-12-26）
> 场景：`qemu-system-loongarch64 -machine virt` + EDK2 LoongArch64 pflash + GRUB standalone loongarch64-efi + `vmlinux-7.1.8.efi` EFI stub + ext4 根盘（LFS 13.1-systemd，Linux 7.1.8）
> 主要源码：
> - QEMU（工作区 patched 树）：`src/targets/linx64/qemu-linx/hw/loongarch/`、`hw/intc/`、`hw/block/pflash_cfi01.c`、`hw/nvram/fw_cfg.c`、`hw/char/serial*.c`、`hw/rtc/ls7a_rtc.c`、`hw/acpi/generic_event_device.c`、`hw/pci-host/gpex*.c`、`hw/virtio/`、`target/loongarch/`
> - Linux 7.1.8（loongarch64 目标）：`arch/loongarch/`、`drivers/irqchip/`、`drivers/clocksource/`、`drivers/rtc/rtc-loongson.c`、`drivers/virtio/`、`drivers/block/virtio_blk.c`、`drivers/net/virtio_net.c`、`drivers/firmware/efi/libstub/`、`fs/ext4/`、`block/partitions/efi.h`、`include/uapi/linux/`
> - 固件/引导：工作区 `vendor/firmware/edk2-loongarch64-code.fd`/`edk2-loongarch64-vars.fd`（纯源码构建 EDK2 LoongArch64）、`build/targets/loongarch64/host/grub-efi/bin/grub-mkstandalone`（纯源码构建 GRUB 2.14，`loongarch64-efi`）、`scripts/lfs/stages/chapter11-diskboot-uefi.sh`
>
> 说明：工作区未保留 EDK2/GRUB 上游完整源码树，二者按“固件/GRUB 实际行为 + 启动日志 + 对外暴露的数据结构 + Linux 侧消费代码”整理；QEMU 与 Linux 侧结构均直接取自工作区源码。所有字段、偏移、位域、默认值均标注来源符号或文件。

## 1. 场景、设备清单与地址/中断总览

### 1.1 启动命令与设备拓扑

```text
QEMU (LFS-loongarch64) L4 启动命令（chapter11-diskboot-uefi.sh）
└── qemu-system-loongarch64
    ├── -machine virt                       # 默认 CPU = la464，默认 NIC = virtio-net-pci
    ├── -m 512M -smp 1 -no-reboot
    ├── -drive if=pflash,format=raw,readonly=on,file=fw-code.fd
    │   └── pflash0 = edk2-loongarch64-code.fd（16 MiB，EDK2 UEFI code）
    ├── -drive if=pflash,format=raw,file=fw-vars.fd
    │   └── pflash1 = edk2-loongarch64-vars.fd（16 MiB，清零的 UEFI 变量存储）
    ├── -drive if=none,id=vd0,file=lfs-loongarch64-disk.img,format=raw,snapshot=on
    ├── -device virtio-blk-pci,drive=vd0
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    ├── -display none -serial stdio -monitor none
    └── 未传 -bios / -kernel / -append / -cpu

virt 机器创建的外设（hw/loongarch/virt.c: virt_init / virt_irq_init / virt_devices_init）
├── CPU：1 × LoongArch LA464（TARGET_KERNEL 默认 cpu_type "la464"）
├── IOCSR 空间（system_iocsr / as_iocsr）
│   ├── iocsr_misc（0x0..0x428）：VERSION/FEATURE/VENDOR/CPUNAME/MISC_FUNC
│   ├── IPI 邮箱（SMP_IPI_MAILBOX=0x1000, MAIL_SEND=0x1048, ANY_SEND=0x1158）
│   └── ExtIOI（APIC_BASE=0x1400, region 0x900）
├── MMIO 外设
│   ├── PCH PIC        0x10000000 / 0x400
│   ├── LS7A RTC       0x100d0100 / 0x100
│   ├── ACPI GED       0x100e0000（evt）+ 0x100e0004（memhp）+ 0x100e001c（regs）+ 0x100e0020（cpuhp）
│   ├── platform-bus   0x16000000 / 0x2000000（L4 未挂设备）
│   ├── PCIe PIO       0x18004000 / 0xC000
│   ├── pflash0/1      0x1c000000 / 0x1d000000（各 16 MiB）
│   ├── fw_cfg         0x1e020000（data）+ 0x1e020008（ctl）+ 0x1e020010（DMA）
│   ├── UART0..3       0x1fe001e0 + i*0x100（16550A）
│   ├── PCIe ECAM      0x20000000 / 0x08000000（128 buses）
│   ├── PCIe MMIO32    0x40000000 / 0x40000000（1 GiB）
│   ├── PCH MSI        0x2ff00000 / 0x8（MSI doorbell）
│   └── DINTC          0x2fe00000 / 0x100000（仅 dmsi 启用时创建；L4 默认未启用）
├── PCIe 设备（virtio-blk-pci / virtio-net-pci，由 -device 挂到 GPEX root bus）
│   ├── GPEX host bridge（gpex-pcihost，ECAM/PIO/MMIO/4 INTx）
│   ├── virtio-blk-pci（vendor 0x1af4，transitional 0x1001 / modern 0x1042）
│   └── virtio-net-pci（vendor 0x1af4，transitional 0x1000 / modern 0x1041）
└── 固件/存储
    ├── pflash0：EDK2 UEFI code（FV 0x1C000000 size 0x3A0000）
    ├── pflash1：EDK2 vars（清零 16 MiB，Variable/Ftw 初始格式化）
    └── vd0：GPT 磁盘（ESP FAT32 64 MiB + ext4 root 4 GiB）
```

### 1.2 物理地址空间（QEMU / EDK2 / Linux 三方视图）

```text
物理地址                                        大小/属性           来源/使用者
─────────────────────────────────────────────────────────────────────────────────────
0x0000_0000 .. 0x0FFF_FFFF                      256 MiB DRAM        低内存窗（VIRT_LOWMEM）
  ├─ 0x0000_0000 .. 0x000F_FFFF                 1 MiB                direct boot boot_info 保留区
  ├─ 0x0000_9000 .. 0x0FFF_FFFF                 PEI 内存             PeiInstallPeiMemory(0x90000, 0xFF70000)
  ├─ 0x0FEF_E000（日志 0xFEFE000）                DTB                  EDK2 FdtClientDxe 日志 DTB 地址
  └─ 0x0010_0000                                FDT_BASE             QEMU 写入初始 FDT（virt-fdt-build.c）
0x1000_0000 .. 0x1000_03FF                      PCH PIC 寄存器        loongarch_pch_pic
0x100D_0100 .. 0x100D_01FF                      LS7A RTC             ls7a_rtc
0x100E_0000 .. 0x100E_0003                      GED evt selector     ACPI GED ESEL
0x100E_0004 .. 0x100E_001B                      GED mem hotplug      24 B（L4 无 ram_slots，空置）
0x100E_001C .. 0x100E_001E                      GED regs             sleep_ctl/status/reset（3 B）
0x100E_0020 ..                                  GED CPU hotplug      CPU hotplug 寄存器
0x1600_0000 .. 0x17FF_FFFF                      platform-bus MMIO     32 MiB，L4 未使用
0x1800_4000 .. 0x1800_FFFF                      PCIe PIO window      gpex.pio（0xC000）
0x1C00_0000 .. 0x1CFF_FFFF                      pflash0              EDK2 code（只读，16 MiB）
0x1D00_0000 .. 0x1DFF_FFFF                      pflash1              EDK2 vars（16 MiB）
0x1E02_0000 .. 0x1E02_0017                      fw_cfg               data/ctl/dma 三个 MMIO 区
0x1FE0_01E0 .. 0x1FE0_05DF                      4 × 16550A UART      每口 0x100
0x2000_0000 .. 0x27FF_FFFF                      PCIe ECAM            128 buses × 1 MiB
0x2FE0_0000 .. 0x2FEF_FFFF                      DINTC（可选）         dmsi 启用时
0x2FF0_0000 .. 0x2FF0_0007                      PCH MSI doorbell     写低 8 位为 MSI vector
0x4000_0000 .. 0x7FFF_FFFF                      PCIe MMIO32          1 GiB（highmem-mmio=false 默认）
0x8000_0000 .. 0x8FFF_FFFF                      256 MiB DRAM        高内存窗（VIRT_HIGHMEM）
IOCSR 特殊空间（iocsrrd/iocsrwr，非普通 load/store）：
  0x0000..0x0427  iocsr_misc            + 0x0400-0x0427 MISC_FUNC
  0x1000..0x104F  IPI mailbox           + 0x1158 ANY_SEND
  0x1400..0x1CFF  ExtIOI                （0x14a0 nodemap … 0x1c00 coremap）
  0x4000_0000     ExtIOI 虚拟扩展（可选）
```

### 1.3 中断路由矩阵（QEMU virt 拓扑）

```text
CPUINTC（CPU 核内，CSR.ECFG.IM / CSR.ESTAT.IS，位 0..14）
  ├── IRQ 0..3   IPI（IPI mailbox 写入 CORE_SET → CPU 引脚）
  ├── IRQ 11     CPU Timer（TCFG/TVAL/TINTCLR）
  ├── IRQ 12     IPI（QEMU 定义 IRQ_IPI=12）
  ├── IRQ 2..9   HWI0..7：ExtIOI 每 CPU 8 条 parent_irq 接入 CPU gpio_in(pin+2)
  └── IRQ 14     DMSI（可选）

ExtIOI（IOCSR @0x1400，256 向量）
  ├── 输入 0..31   ← PCH PIC 输出 0..31（32 个中断源）
  ├── 输入 32..255 ← PCH MSI（doorbell 写入 data 低 8 位 = ExtIOI 向量号）
  ├── 输出 → 每 CPU 8 条 IP 线：CPU 引脚 2..9（LS3A_INTC_IP=8）
  └── coremap/ipmap 决定向量 → CPU → IP 线

PCH PIC（MMIO @0x10000000，32 输入，输出接到 ExtIOI 0..31）
  ├── irq 2..5  ← UART0..3（GSI 66..69）
  ├── irq 6     ← LS7A RTC（GSI 70）
  ├── irq 7     ← ACPI GED SCI（GSI 71）
  ├── irq 8..9  ← platform-bus（GSI 72..73）
  └── irq 16..19 ← GPEX PCIe INTx A/B/C/D（GSI 80..83）

PCH MSI（MMIO @0x2ff00000，8 字节写触发）
  ├── QEMU 内部 irq_base=32 / num=224（virt.c）
  ├── 写入 val 低 8 位 → 内部 index = val-32 → ExtIOI 输入 = index+32 = val
  └── ACPI MADT(MSI_PIC) 发布 start=0x40(64) / count=0xC0(192) → 使用 ExtIOI 64..255
       Linux pch-msi 将 MSI data 设为 hwirq（64..255），doorbell=0x2ff00000

PCIe INTx swizzle（gpex.c: gpex_swizzle_map_irq_fn）
  └── pin = (PCI_SLOT(devfn) + pin) % nirq（nirq = PCI_NUM_PINS = 4）
      GPEX irq[0..3] → PCH PIC 输入 16..19（GSI 80..83）
```

### 1.4 启动链各阶段涉及的设备与数据结构

```text
阶段                          主动设备/接口                         关键数据结构
──────────────────────────────────────────────────────────────────────────────────────
QEMU 复位（PC=0x1c000000）    CPU reset / pflash0                   CSR 初值、CFI flash 存储
EDK2 SEC/PEI/DXE              pflash0/1、fw_cfg、PCIe、GPEX、UART    FV/PEI 内存、fw_cfg 文件、PCI 配置空间
EDK2 BDS                      virtio-blk-pci                        PCI virtio-pci 能力、virtqueue、virtio-blk 配置
EDK2 加载 GRUB                ESP FAT32、PE/COFF                    FAT32 BPB/目录、PE32+ 头
GRUB standalone               ext4 p2、UEFI LoadedImage              ext4 超级块/inode/extent、LoadOptions
EFI stub (vmlinux.efi)        EFI SystemTable/MemoryMap/ConfigTable  PE/COFF 头、EFI 描述符、KASLR 重定位
Linux 内核启动                CPU CSR/DMW、ExtIOI、PCH PIC、UART     GDT/页表、中断控制器寄存器
systemd                       virtio-blk-pci、virtio-net-pci、RTC    virtqueue、virtio-net/blk 配置、RTC 时间
关机                          ACPI GED                              FADT sleep_ctl / SLP_EN+S5
```

## 2. CPU（LoongArch LA464）可编程寄存器

### 2.1 CPUCFG 配置寄存器（QEMU target/loongarch/cpu.c: loongarch_la464_initfn）

```text
CPUCFG[n]（通过 cpucfg 指令访问；QEMU 只实现 n=0..20 中部分）
├── cpucfg[0]  PRID = 0x0014C010
│   └── [31:0] PRID（处理器识别）
├── cpucfg[1]（基础能力/地址宽度）
│   ├── [1:0]   ARCH = 2（LA64）
│   ├── [2]     PGMMU = 1
│   ├── [3]     IOCSR = 1
│   ├── [11:4]  PALEN = 0x2f（48 位物理地址，值=位数-1）
│   ├── [19:12] VALEN = 0x2f（48 位虚拟地址）
│   ├── [20]    UAL = 1（非对齐访问）
│   ├── [21]    RI = 1（随机指令）
│   ├── [22]    EP = 1（扩展页表/EPT）
│   ├── [23]    RPLV = 1
│   ├── [24]    HP = 1（Huge Page）
│   ├── [25]    CRC = 1
│   └── [26]    MSG_INT（消息中断，可选）
├── cpucfg[2]（FP/向量/虚拟化）
│   ├── [0]     FP = 1
│   ├── [1]     FP_SP = 1
│   ├── [2]     FP_DP = 1
│   ├── [5:3]   FP_VER = 1
│   ├── [6]     LSX = 1
│   ├── [7]     LASX = 1
│   ├── [14]    LLFTP = 1
│   ├── [17:15] LLFTP_VER = 1
│   ├── [21]    LSPW = 1
│   ├── [22]    LAM = 1
│   └── [24]    HPTW（硬件页表遍历）
├── cpucfg[3]（缓存/杂项，QEMU LA464 置 0）
├── cpucfg[4]  CC_FREQ = 100_000_000（100 MHz 晶振频率）
├── cpucfg[5]  [15:0] CC_MUL = 1；[31:16] CC_DIV = 1
├── cpucfg[6]  PMP：PMP[0]、PMVER[3:1]、PMNUM[7:4]、PMBITS[13:8]、UPM[14]
├── cpucfg[16] 缓存属性位图（L1I/L1D/L2/L3 私有/包含/统一）
├── cpucfg[17] L1I：WAYS[15:0]=3；SETS[23:16]=8；SIZE[30:24]=6
├── cpucfg[18] L1D：WAYS=3；SETS=8；SIZE=6
├── cpucfg[19] L2U：WAYS=15；SETS=8；SIZE=6
└── cpucfg[20] L3U：WAYS=15；SETS=14；SIZE=6
```

> FDT `/cpus/cpu@0` 的 `compatible` 取自 `cpu->dtb_compatible = "loongarch,Loongson-3A5000"`。

### 2.2 CSR 寄存器分组与地址（arch/loongarch/include/asm/loongarch.h + QEMU target/loongarch/cpu-csr.h）

```text
CSR 编号（csrrd/csrwr/csrxchg 立即数）
├── 基础控制
│   ├── 0x00 CRMD      当前模式：PLV[1:0], IE[2], DA[3], PG[4], DATF[6:5], DATM[8:7], WE[9]
│   ├── 0x01 PRMD      异常前模式：PPLV[1:0], PIE[2], PWE[3]
│   ├── 0x02 EUEN      扩展单元：FPEN[0], LSXEN[1], LASXEN[2], LBTEN[3]
│   ├── 0x03 MISC      VA32[3:0], DRDTL[7:4], RPCNTL[11:8], ALCL[15:12], DWPL[18:16]
│   ├── 0x04 ECFG      异常/中断使能：IM/LIE[14:0]（bit15 为 msg），VS[18:16]
│   ├── 0x05 ESTAT     异常/中断状态：IS[14:0], ESUBCODE[30:22], EXC/ECODE[21:16]
│   ├── 0x06 ERA       异常返回地址
│   ├── 0x07 BADV      出错虚拟地址
│   ├── 0x08 BADI      出错指令
│   └── 0x0C EENTRY    异常入口基址
├── TLB/MMU
│   ├── 0x10 TLBIDX    INDEX[11:0], PS[29:24], NE/EHINV[31]
│   ├── 0x11 TLBEHI    VPPN[47:13]（64 位）；E[0] 在 TLB 条目中
│   ├── 0x12 TLBELO0   TLB EntryLo0：V[0], D[1], PLV[3:2], MAT[5:4], G[6], P[7], W[8],
│   │                  PPN[47:12], NR[61], NX[62], RPLV[63]
│   ├── 0x13 TLBELO1   同上（双页 TLB 的第二页）
│   ├── 0x18 ASID      ASID[9:0], ASIDBITS[23:16]（QEMU 初值 0xa）
│   ├── 0x19 PGDL      高半区页表基址（VA[VALEN-1]=0）
│   ├── 0x1A PGDH      高半区页表基址（VA[VALEN-1]=1）
│   ├── 0x1B PGD       当前页表基址
│   ├── 0x1C PWCL      页表遍历低位配置：PTBASE[4:0], PTWIDTH[9:5],
│   │                  DIR1BASE[14:10], DIR1WIDTH[19:15],
│   │                  DIR2BASE[24:20], DIR2WIDTH[29:25], PTEWIDTH[31:30]
│   ├── 0x1D PWCH      DIR3BASE[5:0], DIR3WIDTH[11:6], DIR4BASE[17:12],
│   │                  DIR4WIDTH[23:18], HPTW_EN[24]
│   ├── 0x1E STLBPS    PS[4:0]（STLB 页大小）
│   ├── 0x1F RVACFG    RBITS[3:0]（缩减虚拟地址）
│   └── 0x88..0x8F TLBR*（TLB refill 专用入口/保存/BADV/ERA/ELO/EHI/PRMD）
├── 配置/身份
│   ├── 0x20 CPUID     COREID[10:0]（QEMU CSR_CPUID = cpu_index）
│   ├── 0x21 PRCFG1    SAVE_NUM[3:0]=8, TIMER_BITS[11:4]=0x2f, VSMAX[14:12]=7
│   ├── 0x22 PRCFG2    PGMASK_SUPP = 0x3FFFF000
│   ├── 0x23 PRCFG3    TLB_TYPE[3:0]=2, MTLB_ENTRY[11:4]=63,
│   │                  STLB_WAYS[19:12]=7, STLB_SETS[27:20]=8
│   └── 0x30..0x3F SAVE0..15（内核保存寄存器；QEMU 分配 KS4/KS5 给 KVM）
├── 定时器
│   ├── 0x40 TID       定时器 ID
│   ├── 0x41 TCFG      EN[0], PERIOD[1], INIT_VAL[47:2]
│   ├── 0x42 TVAL      当前剩余计数
│   ├── 0x43 CNTC      定时器偏移
│   └── 0x44 TINTCLR   TI[0]（写 1 清中断）
├── 缓存/杂项
│   ├── 0x60 LLBCTL    ROLLB[0], WCLLB[1], KLO[2]
│   ├── 0x80 IMPCTL1   （boot 中用于 4K 页 STFILL 位）
│   └── 0x81 IMPCTL2
├── 异常/机器检查
│   ├── 0x90 MERRCTL, 0x91 MERRINFO1, 0x92 MERRINFO2,
│   │   0x93 MERRENTRY, 0x94 MERRERA, 0x95 MERRSAVE
│   └── 0x98 CTAG
├── 消息中断（可选）
│   ├── 0xA0..0xA3 MSGIS0..3
│   └── 0xA4 MSGIR
├── 直接映射窗口
│   ├── 0x180 DMWIN0   MEM & IF
│   ├── 0x181 DMWIN1   MEM
│   ├── 0x182 DMWIN2   MEM
│   └── 0x183 DMWIN3   MEM
├── 性能计数器 0x200..0x207（PERFCTRL0/PERFCNTR0 .. PERFCTRL3/PERFCNTR3）
└── 调试 0x300..0x3xx / 0x500 DBG/DBERA/DSAVE
```

### 2.3 DMW（直接映射窗口）与启动值

```text
CSR_DMWINn 位域（QEMU target/loongarch/cpu-csr.h: FIELD(CSR_DMW, ...)）
├── PLV0[0], PLV1[1], PLV2[2], PLV3[3]  各特权级可访问
├── MAT[5:4]  内存访问类型：0=SUC(强序非缓存), 1=CAC(缓存), 2=WUC(写合并)
├── PSEG[27:25]（32 位模式）
└── VSEG[63:60]（64 位模式；窗口虚拟地址高 4 位）

Linux 64 位初始化常量（arch/loongarch/include/asm/loongarch.h）
├── DMW0: VSEG=0x8 → 0x8000_0000_0000_0000，PLV0=1，SUC（uncached / IO 映射）
├── DMW1: VSEG=0x9 → 0x9000_0000_0000_0000，MAT=1（CAC）+ PLV0，内核缓存直映
├── DMW2: VSEG=0xA → 0xA000_0000_0000_0000，MAT=2（WUC）+ PLV0
└── DMW3: 0
内核链接地址：VMLINUX_LOAD_ADDRESS = 0x9000_0000_0020_0000（物理 0x0020_0000 = 2 MiB）
```

### 2.4 中断与定时器（CPU 视图）

```text
CPU 中断编号（QEMU target/loongarch/cpu.h / Linux arch/loongarch/include/asm/irq.h）
├── N_IRQS = 15（ECFG.IM[14:0] / ESTAT.IS[14:0] 可屏蔽中断位）
├── IRQ_TIMER = 11        时钟中断
├── IRQ_IPI   = 12        IPI（另有 0..3 经典 IPI 位）
├── INT_DMSI  = 14        直接消息中断（可选）
└── HWI0..HWI7：ExtIOI 的 8 条输出接到 CPU gpio_in(pin+2)

定时器编程（Linux arch/loongarch/kernel/time.c）
├── TCFG.INIT_VAL = 周期计数（46 位）
├── TCFG.PERIOD = 1 周期模式 / 0 单次模式
├── TCFG.EN = 1 使能
├── TVAL 读剩余计数
└── TINTCLR.TI = 1 清定时器中断
```

## 3. IOCSR / IPI / 中断控制器

### 3.1 IOCSR 空间与 Misc（QEMU hw/loongarch/virt.h + virt.c: virt_iocsr_misc_ops）

```text
IOCSR misc（iocsr_mem，偏移 0x0..0x427；Linux LOONGARCH_IOCSR_*）
├── 0x0..0x7    VERSION_REG    读返回 0x11
├── 0x8..0xF    FEATURE_REG    IOCSRF 位图：
│   ├── bit0 TEMP, bit1 NODECNT, bit2 MSI, bit3 EXTIOI, bit4 CSRIPI,
│   ├── bit5 FREQCSR, bit6 FREQSCALE, bit7 DVFSV1, bit9 GMOD, bit11 VM, bit15 DMSI
├── 0x10..0x1F  VENDOR_REG
├── 0x20..0x27  CPUNAME_REG
├── 0x420..0x427 MISC_FUNC_REG（IOCSRM 位域）
│   ├── bit48 IOCSRM_EXTIOI_EN            # ExtIOI/PCI 中断路由使能
│   ├── bit49 IOCSRM_EXTIOI_INT_ENCODE
│   ├── bit51 IOCSRM_DMSI_EN
│   └── Linux: IOCSR_MISC_FUNC_SOFT_INT bit10, TIMER_RESET bit21, AVEC_EN bit51
├── 0x408..0x40F LOONGARCH_IOCSR_NODECNT
├── 0x428..       LOONGARCH_IOCSR_CPUTEMP
└── 0x51C..       LOONGARCH_IOCSR_SMCMBX
```

### 3.2 IPI 邮箱（IOCSR 0x1000 区 + QEMU hw/intc/loongson_ipi_common.{h,c}）

```text
IOCSR IPI 寄存器（每 CPU 一组；Linux LOONGARCH_IOCSR_IPI_*）
├── 0x1000 IPI_STATUS   只读：状态位
├── 0x1004 IPI_EN       读/写：中断使能位
├── 0x1008 IPI_SET      写 1 置状态位并触发 CPU IPI
├── 0x100C IPI_CLEAR    写 1 清状态位
├── 0x1020..0x103C MBUF0..3（4 × 64-bit = 8 × 32-bit buf）
├── 0x1040 IPI_SEND     发送 IPI：
│   ├── [7:0]    IP（目标中断位）
│   ├── [25:16]  CPU（目标 CPU arch_id）
│   └── [31]     BLOCKING
├── 0x1048 MBUF_SEND    发送邮箱消息：
│   ├── [31]     BLOCKING
│   ├── [25:16]  CPU
│   ├── [55:32]  DATA
│   └── [18:2]   BOX 选择（CORE_BUF_20 + (BOX<<2)）
└── 0x1158 ANY_SEND     任意 IOCSR 写：
    ├── [15:0]   addr（IOCSR 偏移）
    ├── [25:16]  CPU
    ├── [30:27]  data mask（字节写 mask 位）
    ├── [31]     BLOCKING
    └── [63:32]  data

QEMU IPICore 状态（loongson_ipi_common.h）
├── status  u32   已置位中断状态
├── en      u32   中断使能
├── set     u32   写 1 置位镜像
├── clear   u32   写 1 清除镜像
├── buf[8]  u32   4 个 64-bit 邮箱（低/高 32 位）
├── irq     qemu_irq  → CPU gpio 引脚
└── arch_id / cpu
寄存器偏移（相对 CORE 基址，loongson_ipi_common.h）
├── 0x00 CORE_STATUS_OFF, 0x04 CORE_EN_OFF, 0x08 CORE_SET_OFF, 0x0C CORE_CLEAR_OFF
├── 0x20 CORE_BUF_20, 0x28 CORE_BUF_28, 0x30 CORE_BUF_30, 0x38 CORE_BUF_38
└── 0x40 IOCSR_IPI_SEND, 0x48 IOCSR_MAIL_SEND, 0x158 IOCSR_ANY_SEND
```

### 3.3 ExtIOI（扩展 I/O 中断控制器；IOCSR @0x1400，QEMU loongarch_extioi_common.{h,c} + loongarch_extioi.c）

```text
ExtIOI 地址（APIC_BASE = 0x1000 + APIC_OFFSET(0x400) = 0x1400；MemoryRegion 大小 0x900）
├── 0x14A0..0x14BF  NODETYPE/NODEMAP  8 个 32-bit（QEMU nodetype[8]，相对偏移 0xa0..0xbf）
├── 0x14C0..0x14C7  IPMAP             2 个 32-bit（每 32 个中断 → 一个 IP 线映射）
├── 0x1600..0x161F  ENABLE            8 个 32-bit（256 中断使能位图）
├── 0x1680..0x169F  BOUNCE            8 个 32-bit（硬件 bounce 配置，QEMU 仅保存）
├── 0x1700..0x171F  ISR               8 个 32-bit（QEMU 全局 pending 位图）
├── 0x1800..0x181F  COREISR           每 CPU 8 个 32-bit（当前 CPU 的 pending）
├── 0x1C00..0x1CFF  COREMAP           64 个 32-bit（每字节一个向量 → 目标 CPU）
└── 范围/常量（include/hw/intc/loongarch_extioi_common.h）
    ├── LS3A_INTC_IP=8（每 CPU 8 条输出线）
    ├── EXTIOI_IRQS=256, EXTIOI_CPUS=4, EXTIOI_IRQS_BITMAP_SIZE=32
    ├── EXTIOI_IRQS_IPMAP_SIZE=8, EXTIOI_IRQS_COREMAP_SIZE=256
    └── EXTIOI_IRQS_NODETYPE_COUNT=16, EXTIOI_IRQS_GROUP_COUNT=8

QEMU 状态（LoongArchExtIOICommonState）
├── nodetype[8] u32、bounce[8] u32、isr[8] u32、enable[8] u32
├── ipmap[2] u32、coremap[64] u32
├── sw_pending[8] u32、sw_ipmap[8] u8、sw_coremap[256] u8
├── features/status（虚拟扩展）
├── irq[256]（每个中断输入的 qemu_irq）
└── cpu[]（每 CPU：coreisr[8], sw_isr[8] 位图, parent_irq[8], arch_id）

位语义
├── ENABLE[index].bit = 1 允许该向量向上传递
├── ISR/COREISR[index].bit = 1 表示该向量 pending（写 1 清除 COREISR）
├── COREMAP 每字节：低 8 位为目标 CPU arch_id（或位图编码，取决于
│   EXTIOI_ENABLE_CPU_ENCODE 状态位）
└── IPMAP 每字节：低 4 位为目标 IP 线编号（0..7，QEMU 对 >4 截回 0）

Linux 驱动（drivers/irqchip/irq-loongson-eiointc.c）
├── EIOINTC_REG_NODEMAP 0x14a0
├── EIOINTC_REG_IPMAP   0x14c0
├── EIOINTC_REG_ENABLE  0x1600
├── EIOINTC_REG_BOUNCE  0x1680
├── EIOINTC_REG_ISR     0x1800   # 对应 QEMU COREISR（每 CPU pending，写 1 清）
├── EIOINTC_REG_ROUTE   0x1c00   # 对应 QEMU COREMAP
├── 初始化：eiointc_router_init() 写 nodemap/ipmap/route/enable/bounce；
│   ISR 通过 iocsr_read32/64(0x1800+i*4/8) 读取并写 1 清
└── 虚拟扩展（可选）：EXTIOI_VIRT_FEATURES 0x40000000, CONFIG 0x40000004，仅 KVM/v-eiointc
```

### 3.4 PCH PIC（7A1000 I/O 中断控制器；MMIO @0x10000000，0x400）

```text
寄存器偏移（include/hw/intc/loongarch_pic_common.h；Linux irq-loongson-pch-pic.c）
├── 0x000 PCH_PIC_INT_ID      只读 ID：
│   ├── byte3 ID = 0x7
│   ├── byte4 VERSION = 0x1
│   └── byte6 IRQ_NUM = irq_num-1 = 0x1f（32 个输入）
├── 0x020 PCH_PIC_INT_MASK    64-bit（低 32 有效）：1=mask
├── 0x040 PCH_PIC_HTMSI_EN    64-bit：1=HT MSI 使能
├── 0x060 PCH_PIC_INT_EDGE    64-bit：1=边沿触发，0=电平触发
├── 0x080 PCH_PIC_INT_CLEAR   64-bit：写 1 清边沿 pending
├── 0x0C0 PCH_PIC_AUTO_CTRL0  （QEMU 丢弃写入）
├── 0x0E0 PCH_PIC_AUTO_CTRL1  （QEMU 丢弃写入）
├── 0x100..0x13F ROUTE_ENTRY[64]  每字节路由配置（qemu 写入 route_entry）
├── 0x200..0x23F HTMSI_VEC[64]     每字节路由向量（htmsi_vector）
├── 0x380 PCH_PIC_INT_REQUEST  只读/内部：原始请求（INTIRR）
├── 0x3A0 PCH_PIC_INT_STATUS   只读：服务中（INTISR & ~int_mask）
└── 0x3E0 PCH_PIC_INT_POL      64-bit：1=低电平/下降沿有效？(源码注释：0=高电平)

QEMU 状态（LoongArchPICCommonState）
├── parent_irq[64]（输出到 ExtIOI 的 qemu_irq）
├── id（union LoongArchPIC_ID）
├── int_mask, htmsi_en, intedge, intclr, auto_crtl0, auto_crtl1
├── intirr（0x380），intisr（0x3a0），last_intirr，int_polarity
├── route_entry[64]，htmsi_vector[64]
└── irq_num = VIRT_PCH_PIC_IRQ_NUM = 32

行为
├── 边沿：intedge bit=1；上升沿置 intirr；写 INT_CLEAR 清 irr/isr
├── 电平：intedge=0；irq level 直接置/清 intirr
├── 触发输出：val = mask & intirr & ~int_mask；取最低位 irq，
│   intisr 置位，并 qemu_set_irq(parent_irq[htmsi_vector[irq]], 1)
└── 输出 parent_irq 接到 ExtIOI 输入 0..31（virt_irq_init 循环连接）

Linux 驱动（irq-loongson-pch-pic.c）
├── PCH_PIC_MASK 0x20, HTMSI_EN 0x40, EDGE 0x60, CLR 0x80, AUTO0 0xc0,
│   AUTO1 0xe0, PCH_INT_ROUTE(irq)=0x100+irq, PCH_INT_HTVEC(irq)=0x200+irq,
│   PCH_PIC_POL 0x3e0
├── 每个寄存器 2 × 32 位（PIC_REG_COUNT=2）
└── gsi_base 来自 ACPI MADT Bio PIC：0x40（64）
```

### 3.5 PCH MSI（MSI doorbell @0x2ff00000，8 字节）

```text
寄存器语义（hw/intc/loongarch_pch_msi.c）
├── 地址范围：VIRT_PCH_MSI_ADDR_LOW = 0x2FF0_0000，长度 0x8
├── 写（任意宽度≤8）：val 低 8 位 = 向量号
│   ├── irq_num = (val & 0xff) - irq_base（QEMU virt 设置 irq_base=32）
│   ├── qemu_set_irq(pch_msi_irq[irq_num], 1) → ExtIOI 输入 (irq_num + 32) = val
│   └── 读返回 0
└── QEMU 配置（virt.c: virt_irq_init）
    ├── msi_irq_base = 32
    ├── msi_irq_num = 256 - 32 = 224
    └── pch_msi_irq[i] 连接到 ExtIOI 输入 i+32（i=0..223 → 32..255）

ACPI MADT MSI_PIC（virt-acpi-build.c: build_madt）
├── type 21, version 1
├── msg_address = VIRT_PCH_MSI_ADDR_LOW = 0x2FF00000
├── start = 0x40（64）
└── count = 0xC0（192）→ 使用 ExtIOI 输入 64..255

Linux 驱动（irq-loongson-pch-msi.c）
├── struct pch_msi_data { mutex; phys_addr_t doorbell; u32 irq_first; u32 num_irqs;
│                         unsigned long *msi_map; }
├── compose_msi_msg: msg.address_hi/lo = doorbell; msg.data = hwirq
└── 分配 hwirq 从 irq_first 起用 bitmap 分配
```

### 3.6 CPUINTC 与接线总结

```text
CPUINTC（drivers/irqchip/irq-loongarch-cpu.c）
├── mask/unmask：clear/set_csr_ecfg(ECFGF(hwirq))
├── handle_cpu_irq：读 CSR_ESTAT.IS，逐位 ffs → generic_handle_domain_irq
└── 域大小：EXCCODE_INT_NUM（=15）

接线（QEMU）
├── IPI 设备 → CPU gpio_in 引脚（IPI 中断）
├── Timer → CPU 内部 timer 中断（IRQ_TIMER=11）
├── ExtIOI 每 CPU 8 条输出 → CPU gpio_in(pin+2)，即 CPU 引脚 2..9
└── DINTC（可选）→ CPU gpio_in（dmsi=14）
```

### 3.7 中断控制器编程序列（Linux 实际启动）

```text
1. CPU 异常入口建立后，eiointc_router_init(0)
   ├─ 写 NODEMAP（0x14a0）：CPU 节点图
   ├─ 写 IPMAP（0x14c0）：每 32 个中断的目标 IP 线
   ├─ 写 ROUTE（0x1c00）：每个向量路由到目标 CPU
   ├─ 写 ENABLE（0x1600）：使能
   └─ 写 BOUNCE（0x1680）：配置
2. PCH-PIC ACPI 初始化
   ├─ 写 MASK（0x20）屏蔽未用中断、EDGE（0x60）/POL（0x3E0）设触发方式
   ├─ 写 HTMSI_VEC/ROUTE 配置到 ExtIOI 的路由
   └─ 设备驱动 unmask 时写 CLR（0x80）清 pending + 清 MASK 位
3. PCH-MSI ACPI 初始化
   └─ 为 PCI 设备 MSI/MSI-X 分配 hwirq（>=64），compose address=0x2ff00000
4. 设备中断
   ├─ UART0 IRQ→PCH PIC 2（GSI 66）
   ├─ RTC IRQ→PCH PIC 6（GSI 70）
   ├─ GED SCI→PCH PIC 7（GSI 71）
   └─ virtio PCI MSI-X/MSI → PCH MSI doorbell → ExtIOI
```

## 4. 固件存储与配置设备

### 4.1 pflash CFI01（QEMU hw/block/pflash_cfi01.c + hw/loongarch/virt.c: virt_flash_create/map）

```text
设备参数（virt_flash_create1 / virt.c）
├── type：TYPE_PFLASH_CFI01 "cfi.pflash01"
├── sector-length = VIRT_FLASH_SECTOR_SIZE = 256 KiB
├── width = 4（bank 宽度 4 字节）
├── device-width = 2（单设备 2 字节）
├── big-endian = false（little-endian）
├── id0 = 0x89, id1 = 0x18, id2 = 0x00, id3 = 0x00
├── num-blocks = size / sector-length = 16 MiB / 256 KiB = 64
├── flash0：base 0x1C000000，size 16 MiB，drive read-only（code）
├── flash1：base 0x1D000000，size 16 MiB，writable（vars）
└── 映射方式：memory_region_init_rom_device（直接 MMIO 读 array/写命令）

PFlashCFI01 状态结构（hw/block/pflash_cfi01.c）
├── blk, nb_blocs, sector_len, bank_width, device_width, max_device_width
├── features（PFLASH_BE=0, PFLASH_SECURE=1）
├── wcycle（命令周期计数：0=read array；>0 处于命令序列）
├── ro（只读）、cmd、status（状态寄存器）
├── ident0..3（设备 ID）
├── cfi_table[0x52]（CFI 查询表）
├── counter, writeblock_size（写缓冲区大小）
├── mem（MemoryRegion）、storage、blk_bytes/blk_offset
└── name

CFI 查询表关键字节（pflash_cfi01_fill_cfi_table）
├── 0x10..0x12 = 'Q','R','Y'
├── 0x13..0x14 = 0x01, 0x00   # Intel 命令集
├── 0x15..0x16 = 0x31, 0x00   # 主扩展表地址
├── 0x1B=0x45, 0x1C=0x55      # Vcc 范围
├── 0x20..0x26 = 超时字段
├── 0x27 = ctz32(device_len)  # 设备容量（2^N 字节；本配置 device_len=8MiB → 0x17）
├── 0x28..0x29 = 0x02,0x00    # 8/16 位接口
├── 0x2A = 0x0B（bank_width!=1）→ writeblock_size = 1<<11 * num_devices
├── 0x2C = 0x01               # 擦除块区域数
├── 0x2D..0x30 = blocks-1 / sector_len_per_device 编码
└── 0x31..0x35 = 'P','R','I','1','0'（PRI 扩展）

命令集（pflash_write 状态机，Intel 命令；cmd=value 低 8 位）
├── 0x00  → 回 read array（模型复位值）
├── 0x10/0x40  单字节编程（第二周期写数据）
├── 0x20  块擦除（第二周期 0xD0 确认；擦除整个 sector_len 为 0xFF；0xFF 回 read array）
├── 0x28  块擦除（同上）
├── 0x50  清 status 位（回 read array）
├── 0x60  块加锁/解锁（0xD0/0x01 确认）
├── 0x70  读状态寄存器（下一读返回 status）
├── 0x90  读设备 ID（下一读返回 ident0..3）
├── 0x98  CFI 查询（下一读返回 cfi_table）
├── 0xE8  写缓冲区（后续写入 counter 字节）
├── 0xF0  探测 AMD flash（回 read array）
└── 0xFF  读数组（read array）
状态寄存器位（status）
├── 0x80  Ready（编程/擦除完成）
├── 0x20  Block erase error
└── 0x10  Programming error

使用方
├── EDK2 VirtNorFlashDxe（DXE）+ FaultTolerantWriteDxe/VariableRuntimeDxe（写 pflash1）
│   └─ 启动日志：FtwWorkSpaceLba=0x1, WorkBlockSize=0x40000, SpareBlock=0x2
├── ACPI DSDT：FLS0/FLS1（_HID = "LNRO0015", _CRS memory32 fixed RW）
├── FDT：/flash@1c000000 compatible="cfi-flash", bank-width=4,
│   reg=flash0(0x1c000000,16M), flash1(0x1d000000,16M)
└── Linux 内核：Intel CFI 驱动（drivers/mtd/chips/cfi_cmdset_0001.c）
```

### 4.2 fw_cfg（QEMU hw/nvram/fw_cfg.c + hw/loongarch/fw_cfg.c + include/standard-headers/linux/qemu_fw_cfg.h）

```text
MMIO 布局（virt_fw_cfg_init: fw_cfg_init_mem_wide(
             ctl_addr=0x1E020008, data_addr=0x1E020000, data_width=8, dma_addr=0x1E020010)）
├── 0x1E02_0000 .. 0x1E02_0007  DATA 端口（8 字节宽，MemoryRegion 声明 BIG_ENDIAN）
│   └── 可按 1/2/4/8 字节读/写（wide data ops 最大 8 字节）
├── 0x1E02_0008 .. 0x1E02_0009  CTL 端口（2 字节写，BIG_ENDIAN）：写 selector
└── 0x1E02_0010 .. 0x1E02_0017  DMA 端口（8 字节）：
    ├── 读：返回 FW_CFG_DMA_SIGNATURE = 0x51454d5520434647（"QEMU CFG"）
    └── 写（8 字节或高/低 32 位两次写）：作为 guest 物理地址，
        读取 FWCfgDmaAccess 并执行传输

FWCfgDmaAccess（big-endian；include/standard-headers/linux/qemu_fw_cfg.h）
├── uint32_t control
│   ├── 0x01 ERROR
│   ├── 0x02 READ
│   ├── 0x04 SKIP
│   ├── 0x08 SELECT（control >> 16 = selector）
│   └── 0x10 WRITE
├── uint32_t length
└── uint64_t address

FWCfgFile（FW_CFG_FILE_DIR 内容；count 与条目均为 big-endian）
├── count (uint32_t, BE)
└── f[count]：
    ├── uint32_t size（BE）
    ├── uint16_t select（BE，= FW_CFG_FILE_FIRST(0x20)+index）
    ├── uint16_t reserved
    └── char name[56]（NUL 结尾）

Selector 常量
├── 0x00 FW_CFG_SIGNATURE      "QEMU" 签名
├── 0x01 FW_CFG_ID             version/DMA 能力（bit0 VERSION, bit1 DMA）
├── 0x03 FW_CFG_RAM_SIZE       u64（本机 512 MiB）
├── 0x05 FW_CFG_NB_CPUS        u16（本机 1）
├── 0x0F FW_CFG_MAX_CPUS       u16
├── 0x19 FW_CFG_FILE_DIR       文件目录（FWCfgFiles）
├── 0x20+ FW_CFG_FILE_FIRST    文件条目
└── 0x4000 WRITE 通道前缀、0x8000 ARCH 局部前缀、0xFFFF INVALID

本场景 QEMU 添加的条目（源码/日志）
├── 标量：FW_CFG_MAX_CPUS(0x0f)、FW_CFG_RAM_SIZE(0x03)、FW_CFG_NB_CPUS(0x05)
├── 文件：
│   ├── etc/memmap                  # struct memmap_entry[]（address,len,type,reserved）
│   ├── etc/smbios/smbios-tables    # SMBIOS 结构表
│   ├── etc/smbios/smbios-anchor    # SMBIOS 入口锚点
│   ├── etc/acpi/tables             # 所有 ACPI 表 blob（BIOS linker 命令操作对象）
│   ├── etc/acpi/rsdp               # RSDP blob
│   ├── etc/table-loader            # BIOS linker 命令流（alloc/pointer/checksum）
│   └── etc/system-states           # ACPI S 状态支持位图
├── EDK2 启动日志：
│   ├── Found FwCfg @ 0x1E020008/0x1E020000   # ctl/data 地址
│   └── Found FwCfg DMA @ 0x1E020010
└── Linux 驱动：drivers/firmware/qemu_fw_cfg.c
    ├── 通过 ACPI 节点 "QEMU0002" 或 DT "qemu,fw-cfg-mmio" 发现
    ├── sysfs 导出 /sys/firmware/qemu_fw_cfg/by_name/...
    └── 本机 FDT 节点 /fw_cfg@1e020000（reg size 0x18, dma-coherent）
```

### 4.3 platform-bus（可选设备容器）

```text
平台总线（virt.c: create_platform_bus；include/hw/core/platform-bus.h）
├── MMIO 基址：0x1600_0000，大小 0x0200_0000（32 MiB）
├── IRQ：VIRT_PLATFORM_BUS_IRQ=72, 73（每个设备占 1..num_irqs 个）
├── num_irqs = 2
├── L4 场景：未连接 TPM/其他 sysbus 设备（CONFIG_TPM 未启用），仅保留区域
└── FDT：platform_bus_add_all_fdt_nodes(... /platform-bus)
```

## 5. 串口、RTC、ACPI GED

### 5.1 16550A UART（QEMU hw/char/serial*.c + Linux include/uapi/linux/serial_reg.h + drivers/tty/serial/8250/）

```text
实例与地址（virt.c: virt_devices_init）
├── VIRT_UART_COUNT = 4
├── base[i] = 0x1FE0_01E0 + i * 0x100（i=0..3）
├── regshift = 0（每寄存器间隔 1 字节；serial_mm_read 用 addr >> regshift）
├── endianness = DEVICE_LITTLE_ENDIAN
├── baudbase 属性 = 115200（SerialState.baudbase 默认 115200）
├── IRQ[i] = VIRT_UART_IRQ + i = 66 + i（GSI），经 PCH PIC 输入 2+i
├── serial_hd(i)：UART0 接 -serial stdio/串口 hub，其余未连 chardev
└── ACPI/FDT 声明 UART 时钟 100 MHz：FDT clock-frequency=100000000；
    DSDT _DSD clock-frequency=0x05F5E100

寄存器（16550A，dlab = LCR & 0x80；offset 0..7；QEMU serial_ioport_read/write）
├── 0x00 (DLAB=0) RBR（读接收缓冲）/ THR（写发送保持）
│   └── (DLAB=1) DLL（波特率除数低 8 位，divider[7:0]）
├── 0x01 (DLAB=0) IER（中断使能）：
│   ├── bit0 RDI（接收数据）, bit1 THRI（发送保持空）,
│   │   bit2 RLSI（线状态）, bit3 MSI（调制解调状态）
│   └── (DLAB=1) DLM（除数高 8 位，divider[15:8]）
├── 0x02 (读) IIR（中断标识，只读）：
│   ├── bit0 NO_INT=1，bit3:1 ID：0x0 MSI, 0x2 THRI, 0x4 RDI, 0x6 RLSI, 0xC CTI
│   └── bit6 FIFO enabled (0xC0=16550A FIFO)
│   (写) FCR（FIFO 控制）：
│   ├── bit0 FE（FIFO 使能）, bit1 RFR（清 RX）, bit2 XFR（清 TX）,
│   │   bit3 DMS（DMA 模式）, bits7:6 触发级别（0=1B, 1=4B, 2=8B, 3=14B）
├── 0x03 LCR（线路控制）：
│   ├── bit7 DLAB, bit6 SBC（break）, bit5 SPAR, bit4 EPAR, bit3 PARITY,
│   │   bit2 STOP, bits1:0 WLEN（3=8 位）
├── 0x04 MCR（调制解调控制）：
│   ├── bit4 LOOP, bit3 OUT2, bit2 OUT1, bit1 RTS, bit0 DTR
├── 0x05 LSR（线路状态，只读）：
│   ├── bit7 FIFOE, bit6 TEMT, bit5 THRE, bit4 BI, bit3 FE, bit2 PE,
│   │   bit1 OE, bit0 DR
├── 0x06 MSR（调制解调状态，只读）：
│   ├── bit7 DCD, bit6 RI, bit5 DSR, bit4 CTS, bits3:0 delta（DDCD/TERI/DDSR/DCTS）
└── 0x07 SCR（scratch register）

QEMU SerialState（include/hw/char/serial.h）
├── divider[u16], rbr, thr, tsr, ier, iir, lcr, mcr, lsr, msr, scr, fcr
├── recv_fifo / xmit_fifo（Fifo8，UART_FIFO_LENGTH=16）
├── recv_fifo_itl, timeout_ipending, fifo_timeout_timer
├── baudbase, char_transmit_time, last_xmit_ts, poll_msl, modem_status_poll
├── irq（qemu_irq → PCH PIC）
└── SerialMM 额外：regshift, endianness, io MemoryRegion（大小 8<<regshift）

ACPI/FDT 描述
├── DSDT COM0..COM3：_HID="PNP0501", _UID=i, _CCA=1,
│   _CRS 内存 0x1fe001e0+... 范围 0x100, IRQ level active-high shared（GSI 66+i）
├── SPCR：16550，base 0x1fe001e0，GSI 66，115200（baud code 7），ANSI 终端
└── FDT：/serial@1fe001e0.. compatible="ns16550a", reg 0x100,
    clock-frequency=100MHz, interrupts=(irq,4), /chosen/stdout-path 指向 serial@1fe001e0

Linux 8250
├── PORT_16550A 端口，irq = GSI 66，uartclk = 100000000 Hz
├── 115200 baud 除数 = 100MHz / (16*115200) ≈ 54（DLL=54, DLM=0）
└── console=ttyS0 → 内核串口打印 + serial-getty@ttyS0 登录
```

### 5.2 LS7A RTC（QEMU hw/rtc/ls7a_rtc.c + Linux drivers/rtc/rtc-loongson.c）

```text
寄存器（基址 0x100D_0100；QEMU/ Linux 定义一致）
├── 0x20 SYS_TOYTRIM       TOY 校准（Linux: TOY_TRIM_REG，初始化 0）
├── 0x24 SYS_TOYWRITE0     TOY 写低 32 位（TIME OF YEAR）
├── 0x28 SYS_TOYWRITE1     TOY 写高 32 位（年份）
├── 0x2C SYS_TOYREAD0      TOY 读低 32 位
├── 0x30 SYS_TOYREAD1      TOY 读高 32 位
├── 0x34 SYS_TOYMATCH0     闹钟匹配 0
├── 0x38 SYS_TOYMATCH1     闹钟匹配 1
├── 0x3C SYS_TOYMATCH2     闹钟匹配 2
├── 0x40 SYS_RTCCTRL       RTC 控制
│   ├── bit13 RTCEN（RTC 计数使能）
│   ├── bit11 TOYEN（TOY 使能）
│   └── bit8  EO（晶振使能，32.768 kHz）
├── 0x60 SYS_RTCTRIM       RTC 校准（Linux: RTC_TRIM_REG）
├── 0x64 SYS_RTCWRTIE0     RTC 写计数值（源码拼写 RTCWRTIE0；Linux RTC_WRITE0_REG）
├── 0x68 SYS_RTCREAD0      RTC 读计数值
├── 0x6C SYS_RTCMATCH0     RTC 匹配 0
├── 0x70 SYS_RTCMATCH1     RTC 匹配 1
└── 0x74 SYS_RTCMATCH2     RTC 匹配 2

TOY 位域（QEMU FIELD(TOY, ...) / Linux GENMASK）
├── MON[31:26]（1-12）
├── DAY[25:21]（1-31）
├── HOUR[20:16]
├── MIN[15:10]
├── SEC[9:4]
└── MSEC[3:0]
TOY_MATCH 位域
├── YEAR[31:26]（6 位）
├── MON[25:22], DAY[21:17], HOUR[16:12], MIN[11:6], SEC[5:0]

QEMU LS7ARtcState（hw/rtc/ls7a_rtc.c）
├── offset_toy, offset_rtc（绝对时间偏移，迁移保持）
├── data, tidx
├── toymatch[3], toytrim, cntrctl, rtctrim, rtccount, rtcmatch[3]
├── toy_timer[3], rtc_timer[3]（QEMUTimer*）
└── irq（qemu_irq → PCH PIC 6，GSI 70）

行为
├── 写 RTC_CTRL 改变 TOYEN/RTCEN 时：启动/停止对应 3 个匹配定时器
├── TOY 写：qemu_get_timedate + 字段覆盖 → 重算 offset_toy
├── RTC 计数：32768 Hz（LS7A_RTC_FREQ）
└── 中断：匹配定时器触发 irq；Linux 在 TOY_MATCH0_REG 写 0 清中断

平台声明
├── ACPI DSDT：未显式建 RTC 节点（通过 FDT/ACPI 固定？Linux 通过 FDT compatible）
├── FDT：/rtc@100d0100 compatible="loongson,ls7a-rtc",
│   reg=(0x100d0100,0x100), interrupts=(6,4) 指向 PCH PIC
└── Linux：rtc-loongson.c 匹配 "loongson,ls7a-rtc"，regmap 32-bit/32-bit/stride 4
```

### 5.3 ACPI GED（Generic Event Device）与复位/关机（QEMU hw/acpi/generic_event_device.c + virt.c + virt-acpi-build.c）

```text
GED MMIO 区域（virt.h 计算值）
├── 0x100E_0000  evt 区：GED event selector（4 字节，ESEL）
├── 0x100E_0004  memhp 区：memory hotplug io（24 字节，MEMORY_HOTPLUG_IO_LEN=24）
├── 0x100E_001C  regs 区：3 字节（ACPI_GED_REG_COUNT=3）
│   ├── +0x00 = 0x100E_001C  ACPI_GED_REG_SLEEP_CTL  sleep control
│   ├── +0x01 = 0x100E_001D  ACPI_GED_REG_SLEEP_STS  sleep status
│   └── +0x02 = 0x100E_001E  ACPI_GED_REG_RESET      reset
└── 0x100E_0020  cpuhp 区：CPU hotplug 寄存器（has_hotpluggable_cpus=true）

GED 控制位（include/hw/acpi/generic_event_device.h）
├── SL_TYP_POS=2, SLP_TYP_MASK=0x07
├── SLP_TYP_S5=0x05
├── SLP_EN=0x20
└── RESET_VALUE=0x42

GED 事件位（ged-event property）
├── bit0 MEM_HOTPLUG_EVT(0x1)  # QEMU: ms->ram_slots=0 → 未启用
├── bit1 PWR_DOWN_EVT(0x2)     # 始终启用
├── bit2 NVDIMM(0x4)
├── bit3 CPU_HOTPLUG_EVT(0x8)  # has_hotpluggable_cpus=true → 启用
├── bit4 PCI_HOTPLUG_EVT(0x10)
└── bit5 ERROR_EVT(0x20)
本机实际：event = 0x2 | 0x8 = 0x0A

写入行为（ged_regs_write，1 字节访问）
├── SLEEP_CTL：slp_typ=(data>>2)&7；slp_en=data&0x20；
│   slp_en && slp_typ==5 → qemu_system_shutdown_request(GUEST_SHUTDOWN)
│   └── 关机写入值 = SLP_EN(0x20) | (SLP_TYP_S5(5)<<2) = 0x34
├── SLEEP_STS：忽略
└── RESET：写 0x42 → qemu_system_reset_request(GUEST_RESET)

GED 事件读取（ged_evt_read）
├── 读 ESEL 偏移：返回 ged_st->sel 并清零（读后清）
└── 事件中断：GED 输出接到 PCH PIC 输入 7（GSI 71，VIRT_SCI_IRQ）

ACPI 绑定
├── DSDT GED：_HID = "ACPI0013", _UID = "GED", _CRS 中断 = GSI 71（边沿高有效）
│   ├── _EVT 方法读取 ESEL，按位调用热插拔扫描方法
│   ├── ERGE 区：AML_GED_EVT_REG（GED event selector）
│   └── _S5 = {5,0,0,0}（ACPI_GED_SLP_TYP_S5）
├── FADT：
│   ├── flags = HW_REDUCED_ACPI | RESET_REG_SUP
│   ├── sleep_control GAS → 0x100E_001C（8-bit SystemMemory）
│   ├── sleep_status  GAS → 0x100E_001D
│   ├── reset_register GAS → 0x100E_001E，reset_value=0x42
│   └── FACS 64 字节
├── FDT：
│   ├── /ged@100e001c compatible="syscon", reg 3, reg-shift=0, reg-io-width=1
│   ├── /reboot compatible="syscon-reboot", offset=2, value=0x42
│   └── /poweroff compatible="syscon-poweroff", offset=0, value=0x34
└── Linux：poweroff 走 ACPI S5 或 syscon-poweroff；关闭 QEMU 进程并正常退出
```

## 6. PCIe GPEX 与 virtio 设备

### 6.1 GPEX PCIe host bridge（QEMU hw/pci-host/gpex.{c,h} + hw/loongarch/virt.c: virt_devices_init）

```text
GPEXConfig（include/hw/pci-host/gpex.h）
├── ecam  { base = 0x2000_0000, size = 0x0800_0000 }   # 128 MiB → 128 buses × 1 MiB
├── pio   { base = 0x1800_4000, size = 0x0000_C000 }   # window 偏移 0x4000
├── mmio32{ base = 0x4000_0000, size = 0x4000_0000 }   # 1 GiB（默认 highmem-mmio=false）
├── mmio64{ base = 0x4000_0000, size = 0x4000_0000 }   # 默认未启用 highmem-mmio
├── irq   = VIRT_GSI_BASE + VIRT_DEVICE_IRQS = 64 + 16 = 80
├── bus   = PCIBus（PCIe root bus）
└── pci_native_hotplug

GPEXHost 状态（gpex.h）
├── PCIDevice 或 PCIExpressHost parent
├── gpex_root（GPEXRootState）
├── io_ioport / io_mmio / io_ioport_window / io_mmio_window MemoryRegion
├── irq[PCI_NUM_PINS=4]（GPEXIrq { qemu_irq irq; int irq_num; }）
├── num_irqs = PCI_NUM_PINS = 4
├── allow_unmapped_accesses = true
└── gpex_cfg（GPEXConfig）

地址/窗口
├── ECAM 窗口：ecam_alias 从 ECAM region 0 起，size 0x08000000
├── MMIO 窗口：mmio_alias（mmio32/mmio64）
├── PIO 窗口：pio_alias（基址 0x18004000，size 0xC000，源偏移 0x4000）
└── PCIe 配置地址公式：ECAM + (bus << 20) + (dev << 15) + (fn << 12) + reg

INTx 路由
├── gpex_swizzle_map_irq_fn：pin = (PCI_SLOT(devfn) + pin) % bus->nirq
├── GPEX 4 条输出接到 PCH PIC 输入 16..19（GSI 80..83）
└── FDT interrupt-map：每个 (slot, pin) 映射到 PCH PIC hwirq = 16+((pin+slot)%4)，电平高触发

ACPI/FDT 描述
├── MCFG：base=0x2000_0000, segment=0, start_bus=0, end_bus=127（0x80-1）
├── DSDT PCI0：_HID="PNP0A08", _CID="PNP0A03", _SEG=0, _BBN=0, _UID=0,
│   _CRS：bus 0..127、PIO 0x18004000..0x1800FFFF、MMIO 0x40000000..0x7FFFFFFF
└── FDT：/pcie@20000000 compatible="pci-host-ecam-generic",
    device_type="pci", #address-cells=3, #size-cells=2, linux,pci-domain=0,
    bus-range=(0,127), reg=(0x20000000,0x08000000),
    ranges=(IOPORT 0x0..0x4000 → 0x18004000 size 0xC000,
            MMIO 0x40000000 → 0x40000000 size 1 GiB),
    msi-map=(0, pch_msi_phandle, 0, 0x10000),
    interrupt-map / interrupt-map-mask 指向 PCH PIC
```

### 6.2 PCI 配置空间与 MSI-X 数据结构（Linux include/uapi/linux/pci_regs.h + include/linux/msi.h）

```text
PCI Type 0 配置头（ECAM 4 KiB/功能；Linux pci_regs.h 偏移）
├── 0x00 u16 Vendor ID          # QEMU virtio: 0x1AF4
├── 0x02 u16 Device ID          # transitional 或 modern（0x1040+virtio_id）
├── 0x04 u16 Command
│   ├── bit0 IO, bit1 MEMORY, bit2 MASTER, bit6 PARITY, bit8 SERR,
│   │   bit9 FAST_BACK, bit10 INTX_DISABLE
├── 0x06 u16 Status
│   ├── bit4 CAP_LIST, bit3 INTERRUPT, bit8 PARITY, bit11 SIG_TARGET_ABORT,
│   │   bit12 REC_TARGET_ABORT, bit13 REC_MASTER_ABORT, bit14 SIG_SYSTEM_ERROR
├── 0x08 u32 Class/Revision（[7:0] rev, [15:8] prog IF, [23:16] subclass, [31:24] class）
├── 0x0C u8 Cache Line Size, 0x0D u8 Latency Timer
├── 0x0E u8 Header Type（bit7 multifunction）, 0x0F u8 BIST
├── 0x10..0x24 u32 BAR0..BAR5
│   ├── bit0 SPACE（0=memory,1=IO）
│   ├── bits2:1 MEM_TYPE（0=32-bit,2=64-bit）
│   ├── bit3 PREFETCH
│   └── bits31:4 地址（mask 0xFFFFFFF0；IO 为 0xFFFFFFFC）
├── 0x2C u16 Subsystem Vendor ID（0x1AF4）
├── 0x2E u16 Subsystem ID（virtio device id）
├── 0x30 u32 ROM BAR
├── 0x34 u8 Capability Pointer（首个扩展能力偏移）
├── 0x3C u8 Interrupt Line
├── 0x3D u8 Interrupt Pin（QEMU virtio 固定 = 1 / INTA）
└── PCIe 设备还有 0x100+ 扩展配置空间与 PCIe capability（cap ID 0x10）

Capability 链表
├── cap[0] id（0x05 MSI, 0x11 MSI-X, 0x09 Vendor, 0x10 PCIe）
├── cap[1] next ptr
└── MSI-X capability（PCI_CAP_ID_MSIX=0x11）
    ├── +2 u16 Message Control：
    │   ├── [10:0] QSIZE（table size - 1）
    │   ├── [14] MASKALL
    │   └── [15] ENABLE
    ├── +4 u32 Table Offset：BIR[2:0]=BAR，offset[31:3]
    └── +8 u32 PBA Offset：BIR[2:0]，offset[31:3]
MSI-X Table 条目（16 字节，位于 BIR 指定 BAR）
├── +0x0 u32 Message Address Low
├── +0x4 u32 Message Address High
├── +0x8 u32 Message Data
└── +0xC u32 Vector Control：bit0 MASK；bits31:16 Steering Tag
PBA：每个向量 1 bit pending

MSI 消息（include/linux/msi.h: struct msi_msg）
├── arch_msi_msg_addr_lo { u32 address_lo; }
├── arch_msi_msg_addr_hi { u32 address_hi; }
└── arch_msi_msg_data    { u32 data; }
（LoongArch pch-msi：address=0x2FF00000, data=hwirq）

QEMU virtio MSI-X
├── msix_init_exclusive_bar(dev, nvectors, msix_bar_idx=1, NULL)
├── virtio-blk-pci：nvectors = num_queues + 1（L4 num_queues=1 → 2）
├── virtio-net-pci：nvectors = 2*max(queues,1) + 1(config) + 1(control) = 4
└── 若 MSI-X 不可用则回退 INTx（PCI_INTERRUPT_PIN=1）
```

### 6.3 virtio-pci 传输层（QEMU hw/virtio/virtio-pci.c + Linux include/uapi/linux/virtio_pci.h）

```text
PCI 身份（QEMU virtio-pci.c / hw/pci/pci.h）
├── Vendor ID = PCI_VENDOR_ID_REDHAT_QUMRANET = 0x1AF4
├── Libvirt/virtio IDs：
│   ├── VIRTIO_ID_NET=1, VIRTIO_ID_BLOCK=2
│   ├── transitional NET=0x1000, BLOCK=0x1001（subsystem id = virtio_id）
│   └── modern device id = 0x1040 + virtio_id（NET=0x1041, BLOCK=0x1042）
├── class：BLOCK=0x0100（SCSI storage），NET=0x0200（Ethernet）
├── QEMU virtio-pci 默认同时提供 modern + legacy（transitional）：
│   ├── PCI device id = trans_devid（0x1001/0x1000），subsystem id = vdev_id
│   ├── PCI revision = 0（legacy）；modern-only 时 revision=1、device id=0x1040+id
│   └── PCI_INTERRUPT_PIN = 1

BAR 布局（virtio-pci.c: virtio_pci_realize）
├── BAR0  legacy I/O BAR（I/O 空间，大小 = VIRTIO_PCI_REGION_SIZE + device cfg）
│   ├── VIRTIO_PCI_REGION_SIZE = msix ? 24 : 20 字节
│   └── 寄存器（legacy IO）：
│       ├── 0x00 u32 HOST_FEATURES
│       ├── 0x04 u32 GUEST_FEATURES
│       ├── 0x08 u32 QUEUE_PFN（队列物理地址 >> 12）
│       ├── 0x0C u16 QUEUE_NUM
│       ├── 0x0E u16 QUEUE_SEL
│       ├── 0x10 u16 QUEUE_NOTIFY
│       ├── 0x12 u8  STATUS
│       ├── 0x13 u8  ISR（读并清）
│       ├── 0x14 u16 MSI_CONFIG_VECTOR
│       ├── 0x16 u16 MSI_QUEUE_VECTOR
│       └── 0x14/0x18 起 device-specific config
├── BAR1  MSI-X BAR（独占，含 MSI-X table + PBA）
├── BAR2  modern I/O notify bar（默认关闭，除非 modern-pio-notify）
└── BAR4+BAR5 modern 64-bit MMIO BAR（PREFETCH|MEM64），大小 pow2ceil(0x3000 + notify.size)
    ├── 0x0000..0x0FFF  VIRTIO_PCI_CAP_COMMON_CFG
    ├── 0x1000..0x1FFF  VIRTIO_PCI_CAP_ISR_CFG
    ├── 0x2000..0x2FFF  VIRTIO_PCI_CAP_DEVICE_CFG
    └── 0x3000..         VIRTIO_PCI_CAP_NOTIFY_CFG（每队列 notify_off_multiplier 步进）
        ├── queue_mem_mult 默认 4 字节（VIRTIO_PCI_FLAG_PAGE_PER_VQ 时 0x1000）
        └── notify size = queue_mem_mult * VIRTIO_QUEUE_MAX(1024) → 0x1000（默认）

PCI Vendor Capability（cfg_type 选择）
├── struct virtio_pci_cap（16 字节，位于 PCI 配置空间）：
│   ├── cap_vndr u8 = 0x09（PCI_CAP_ID_VNDR）
│   ├── cap_next u8, cap_len u8
│   ├── cfg_type u8（1=COMMON, 2=NOTIFY, 3=ISR, 4=DEVICE, 5=PCI_CFG, 8=SHARED_MEM, 9=VENDOR）
│   ├── bar u8, id u8, padding[2]
│   ├── offset u32（BAR 内偏移）
│   └── length u32
├── struct virtio_pci_notify_cap = cap + u32 notify_off_multiplier（+16）
├── struct virtio_pci_cfg_cap = cap + u8 pci_cfg_data[4]
└── Linux virtio_pci_modern_dev.c 通过 pci_find_capability(PCI_CAP_ID_VNDR) 遍历，
    读取 cfg_type/bar/offset/length；notify 读取 multiplier

virtio_pci_common_cfg（偏移/字段，LE）
├── 0x00 u32 device_feature_select
├── 0x04 u32 device_feature（只读）
├── 0x08 u32 guest_feature_select
├── 0x0C u32 guest_feature
├── 0x10 u16 msix_config
├── 0x12 u16 num_queues（只读）
├── 0x14 u8  device_status
├── 0x15 u8  config_generation（只读）
├── 0x16 u16 queue_select
├── 0x18 u16 queue_size
├── 0x1A u16 queue_msix_vector
├── 0x1C u16 queue_enable
├── 0x1E u16 queue_notify_off（只读）
├── 0x20 u32 queue_desc_lo
├── 0x24 u32 queue_desc_hi
├── 0x28 u32 queue_avail_lo
├── 0x2C u32 queue_avail_hi
├── 0x30 u32 queue_used_lo
├── 0x34 u32 queue_used_hi
├── 0x38 u16 queue_notify_data（modern+）
├── 0x3A u16 queue_reset
├── 0x3C u16 admin_queue_index
└── 0x3E u16 admin_queue_num

ISR 寄存器（BAR offset 0x1000）
├── bit0 = queue interrupt
├── bit1 = config change（VIRTIO_PCI_ISR_CONFIG）
└── 读后清零

Device Status 位（virtio_config.h）
├── bit0 ACKNOWLEDGE, bit1 DRIVER, bit2 DRIVER_OK, bit3 FEATURES_OK,
├── bit6 NEEDS_RESET, bit7 FAILED
└── 特征位：VIRTIO_F_VERSION_1=32（modern 强制）

QEMU VirtIOPCIProxy 状态（include/hw/virtio/virtio-pci.h）
├── PCI 设备、BAR/MemoryRegion
├── common/isr/device/notify/notify_pio 区域与 offset/size/type
├── flags、disable_modern、disable_legacy
├── guest_features[]、dfselect/gfselect、nvectors
├── vqs[VIRTIO_QUEUE_MAX(1024)]（VirtIOPCIQueue：num/enabled/reset/desc[2]/avail[2]/used[2]）
└── bus、config_cap、ioeventfd
```

### 6.4 virtqueue（分裂环）数据结构（Linux include/uapi/linux/virtio_ring.h + QEMU include/hw/virtio/virtio.h）

```text
描述符 struct vring_desc（16 字节，对齐 16）
├── +0  u64 addr（guest physical address）
├── +8  u32 len
├── +12 u16 flags：
│   ├── 0x1 NEXT（链式）
│   ├── 0x2 WRITE（device 写）
│   └── 0x4 INDIRECT（指向间接描述符表）
└── +14 u16 next（下一个描述符索引）

avail 环 struct vring_avail
├── +0 u16 flags（bit0 AVAIL_F_NO_INTERRUPT）
├── +2 u16 idx（driver 递增的可用索引）
└── +4 u16 ring[num]（描述符链头索引）
（event idx：ring[num] 之后为 u16 used_event）

used 环 struct vring_used
├── +0 u16 flags（bit0 USED_F_NO_NOTIFY）
├── +2 u16 idx（device 递增的已用索引）
└── +4 struct vring_used_elem ring[num]：
    ├── u32 id（链头描述符索引）
    └── u32 len（写入长度）
（event idx：ring[num] 之后为 u16 avail_event）

内存布局（struct vring，对齐 align，通常 4096）
├── desc[num]：num × 16 字节
├── avail：2 + 2 + 2*num + 2 字节（+ 可选 used_event）
├── padding 到 align 边界
└── used：2 + 2 + 8*num + 2 字节（+ 可选 avail_event）
vring_size(num, align) = ROUND_UP(16*num + 2*(3+num), align) + 2*3 + 8*num
队列大小：power of 2，最大 VIRTQUEUE_MAX_SIZE=1024；默认 256
字节序：guest 内存中 little-endian（LE）

QEMU VirtQueue 运行时状态（hw/virtio/virtio.h）
├── vdev, queue_index, num, align, desc, avail, used, shadow_avail_idx,
│   last_avail_idx, usage, inuse 计数, vector, handler, notify…
└── L4：
    ├── virtio-blk queue0：size=256（QEMU queue-size 默认 256）
    └── virtio-net queue0=RX, queue1=TX（默认 256）, queue2=control（若 CTRL_VQ）
```

### 6.5 virtio-blk 设备（QEMU hw/block/virtio-blk.c + Linux include/uapi/linux/virtio_blk.h）

```text
设备配置 struct virtio_blk_config（device cfg 区域，LE）
├── +0x00 u64 capacity             (512 字节扇区数；L4 = 0x821800 = 8,525,824)
├── +0x08 u32 size_max             (0)
├── +0x0C u32 seg_max              (QEMU: seg_max_adjust ? queue_size-2 : 126；
│                                   默认 queue_size=256 → 254)
├── +0x10 struct geometry { u16 cylinders; u8 heads; u8 sectors; }  (0x10..0x13)
├── +0x14 u32 blk_size             (logical block size = 512)
├── +0x18 u8 physical_block_exp
├── +0x19 u8 alignment_offset
├── +0x1A u16 min_io_size
├── +0x1C u32 opt_io_size
├── +0x20 u8 wce, +0x21 u8 unused
├── +0x22 u16 num_queues           (L4 默认 = 1，smp=1)
├── +0x24 u32 max_discard_sectors
├── +0x28 u32 max_discard_seg
├── +0x2C u32 discard_sector_alignment
├── +0x30 u32 max_write_zeroes_sectors
├── +0x34 u32 max_write_zeroes_seg
└── 后续 zoned 字段（L4 未启用）
特征位
├── bit1 SIZE_MAX, bit2 SEG_MAX, bit4 GEOMETRY, bit5 RO, bit6 BLK_SIZE,
├── bit9 FLUSH, bit10 TOPOLOGY, bit11 CONFIG_WCE, bit12 MQ,
├── bit13 DISCARD, bit14 WRITE_ZEROES, bit16 SECURE_ERASE, bit17 ZONED
本场景：QEMU 提供 SEG_MAX/GEOMETRY/TOPOLOGY/BLK_SIZE/WCE（+CONFIG_WCE 等），
  capacity=8,525,824，blk_size=512，num_queues=1

请求格式（每个请求由 3 段 descriptor chain 组成）
├── outhdr struct virtio_blk_outhdr（16 字节）
│   ├── u32 type：0=IN(读), 1=OUT(写), 4=FLUSH, 8=GET_ID,
│   │   11=DISCARD, 13=WRITE_ZEROES, 14=SECURE_ERASE, ...
│   ├── u32 ioprio
│   └── u64 sector（512 字节扇区偏移）
├── data 段（读写缓冲；或多个段）
└── status 字节（device 写回最后 1 字节）：
    ├── 0 = VIRTIO_BLK_S_OK
    ├── 1 = VIRTIO_BLK_S_IOERR
    └── 2 = VIRTIO_BLK_S_UNSUPP
QEMU 状态（VirtIOBlock / VirtIOBlkConf）
├── conf：num_queues, queue_size, seg_max_adjust, logical_block_size,
│   request_merging, discard, write_zeroes, ...
└── VirtIOBlockReq：elem, out_hdr, in_hdr, qiov, sector, ...
L4 使用：UEFI 读取 GPT/FAT/内核、Linux 挂载 ext4 根（/dev/vda2）
```

### 6.6 virtio-net 设备（QEMU hw/net/virtio-net.c + Linux include/uapi/linux/virtio_net.h）

```text
配置 struct virtio_net_config（device cfg，LE）
├── +0x00 u8 mac[6]          (VIRTIO_NET_F_MAC)
├── +0x06 u16 status         (VIRTIO_NET_F_STATUS): bit0 LINK_UP, bit1 ANNOUNCE
├── +0x08 u16 max_virtqueue_pairs（MQ；L4=1）
├── +0x0A u16 mtu            (MTU advice；默认 0 → 驱动取 1500)
├── +0x0C u32 speed
├── +0x10 u8 duplex
├── +0x11 u8 rss_max_key_size
├── +0x12 u16 rss_max_indirection_table_length
├── +0x14 u32 supported_hash_types
└── 总计 24 字节（QEMU PACKED）
特征位（QEMU 默认）：CSUM, GUEST_CSUM, HOST_TSO4/6, HOST_ECN,
  MRG_RXBUF, STATUS, CTRL_VQ, CTRL_RX, CTRL_VLAN, CTRL_RX_EXTRA,
  CTRL_MAC_ADDR, CTRL_GUEST_OFFLOADS, MAC 等

队列（L4 最大 1 对 + 控制队列）
├── queue0：RX（2*0，size 256）
├── queue1：TX（2*0+1，size 256）
└── queue2：control（若 VIRTIO_NET_F_CTRL_VQ，size 64? 由 QEMU 配置）
    └── QEMU 默认 CTRL_VQ 使能

每包头部 struct virtio_net_hdr_v1（12 字节 + merge 4 字节 = 16 字节布局）
├── +0 u8 flags（NEEDS_CSUM=1, DATA_VALID=2, RSC_INFO=4, UDP_TUNNEL_CSUM=8）
├── +1 u8 gso_type（NONE=0, TCPV4=1, UDP=3, TCPV6=4, UDP_L4=5, ECN=0x80...）
├── +2 u16 hdr_len
├── +4 u16 gso_size
├── +6 u16 csum_start / start
├── +8 u16 csum_offset / offset
└── +10 u16 num_buffers（MRG_RXBUF）
（L4 未启用 hash/RSS 时使用此布局）

控制命令结构
├── struct virtio_net_ctrl_hdr { u8 class; u8 cmd; }（2 字节）
├── struct virtio_net_ctrl_mac { u32 entries; u8 macs[][6]; }
├── struct virtio_net_ctrl_mq { u16 virtqueue_pairs; }
├── ack 字节：VIRTIO_NET_OK=0 / VIRTIO_NET_ERR=1
└── class：0=RX mode, 1=MAC, 2=VLAN, 3=ANNOUNCE, 4=MQ, 5=GUEST_OFFLOADS,
    6=NOTF_COAL, 8=STATS

QEMU 状态（VirtIONet）
├── max_queue_pairs=1（默认 peers.queues=1），curr_queue_pairs=1
├── max_ncs、vqs[max_queue_pairs]（rx_vq/tx_vq/nc）
├── net_conf：mtu, tx_queue_size=256, rx_queue_size=256, speed, duplex
├── mac[6]、status、host_features/guest_features
└── MSI-X vectors = 2*1 + 1 + 1 = 4

L4 使用：内核 virtio_net 驱动 → eth0（systemd-networkd 10-eth0.network
  静态 10.0.2.15/24，QEMU user net 网关 10.0.2.2 / DNS 10.0.2.3）
```

## 7. 引导协议与固件表结构

### 7.1 LoongArch Image / PE-COFF 结构（arch/loongarch/kernel/head.S + efi-header.S + include/linux/pe.h）

```text
vmlinux-7.1.8.efi 文件头实际值（通过读取二进制核对）
├── 0x0000 .word IMAGE_DOS_SIGNATURE = 0x5A4D ("MZ")
├── 0x0008 .dword _kernel_entry = 0x0000_0000_0190_1000（物理入口）
├── 0x0010 .dword _kernel_asize = 0x0000_0000_0314_0000（_end - _text，含 .bss）
├── 0x0018 .quad  PHYS_LINK_KADDR = 0x0000_0000_0020_0000（加载偏移 2 MiB）
├── 0x0038 .long  LINUX_PE_MAGIC = 0x818223CD
├── 0x003C .long  pe_header - _head = 0x0000_0040（PE 头在文件 0x40）
└── pe_header（0x40）：__EFI_PE_HEADER

PE32+ 头（file 0x40，Linux struct pe_hdr / pe32plus_opt_hdr）
├── pe_hdr（20 字节）
│   ├── magic u32 = 0x00004550 ("PE\0\0")
│   ├── machine u16 = 0x6264（IMAGE_FILE_MACHINE_LOONGARCH64）
│   ├── sections u16 = 2
│   ├── timestamp u32 = 0
│   ├── symbol_table u32 = 0, symbols u32 = 0
│   ├── opt_hdr_size u16 = 160（0xA0）
│   └── flags u16 = 0x0206（EXECUTABLE_IMAGE | LINE_NUMS_STRIPPED | DEBUG_STRIPPED）
├── pe32plus_opt_hdr（在 PE 头 +24）
│   ├── magic u16 = 0x020B（PE32+）
│   ├── ld_major=2, ld_minor=0x14
│   ├── text_size u32, data_size u32, bss_size u32
│   ├── entry_point u32 = 0x0176AE74（RVA = __efistub_efi_pe_entry - _head）
│   ├── code_base u32 = 0x00010000
│   ├── image_base u64 = 0
│   ├── section_align u32 = 0x10000（PECOFF_SEGMENT_ALIGN）
│   ├── file_align u32 = 0x200（PECOFF_FILE_ALIGN）
│   ├── os_version/image_version = (0,0)/(LINUX_EFISTUB_MAJOR/MINOR)
│   ├── image_size u32 = 0x03140000（_end - _head）
│   ├── header_size u32 = 0x10000（.Lefi_header_end - _head，对齐）
│   ├── checksum u32 = 0
│   ├── subsystem u16 = 10（IMAGE_SUBSYSTEM_EFI_APPLICATION）
│   ├── dll_flags u16 = 0
│   ├── stack/heap sizes = 0
│   ├── loader_flags u32 = 0
│   └── data_dirs u32 = 6（6 个 data directory 项：导出/导入/资源/异常/证书/重定位，均置 0）
├── 段表（每个 40 字节）
│   ├── .text：virtual_size=0x01770000, virtual_address=0x10000,
│   │   raw_size=0x01770000, raw_ptr=0x10000, flags=0x60000020
│   │   （CNT_CODE|MEM_EXECUTE|MEM_READ）
│   └── .data：后续段（初始化数据，含 bss 虚拟扩展；file_align=0x200）
└── 运行期（EDK2 日志）：LoadImage @0x06A10000 EntryPoint=0x0817AE74
    （0x6A10000 + 0x176AE74 = 0x817AE74），SizeOfImage=0x3140000
```

### 7.2 EFI 数据结构与 EFI stub（include/linux/efi.h + drivers/firmware/efi/libstub/）

```text
EFI 公共头 typedef efi_table_hdr_t（24 字节）
├── u64 signature（EFI_SYSTEM_TABLE_SIGNATURE = 0x5453595320494249 "IBI SYST"）
├── u32 revision
├── u32 headersize
├── u32 crc32
└── u32 reserved

EFI System Table（64 位布局 efi_system_table_t / efi_system_table_64_t）
├── hdr（efi_table_hdr_t）
├── u64 fw_vendor（UCS-2 厂商串物理地址）
├── u32 fw_revision
├── u64 con_in_handle, con_in, con_out_handle, con_out
├── u64 stderr_handle, stderr
├── efi_runtime_services_t *runtime
├── efi_boot_services_t *boottime
├── u64 nr_tables
└── efi_configuration_table_t *tables（{efi_guid_t guid; void *table;}[]）

EFI 配置表 GUID（Linux efi.h / QEMU boot.h 一致）
├── ACPI_20_TABLE_GUID         8868e871-e4f1-11d3-bc22-0080c73c8881（RSDP）
├── SMBIOS3_TABLE_GUID         f2fd1544-9794-4a2c-992e-e5bbcfe020e394
├── DEVICE_TREE_GUID           b1b621d5-f19c-41a5-830b-d9152c69aae0（FDT）
├── LINUX_EFI_BOOT_MEMMAP_GUID 800f683f-d08b-423a-a293-965c3c6fe2b4
├── LINUX_EFI_INITRD_MEDIA_GUID 5568e427-68fc-4f3d-ac74-ca555231cc68
└── LOADED_IMAGE_PROTOCOL_GUID 5b1b31a1-9562-11d2-8e3f-00a0c969723b

EFI Loaded Image Protocol（efi_loaded_image_t，stub 使用关键字段）
├── u32 revision
├── efi_handle_t parent_handle
├── efi_system_table_t *system_table
├── efi_handle_t device_handle
├── void *file_path
├── void *reserved
├── u32 load_options_size
├── void *load_options        # GRUB 传入 cmdline（ASCII/UTF-16 由 stub 处理）
├── void *image_base          # 本镜像加载基址
├── u64 image_size
├── u32 image_code_type, image_data_type
└── efi_status_t (*unload)(efi_handle_t)

EFI Memory Descriptor（efi_memory_desc_t，40 字节）
├── u32 type（0..15；EFI_LOADER_CODE/DATA、EFI_RUNTIME_SERVICES_*、EFI_MEMORY_MAPPED_IO 等）
├── u32 pad
├── u64 phys_addr
├── u64 virt_addr
├── u64 num_pages（每页 4 KiB，EFI_PAGE_SIZE=4096）
└── u64 attribute（UC/WC/WT/WB/UCE/WP/RP/XP/NV/RUNTIME 等位）
EFI Memory Map（stub 与内核交换）
├── struct efi_boot_memmap { map_size, desc_size, desc_ver, map_key, buff_size, map[] }
└── struct linux_efi_memreserve { int size; atomic_t count; phys_addr_t next;
                                  struct { phys_addr_t base; phys_addr_t size; } entry[]; }

LoongArch EFI stub（loongarch.c / loongarch-stub.c）
├── kernel_asize / kernel_fsize / kernel_entry（由 head.S 导出，image-vars.h 建立
│   __efistub_* 别名）
├── handle_kernel_image(kernel_addr=image->image_base)
│   └── efi_relocate_kernel(kernel_addr, kernel_fsize, kernel_asize,
│         EFI_KIMG_PREFERRED_ADDRESS=efi_get_kimg_kaslr_address(),
│         efi_get_kimg_min_align()=2 MiB, min_addr=0)
│       ├── preferred = PHYSADDR(VMLINUX_LOAD_ADDRESS) + random_offset
│       │   └── random_offset = (efi_get_random_bytes + random_get_entropy)
│       │       mask (CONFIG_RANDOMIZE_BASE_MAX_OFFSET-1=0x00FFFFFF)，64K 对齐
│       ├── allocate_pages(EFI_ALLOCATE_ADDRESS, EFI_LOADER_DATA, nr_pages)
│       │   失败则 efi_low_alloc_above(alloc_size, 2 MiB, min_addr=0)
│       └── memcpy(kernel_fsize) + efi_cache_sync_image() → "ibar 0"
├── efi_boot_kernel()（loongarch.c）
│   ├── efi_alloc_virtmap()；efi_exit_boot_services(exit_boot_func)
│   │   └── exit_boot_func → efi_get_virtmap(runtime_map)
│   ├── efi_rt_call(set_virtual_address_map, ...)
│   ├── csr_write(CSR_DMW0..3_INIT, LOONGARCH_CSR_DMWIN0..3)
│   ├── real_kernel_entry = kernel_entry_address(kernel_addr, image)
│   │   = (unsigned long)&kernel_entry - image->image_base + kernel_addr
│   └── real_kernel_entry(true, cmdline_ptr, efi_system_table)
│       └── 进入 kernel_entry：a0=1(efi), a1=cmdline, a2=EFI system table
└── 失败路径/状态码：EFI_SUCCESS=0, EFI_LOAD_ERROR=1|MSB, EFI_INVALID_PARAMETER=2|MSB,
    EFI_UNSUPPORTED=3|MSB
```

### 7.3 LoongArch 内核启动参数与重定位结构（head.S / relocate.c / setup.c）

```text
kernel_entry 参数（由 EFI stub 传入，head.S 保存到 fw_arg0/1/2）
├── a0（fw_arg0）：efi 标志（true=1）
├── a1（fw_arg1）：cmdline 物理地址（"root=/dev/vda2 rw console=ttyS0 ..."）
└── a2（fw_arg2）：EFI system table 物理地址

内核全局启动结构
├── fw_arg0, fw_arg1, fw_arg2（arch/loongarch/kernel/setup.c）
├── efi_system_table（u64）
├── boot_command_line（由 relocate_kernel / bootcmdline_init 填充）
├── b_info（struct loongson_board_info）：
│   ├── int bios_size
│   ├── const char *bios_vendor
│   ├── const char *bios_version
│   ├── const char *bios_release_date
│   ├── const char *board_name
│   └── const char *board_vendor
└── loongson_sysconf（struct loongson_system_configuration）：
    ├── nr_cpus, nr_nodes, boot_cpu_id, cores_per_node, cores_per_package
    ├── cores_io_master[NR_WORDS], suspend_addr, cpuname

relocate_kernel 重定位结构（relocate.c）
├── 全局 reloc_offset = _text - VMLINUX_LOAD_ADDRESS
├── struct rela_la_abs { long pc; long symvalue; }（arch/loongarch/include/asm/setup.h）
│   └── __la_abs_begin .. __la_abs_end 区间，relocate_absolute() 逐项重定位
├── ELF64_Rela __rela_dyn_begin..__rela_dyn_end（R_LARCH_RELATIVE 类型）
├── RELR 表 __relr_dyn_begin..__relr_dyn_end（CONFIG_RELR 开启时）
├── determine_relocation_address():
│   ├── kaslr_offset() = &_text - VMLINUX_LOAD_ADDRESS
│   ├── kaslr_disabled() 检查 nokaslr / kexec_file / kaslr_offset()
│   ├── get_random_boot()：rotate_xor(hash, linux_banner) + random_get_entropy()
│   └── random_offset = (get_random_boot() << 16) & (0x01000000-1);
│       若 < kernel_length 则 += ALIGN(kernel_length, 0xffff)
├── relocation_addr_valid(): 16 字节对齐（0xffff 掩码检查）、不与原内核/initrd 重叠
└── head.S 返回后按 random_offset 跳转到最终内核地址；DMW 初始化在进入 C 前完成
```

### 7.4 GRUB 2.14 standalone（loongarch64-efi）配置接口

```text
GRUB 产物
├── grub-mkstandalone -O loongarch64-efi -d build/targets/loongarch64/host/grub-efi/lib/grub/loongarch64-efi
│   --modules="part_gpt part_msdos fat ext2 normal linux boot search search_fs_file
│              search_fs_uuid search_label echo serial terminal test configfile"
│   --locales="" --fonts="" --themes=""
│   -o BOOTLOONGARCH64.EFI "boot/grub/grub.cfg=$GRUB_CFG"
├── ESP 启动文件：/EFI/BOOT/BOOTLOONGARCH64.EFI（+ 兼容别名 BOOTLOONG64.EFI）
├── 大小 6,045,696 B；sha256 18541eab...
└── 内嵌 grub.cfg：
    ├── set timeout=0 / set default=0
    ├── echo GRUB_START
    ├── search --no-floppy --file --set=root /boot/vmlinux-7.1.8.efi
    ├── echo GRUB_ROOT=$root            # hd0,gpt2
    ├── linux /boot/vmlinux-7.1.8.efi root=/dev/vda2 rw console=ttyS0
    │   loglevel=2 panic=-1 init=/sbin/init
    ├── echo GRUB_LINUX_OK
    └── boot

GRUB 与 UEFI/Linux 的接口
├── 使用 UEFI LoadImage/StartImage 加载 PE32+ 镜像 vmlinux-7.1.8.efi
├── 通过 LoadedImage.load_options 传递命令行；GRUB 自动前置 BOOT_IMAGE=/boot/...
├── UEFI 日志：LoadImage 到 0x06A10000，EntryPoint=0x0817AE74，SizeOfImage 0x3140000
└── GRUB 自身不解析 ext4 以外结构；读取 /boot/vmlinux-7.1.8.efi 时依赖 GRUB ext2 模块
```

### 7.5 FDT 数据结构与 QEMU virt 设备树

```text
FDT 头 struct fdt_header（libfdt/fdt.h；大端 32/64 位）
├── magic u32 = 0xd00dfeed
├── totalsize u32
├── off_dt_struct u32
├── off_dt_strings u32
├── off_mem_rsvmap u32
├── version u32（17）
├── last_comp_version u32（16）
├── boot_cpuid_phys u32（v2+，=0）
├── size_dt_strings u32（v3+）
└── size_dt_struct u32（v17+）
FDT 其他结构
├── struct fdt_reserve_entry { u64 address; u64 size; }
├── struct fdt_node_header { u32 tag; char name[]; }
└── struct fdt_property { u32 tag; u32 len; u32 nameoff; char data[]; }
tag 常量：FDT_BEGIN_NODE=1, FDT_END_NODE=2, FDT_PROP=3, FDT_NOP=4, FDT_END=9

QEMU virt L4 FDT 树（virt-fdt-build.c；写入 FDT_BASE=0x100000）
├── / compatible="linux,dummy-loongson3"
│   ├── #address-cells=2, #size-cells=2
│   ├── /chosen
│   │   ├── rng-seed = 32 字节随机种子
│   │   └── stdout-path = "/serial@1fe001e0"
│   ├── /cpus
│   │   ├── #address-cells=1, #size-cells=0
│   │   ├── /cpus/cpu@0：device_type="cpu", compatible="loongarch,Loongson-3A5000",
│   │   │   reg=0, phandle=...
│   │   └── /cpus/cpu-map/socket0/core0：cpu=phandle
│   ├── /memory@0：device_type="memory", reg=<0x0 0x0 0x10000000>
│   ├── /memory@80000000：device_type="memory", reg=<0x0 0x80000000 0x0 0x10000000>
│   ├── /fw_cfg@1e020000：compatible="qemu,fw-cfg-mmio", reg=(0x1e020000,0x18),
│   │   dma-coherent
│   ├── /flash@1c000000：compatible="cfi-flash",
│   │   reg=(0x1c000000,16M, 0x1d000000,16M), bank-width=4
│   ├── /cpuic：compatible="loongson,cpu-interrupt-controller",
│   │   interrupt-controller, #interrupt-cells=1
│   ├── /eiointc@1400：compatible="loongson,ls2k2000-eiointc",
│   │   reg=(0x1400,0x800), #interrupt-cells=1, interrupt-parent=/cpuic, interrupts=3
│   ├── /platic@10000000：compatible="loongson,pch-pic-1.0",
│   │   reg=(0x10000000,0x400), #interrupt-cells=2,
│   │   interrupt-parent=/eiointc, loongson,pic-base-vec=0
│   ├── /msi@2ff00000：compatible="loongson,pch-msi-1.0",
│   │   reg=(0x2ff00000,0x8), interrupt-parent=/eiointc,
│   │   loongson,msi-base-vec=32, loongson,msi-num-vecs=224
│   ├── /pcie@20000000：compatible="pci-host-ecam-generic", device_type="pci",
│   │   #address-cells=3, #size-cells=2, linux,pci-domain=0, bus-range=(0,127),
│   │   reg=(0x20000000,0x08000000), ranges=(IO/MMIO), msi-map=(0,pch_msi,0,0x10000),
│   │   interrupt-map / interrupt-map-mask → /platic
│   ├── /serial@1fe001e0..@1fe004e0（4 个）：compatible="ns16550a",
│   │   reg=(base,0x100), clock-frequency=100000000,
│   │   interrupts=(hwirq,4), interrupt-parent=/platic
│   ├── /rtc@100d0100：compatible="loongson,ls7a-rtc",
│   │   reg=(0x100d0100,0x100), interrupts=(6,4), interrupt-parent=/platic
│   ├── /ged@100e001c：compatible="syscon", reg=(3), reg-io-width=1
│   ├── /reboot：compatible="syscon-reboot", regmap=ged, offset=2, value=0x42
│   └── /poweroff：compatible="syscon-poweroff", regmap=ged, offset=0, value=0x34
└── EDK2 FdtClientDxe 日志：InitializeFdtClientDxe: DTB @ 0xFEFE000
```

### 7.6 ACPI 表结构（QEMU hw/loongarch/virt-acpi-build.c + QEMU hw/acpi/aml-build.c + Linux include/acpi/）

```text
QEMU 通过 fw_cfg 文件提供 ACPI blob（BIOSLinker 修补指针/校验和）
├── etc/acpi/tables   # 表集合（FACS, DSDT, FADT, MADT, PPTT, SRAT, SPCR, MCFG, XSDT）
├── etc/acpi/rsdp     # RSDP（revision 2，16 字节对齐，FSEG 分配）
└── etc/table-loader  # BIOS linker 命令（alloc / add_pointer / add_checksum）

RSDP（struct acpi_table_rsdp，36 字节，ACPI 2.0+）
├── +0x00 char signature[8] = "RSD PTR "
├── +0x08 u8 checksum
├── +0x09 char oem_id[6]
├── +0x0F u8 revision = 2
├── +0x10 u32 rsdt_physical_address（ACPI 1.0 兼容，可为 0）
├── +0x14 u32 length = 36
├── +0x18 u64 xsdt_physical_address
├── +0x20 u8 extended_checksum
└── +0x21 u8 reserved[3]

ACPI 表头 struct acpi_table_header（36 字节）
├── +0x00 signature[4]
├── +0x04 length u32
├── +0x08 revision u8
├── +0x09 checksum u8
├── +0x0A oem_id[6]
├── +0x10 oem_table_id[8]
├── +0x18 oem_revision u32
├── +0x1C asl_compiler_id[4]
└── +0x20 asl_compiler_revision u32

XSDT（struct acpi_table_xsdt）
├── acpi_table_header
└── u64 table_offset_entry[n]（各表 64 位物理地址）

FACS（struct acpi_table_facs，64 字节）
├── signature[4]="FACS", length=64, hardware_signature, firmware_waking_vector,
│   global_lock, flags, xfirmware_waking_vector, version, reserved[3],
│   ospm_flags, reserved1[24]

FADT（struct acpi_table_fadt；本机 ACPI 5.0 硬件精简）
├── header（sig "FACP"，rev 5）
├── facs（FACS 物理地址）、dsdt（DSDT 物理地址）
├── flags = (1<<ACPI_FADT_F_HW_REDUCED_ACPI(20)) | (1<<ACPI_FADT_F_RESET_REG_SUP(10))
│   = 0x0010_0400
├── reset_register GAS：space_id=SystemMemory(0), bit_width=8,
│   address = 0x100E_001E, reset_value=0x42
├── sleep_control GAS：space_id=SystemMemory, bit_width=8, address=0x100E_001C
├── sleep_status GAS：space_id=SystemMemory, bit_width=8, address=0x100E_001D
├── Xfacs/Xdsdt（64 位地址由 BIOS linker 填充）
├── sci_interrupt = VIRT_SCI_IRQ = 71（GED）
└── 其他 PM 寄存器字段为 0（HW_REDUCED_ACPI）

MADT（struct acpi_table_madt；本机 rev 1）
├── header（sig "APIC"）
├── address = 0，flags = 1（PCAT_COMPAT）
└── subtable 链（struct acpi_subtable_header { u8 type; u8 length; }）
    ├── Type 17 Core PIC（struct acpi_madt_core_pic，15 字节）
    │   ├── version=1, processor_id=i, core_id=arch_id, flags=1(enabled)
    │   └── 本机 1 个 CPU：processor_id=0, core_id=0, flags=1
    ├── Type 20 EIO PIC（struct acpi_madt_eio_pic，13 字节）
    │   ├── version=1, cascade=3, node=0, node_map=0xffff
    │   └── 对应 ExtIOI（0x1400）
    ├── Type 21 MSI PIC（struct acpi_madt_msi_pic，19 字节）
    │   ├── version=1, msg_address=0x2FF00000, start=0x40(64), count=0xC0(192)
    │   └── 对应 PCH-MSI doorbell
    └── Type 22 Bio PIC（struct acpi_madt_bio_pic，17 字节）
        ├── version=1, address=0x10000000, size=0x1000,
        ├── id=0, gsi_base=0x40(64)
        └── 对应 PCH-PIC（32 输入，gsi 64..95）

SPCR（struct acpi_table_spcr；本机 rev 2）
├── header（sig "SPCR"）
├── interface_type = 0（16550）
├── serial_port GAS：space_id=SystemMemory(0), bit_width=32, addr=0x1FE001E0
├── interrupt_type=0（非 PCI），pc_interrupt=0，interrupt=VIRT_UART_IRQ=66
├── baud_rate=7（115200），parity=0，stop_bits=1，flow_control=0
├── terminal_type=3（ANSI），language=0
├── pci_device_id=0xFFFF，pci_vendor_id=0xFFFF
└── rev 2 无 uart_clk_freq/precise_baudrate 字段（后 4 字节 reserved=0）

MCFG（struct acpi_table_mcfg + struct acpi_mcfg_allocation）
├── header（sig "MCFG"，rev 1）
├── reserved[8]=0
└── allocation：
    ├── address = 0x2000_0000（ECAM）
    ├── pci_segment = 0
    ├── start_bus_number = 0
    ├── end_bus_number = PCIE_MMCFG_BUS(0x08000000-1) = 127
    └── reserved u32=0

PPTT（Processor Properties Topology Table，rev 2）
├── header（sig "PPTT"）
├── struct acpi_pptt_processor { header; reserved u16; flags u32; parent u32;
│   acpi_processor_id u32; number_of_priv_resources u32; }
└── struct acpi_pptt_cache { header; reserved u16; flags u32; next_level_of_cache u32;
    size u32; number_of_sets u32; associativity u8; attributes u8; line_size u16; }
    用于 CPU 拓扑/缓存层次

SRAT（System Resource Affinity Table）
├── header（sig "SRAT"），table_revision=1，reserved=0
├── struct acpi_srat_cpu_affinity { header; proximity_domain_lo u8; apic_id u8;
│   flags u32; local_sapic_eid u8; proximity_domain_hi[3]; clock_domain u32; }
└── struct acpi_srat_mem_affinity { header; proximity_domain u32; reserved u16;
    base_address u64; length u64; reserved1 u32; flags u32; reserved2 u64; }

DSDT（sig "DSDT"，rev 1，AML 字节码）
├── \_SB.COM0..COM3（PNP0501）：4 个 16550 UART
├── \_SB.PCI0（PNP0A08 / PNP0A03）：GPEX PCIe root bridge
│   └── _SEG=0, _BBN=0, _UID=0, _CRS（bus 0..127, PIO, MMIO, ECAM via MCFG）
├── \_SB.GED（ACPI0013，_UID "GED"）：
│   ├── _CRS：中断 GSI 71（边沿高有效）
│   ├── 操作区 EREG（GED event selector @0x100E0000，4 字节）
│   └── _EVT 方法：按位事件分发
├── \_SB.FLS0 / FLS1（LNRO0015）：pflash0/pflash1 内存区（RW）
├── Power Button 设备
└── \_S5 = {0x05, 0, 0, 0}
```

### 7.7 SMBIOS 数据结构（日志与 Linux DMI）

```text
QEMU virt 生成（virt.c: virt_build_smbios / hw/smbios/smbios.c）
├── SMBIOS 入口点（32-bit/64-bit anchor，经 fw_cfg 传 EDK2）
├── 类型 0  BIOS Information（FirmwareVendor="EDK II",
│   FirmwareVersionString="edk2-stable202408-prebuilt.qemu.org",
│   FirmwareReleaseDateString="08/13/2024"）
├── 类型 3  System Enclosure（QEMU）
├── 类型 4  Processor（CPU socket/type）
├── 类型 16 Physical Memory Array
├── 类型 17 Memory Device（512 MiB 等）
├── 类型 32 System Boot Information
└── 类型 0/3/4/16/17/32 同时写入 32-bit 与 64-bit 表
Linux 消费（arch/loongarch/kernel/setup.c: smbios_parse / find_tokens）
├── dmi_get_system_info(DMI_BIOS_VENDOR/BIOS_VERSION/BIOS_DATE/BOARD_VENDOR/BOARD_NAME)
├── struct loongson_board_info b_info 保存
└── struct dmi_header { u8 type; u8 length; u16 handle; }（DMI 遍历基础）
```

## 8. 块盘与文件系统数据结构

### 8.1 保护 MBR 与 GPT（block/partitions/efi.h + 实际镜像值）

```text
实际磁盘 lfs-loongarch64-disk.img（4,365,221,888 B = 8,525,824 sectors × 512）
├── LBA0：legacy_mbr（512 字节）
│   ├── boot_code[440]
│   ├── unique_mbr_signature u32
│   ├── unknown u16
│   ├── partition_record[4]（gpt_mbr_record，每个 16 字节）
│   │   └── [0]：os_type=0xEE（EFI_PMBR_OSTYPE_EFI_GPT）
│   ├── signature u16 = 0xAA55
├── LBA1：gpt_header（92 字节，__packed）
│   ├── +0x00 signature u64 = 0x5452415020494645 ("EFI PART")
│   ├── +0x08 revision u32 = 0x00010000
│   ├── +0x0C header_size u32 = 92
│   ├── +0x10 header_crc32 u32
│   ├── +0x14 reserved1 u32 = 0
│   ├── +0x18 my_lba u64 = 1
│   ├── +0x20 alternate_lba u64 = 8,525,823
│   ├── +0x28 first_usable_lba u64 = 2048
│   ├── +0x30 last_usable_lba u64 = 8,525,790
│   ├── +0x38 disk_guid = 11111111-2222-3333-4444-555555555555
│   ├── +0x48 partition_entry_lba u64 = 2
│   ├── +0x50 num_partition_entries u32 = 128
│   ├── +0x54 sizeof_partition_entry u32 = 128
│   └── +0x58 partition_entry_array_crc32 u32
├── LBA2..：128 × gpt_entry（128 字节，__packed）
│   ├── +0x00 partition_type_guid（efi_guid_t 16B）
│   ├── +0x10 unique_partition_guid（16B）
│   ├── +0x20 starting_lba u64
│   ├── +0x28 ending_lba u64
│   ├── +0x30 attributes（u64：required_to_function:1, reserved:47, type_specific:16）
│   └── +0x38 partition_name[36]（UTF-16LE）
├── 实际分区项：
│   ├── p1：type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B（EFI System）
│   │       uuid=22222222-3333-4444-5555-666666666666
│   │       LBA 2048..133119（64 MiB），name="EFI System"
│   └── p2：type=0FC63DAF-8483-4772-8E79-3D69D8477DE4（Linux filesystem）
│           uuid=33333333-4444-5555-6666-777777777777
│           LBA 133120..8521727（4 GiB），name="LFS root"
└── 备份 GPT 在最后 LBA 8,525,823（alternate_lba）
```

### 8.2 FAT32 ESP 结构（Linux include/uapi/linux/msdos_fs.h + 实际 BPB 值）

```text
FAT32 引导扇区 struct fat_boot_sector（512 字节；p1 起始 LBA 2048）
├── +0x00 jump[3] = EB 58 90
├── +0x03 system_id[8] = "mkfs.fat"
├── +0x0B sector_size u16 = 512
├── +0x0D sec_per_clus u8 = 1
├── +0x0E reserved u16 = 32
├── +0x10 fats u8 = 2
├── +0x11 dir_entries u16 = 0（FAT32）
├── +0x13 sectors u16 = 0
├── +0x15 media u8 = 0xF8
├── +0x16 fat_length u16 = 0
├── +0x18 secs_track u16
├── +0x1A heads u16
├── +0x1C hidden u32
├── +0x20 total_sect u32 = 131072（64 MiB）
└── FAT32 扩展 BPB（union fat32，从 +0x24 起）
    ├── fat32.length u32 = 1009（每 FAT 扇区数）
    ├── fat32.flags u16 = 0
    ├── fat32.version[2]
    ├── fat32.root_cluster u32 = 2
    ├── fat32.info_sector u16 = 1（FSInfo）
    ├── fat32.backup_boot u16 = 6
    ├── fat32.reserved2[6]
    ├── fat32.drive_number u8
    ├── fat32.state u8
    ├── fat32.signature u8
    ├── fat32.vol_id[4] = 0x6955B900
    ├── fat32.vol_label[11] = "LFSESP     "
    └── fat32.fs_type[8] = "FAT32   "
├── FSInfo struct fat_boot_fsinfo（扇区 +1）：
│   ├── signature1 u32 = 0x41615252
│   ├── reserved1[120]
│   ├── signature2 u32 = 0x61417272
│   ├── free_clusters u32
│   ├── next_cluster u32
│   └── reserved2[4]
├── 根目录：根簇 2；数据区起始扇区 = reserved(32) + fats*FAT_len(2*1009) = 2050
├── 目录项 struct msdos_dir_entry（32 字节）：
│   ├── name[11]（8.3 短名）
│   ├── attr u8（0x10 目录, 0x20 归档, 0x0F LFN）
│   ├── lcase u8, ctime_cs u8
│   ├── ctime u16, cdate u16, adate u16
│   ├── starthi u16（FAT32 簇号高 16 位）
│   ├── time u16, date u16, start u16（簇号低 16 位）
│   └── size u32
└── 长文件名 struct msdos_dir_slot（32 字节，LFN 槽，attr=0x0F）
    ├── id u8（序号；0x40 表示最后槽）
    ├── name0_4[10]（UTF-16LE 5 字符）
    ├── attr u8, reserved u8, alias_checksum u8
    ├── name5_10[12], start u16, name11_12[4]
ESP 内容：/EFI/BOOT/BOOTLOONGARCH64.EFI 与 /EFI/BOOT/BOOTLOONG64.EFI（同一 GRUB EFI）
```

### 8.3 ext4 根文件系统结构（fs/ext4/ext4.h + 实际镜像值）

```text
ext4 超级块 struct ext4_super_block（位于分区起始 +1024；1024 字节）
├── +0x000 s_inodes_count u32 = 262144
├── +0x004 s_blocks_count_lo u32 = 1048576
├── +0x008 s_r_blocks_count_lo u32 = 52428
├── +0x00C s_free_blocks_count_lo u32 = 834386
├── +0x010 s_free_inodes_count u32
├── +0x014 s_first_data_block u32 = 0
├── +0x018 s_log_block_size u32 = 2（block = 1024 << 2 = 4096）
├── +0x01C s_log_cluster_size u32
├── +0x020 s_blocks_per_group u32 = 32768
├── +0x024 s_clusters_per_group u32
├── +0x028 s_inodes_per_group u32 = 8192
├── +0x034 s_mnt_count u16, s_max_mnt_count u16
├── +0x038 s_magic u16 = 0xEF53
├── +0x03A s_state u16（clean=1）
├── +0x03C s_errors u16, +0x03E s_minor_rev_level u16
├── +0x04C s_rev_level u32 = 1（dynamic）
├── +0x054 s_first_ino u32 = 11
├── +0x058 s_inode_size u16 = 256
├── +0x05A s_block_group_nr u16 = 0
├── +0x05C s_feature_compat u32
├── +0x060 s_feature_incompat u32
├── +0x064 s_feature_ro_compat u32
├── +0x068 s_uuid[16] = 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10
├── +0x078 s_volume_name[16] = "loongarch64-lfs"
├── +0x088 s_last_mounted[64]
├── +0x0FE s_desc_size u16 = 64（64bit 特性）
├── +0x150 s_blocks_count_hi u32 = 0
└── +0x15C s_mmp_block u64 ...
实际特性（dumpe2fs）：has_journal, ext_attr, resize_inode, dir_index,
  orphan_file, filetype, extent, 64bit, flex_bg, metadata_csum_seed,
  sparse_super, large_file, huge_file, dir_nlink, extra_isize, metadata_csum
实际：Block size=4096, Inode size=256, Blocks=1,048,576, Inodes=262,144,
  UUID=5b1e7a3c..., label=loongarch64-lfs
（rootfs-disk.img 中 /boot/vmlinux-7.1.8.efi inode=10165，size=50,138,112）

块组描述符 struct ext4_group_desc（64 字节）
├── bg_block_bitmap_lo/hi（块位图块号）
├── bg_inode_bitmap_lo/hi（inode 位图块号）
├── bg_inode_table_lo/hi（inode 表起始块）
├── bg_free_blocks_count_lo/hi, bg_free_inodes_count_lo/hi
├── bg_used_dirs_count_lo/hi
├── bg_flags（INODE_UNINIT=1, BLOCK_UNINIT=2, INODE_ZEROED=4）
├── bg_exclude_bitmap_lo/hi
├── bg_block_bitmap_csum_lo/hi, bg_inode_bitmap_csum_lo/hi
├── bg_itable_unused_lo/hi, bg_checksum
└── bg_reserved

inode struct ext4_inode（256 字节）
├── i_mode u16, i_uid u16, i_size_lo u32
├── i_atime/i_ctime/i_mtime/i_dtime u32
├── i_gid u16, i_links_count u16, i_blocks_lo u32, i_flags u32
├── i_block[15] u32（EXT4_N_BLOCKS；extent 树根在此）
│   ├── 前 60 字节：ext4_extent_header + 4 个 extent/extent_idx
├── i_generation u32, i_file_acl_lo u32, i_size_high u32
├── osd2（i_uid_high/i_gid_high/i_checksum_lo 等）
├── i_extra_isize u16, i_checksum_hi u16
└── 扩展时间（ctime/mtime/atime extra）、crtime、version_hi、projid

目录项 struct ext4_dir_entry_2
├── inode u32, rec_len u16, name_len u8, file_type u8（1=reg,2=dir,7=symlink...）
└── name[name_len]（变长，4 字节对齐）
实际 inode 10165（/boot/vmlinux-7.1.8.efi）使用 extent 树：
  EXTENTS: (ETB0):193513, (0-16):187530-187546, ...

extent 树结构（fs/ext4/ext4_extents.h）
├── struct ext4_extent_header（12 字节）：
│   ├── eh_magic u16 = 0xF30A
│   ├── eh_entries u16, eh_max u16, eh_depth u16, eh_generation u32
├── struct ext4_extent（12 字节，叶）：
│   ├── ee_block u32（起始逻辑块）
│   ├── ee_len u16（块数）
│   ├── ee_start_hi u16, ee_start_lo u32（物理块）
├── struct ext4_extent_idx（12 字节，索引）：
│   ├── ei_block u32, ei_leaf_lo u32, ei_leaf_hi u16, ei_unused u16
└── struct ext4_extent_tail { __le32 et_checksum; }
```

## 9. Linux 启动时各设备编程/消费顺序（贯穿视图）

```text
1. QEMU 复位
   ├─ CPU PC = 0x1c000000，DMW/CSR 复位态
   ├─ pflash0 映射 EDK2 code，pflash1 映射 vars
   └─ virtio-blk/net、UART、RTC、中断控制器、GED、fw_cfg 全部实例化
2. EDK2
   ├─ 读 fw_cfg（data 0x1e020000 / ctl 0x1e020008 / DMA 0x1e020010）
   │   └─ 获取 RAM size/CPUs、etc/memmap、ACPI tables/RSDP/table-loader、SMBIOS
   ├─ 初始化 PCH PIC/ExtIOI/PCH MSI（ACPI MADT 描述或内部）
   ├─ PCI 枚举 GPEX ECAM 0x20000000
   │   ├─ virtio-blk-pci：初始化 virtqueue（desc/avail/used）读取 GPT/FAT/kernel
   │   └─ virtio-net-pci：驱动枚举（后续 Linux 使用）
   ├─ 读取 pflash0 FV，执行 DXE；Ftw/Variable 写 pflash1
   └─ 加载 ESP BOOTLOONGARCH64.EFI（GRUB）
3. GRUB
   ├─ ext4 读取 /boot/vmlinux-7.1.8.efi（inode extent 树）
   ├─ UEFI LoadImage（PE32+，machine 0x6264）
   └─ 传 cmdline via LoadOptions
4. EFI stub
   ├─ EFI memory map/config tables（FDT DEVICE_TREE_GUID、ACPI 2.0）
   ├─ KASLR 重定位（2 MiB 对齐，16 MiB 范围）
   ├─ ExitBootServices + SetVirtualAddressMap + DMW0..3 配置
   └─ 跳转 kernel_entry(a0=1, a1=cmdline, a2=systab)
5. Linux
   ├─ setup_arch：efi_init / fdt_setup(ACPI 优先) / platform_init(SMBIOS)
   ├─ 中断：CPUINTC (ECFG/ESTAT) → ExtIOI(0x14a0/0x14c0/0x1600/0x1800/0x1c00) →
   │   PCH PIC(0x10000000) → PCH MSI(0x2ff00000)
   ├─ UART 8250：0x1fe001e0（IER/LCR/LSR/MCR）→ ttyS0
   ├─ PCIe：ECAM 枚举 → virtio-blk/net 绑定 virtio_pci modern (common cfg)
   │   ├─ virtio-blk：blk_size=512, capacity=0x821800, queue0 256 entries
   │   └─ virtio-net：queue0 RX/queue1 TX（256 entries），virtio_net_hdr_v1
   ├─ RTC：ls7a-rtc（TOY/RTC 读时间）
   └─ systemd：挂载 /dev/vda2 (ext4)；关机写 GED sleep_ctl = 0x34
```

## 10. 关键源码位置索引

```text
QEMU（src/targets/linx64/qemu-linx/）
├── hw/loongarch/virt.h                         # 地址常量/GSI/GED 布局
├── hw/loongarch/virt.c                         # virt_init/virt_irq_init/virt_devices_init
├── hw/loongarch/virt-fdt-build.c               # FDT 节点/属性
├── hw/loongarch/virt-acpi-build.c              # FADT/MADT/SPCR/MCFG/DSDT
├── hw/loongarch/fw_cfg.c                       # fw_cfg MMIO 地址/标量项
├── hw/loongarch/boot.c                          # fw_cfg kernel info / direct boot
├── target/loongarch/cpu.c / cpu.h / cpu-csr.h  # LA464 CPUCFG/CSR
├── hw/intc/loongarch_pic_common.{h,c}          # PCH PIC 寄存器
├── hw/intc/loongarch_pch_pic.c                 # PCH PIC 行为
├── hw/intc/loongarch_extioi_common.{h,c}       # ExtIOI 状态/偏移
├── hw/intc/loongarch_extioi.c                  # ExtIOI MMIO 读写
├── hw/intc/loongson_ipi_common.{h,c}           # IPI 邮箱
├── hw/intc/loongarch_pch_msi.c / .h            # PCH MSI doorbell
├── hw/intc/loongarch_dintc.c                   # DINTC（可选）
├── hw/block/pflash_cfi01.c / include/hw/block/flash.h
├── hw/nvram/fw_cfg.c / include/standard-headers/linux/qemu_fw_cfg.h
├── hw/char/serial.c / serial-mm.c / include/hw/char/serial.h
├── hw/rtc/ls7a_rtc.c
├── hw/acpi/generic_event_device.c / include/hw/acpi/generic_event_device.h
├── hw/pci-host/gpex.c / gpex-acpi.c / include/hw/pci-host/gpex.h
├── hw/virtio/virtio-pci.c / include/hw/virtio/virtio-pci.h
├── hw/virtio/virtio.c / include/hw/virtio/virtio.h
├── hw/block/virtio-blk.c / include/hw/virtio/virtio-blk.h
├── hw/net/virtio-net.c / include/standard-headers/linux/virtio_net.h
├── include/standard-headers/linux/virtio_pci.h / virtio_ring.h / virtio_blk.h / virtio_config.h
└── include/standard-headers/linux/pci_regs.h
Linux（src/targets/loongarch64/linux-7.1.8/）
├── arch/loongarch/include/asm/loongarch.h     # CSR/IOCSR 位域
├── arch/loongarch/include/asm/irq.h           # GSI/中断向量
├── arch/loongarch/kernel/head.S               # Image 头/kernel_entry
├── arch/loongarch/kernel/efi-header.S         # __EFI_PE_HEADER
├── arch/loongarch/kernel/efi.c                # efi_init/efi_fdt_pointer
├── arch/loongarch/kernel/relocate.c           # relocate_kernel/KASLR
├── arch/loongarch/kernel/setup.c              # fdt_setup/platform_init/bootcmdline
├── arch/loongarch/include/asm/setup.h / bootinfo.h
├── drivers/irqchip/irq-loongarch-cpu.c
├── drivers/irqchip/irq-loongson-eiointc.c
├── drivers/irqchip/irq-loongson-pch-pic.c
├── drivers/irqchip/irq-loongson-pch-msi.c
├── drivers/tty/serial/8250/*                  # 8250 UART
├── include/uapi/linux/serial_reg.h
├── drivers/rtc/rtc-loongson.c
├── drivers/virtio/virtio_pci_modern_dev.c / virtio_pci_common.c / virtio_ring.c
├── drivers/block/virtio_blk.c
├── drivers/net/virtio_net.c
├── drivers/firmware/efi/libstub/loongarch.c / loongarch-stub.c / efi-stub-entry.c
├── include/linux/efi.h / include/linux/pe.h
├── include/acpi/actbl*.h                      # ACPI 表结构
├── scripts/dtc/libfdt/fdt.h                   # FDT 头/节点/属性
├── block/partitions/efi.h                     # MBR/GPT 结构
├── include/uapi/linux/msdos_fs.h              # FAT32 BPB/目录项
└── fs/ext4/ext4.h / ext4_extents.h            # ext4 超级块/inode/目录/extent
脚本/证据
├── scripts/lfs/stages/chapter10-kernel.sh
├── scripts/lfs/stages/chapter10-image.sh
├── scripts/lfs/stages/chapter11-diskboot-uefi.sh
├── build/targets/loongarch64/L4.done
├── logs/targets/loongarch64/lfs/chapter11-diskboot-*.log
└── docs/qemu-loongarch64-edk2-grub-efistub-boot.md（启动全流程对照）
```
