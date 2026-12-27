<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU (LFS-aarch64) EDK2 AAVMF + GRUB + ext4 根盘场景：相关设备可编程数据结构源码分析

> 版本：V1.1.0（2026-12-26）
> 场景：`qemu-system-aarch64 -machine virt -cpu max` + EDK2 AAVMF pflash（`fw-code.fd`/`fw-vars.fd`，各 64 MiB）+ GRUB standalone `arm64-efi` + Linux 7.1.8 `Image-7.1.8` EFI stub + ext4 根盘（LFS 13.1-systemd）
> 主要源码：
> - QEMU（工作区 patched 树）：`src/targets/linx64/qemu-linx/hw/arm/`、`hw/intc/`、`hw/char/`、`hw/rtc/`、`hw/acpi/`、`hw/pci-host/`、`hw/virtio/`、`hw/block/`、`hw/nvram/`、`hw/smbios/`、`target/arm/`、`include/hw/arm/`、`include/hw/intc/`、`include/hw/char/`、`include/hw/rtc/`、`include/hw/acpi/`、`include/hw/pci-host/`、`include/standard-headers/linux/`
> - Linux 7.1.8（aarch64 目标）：`arch/arm64/`、`drivers/irqchip/`、`drivers/clocksource/`、`drivers/tty/serial/amba-pl011.c`、`drivers/rtc/`、`drivers/acpi/`、`drivers/pci/`、`drivers/virtio/`、`drivers/block/`、`drivers/net/`、`drivers/firmware/efi/`、`drivers/firmware/psci/`、`include/acpi/`、`include/uapi/linux/`、`fs/ext4/`、`block/partitions/efi.h`
> - 固件/引导：工作区 `vendor/firmware/edk2-aarch64-code.fd`（纯源码构建 EDK2 AAVMF code）、`vendor/firmware/edk2-arm-vars.fd`（vars 模板）、`build/targets/aarch64/host/grub-efi/bin/grub-mkstandalone`（纯源码构建 GRUB 2.14，`arm64-efi`）、`scripts/lfs/stages/chapter11-diskboot-uefi.sh`
>
> 证据来源：`build/targets/aarch64/L4.done`、`logs/targets/aarch64/lfs/chapter11-diskboot-boot.log`、`chapter11-diskboot-boot.clean.log`、实际 AAVMF pflash 文件（`fw-code.fd`/`fw-vars.fd`）、实际 `-machine virt,dumpdtb` 固件配置 DTB、L4 客体内核探针（`/proc/cpuinfo`、`/proc/interrupts`、`/proc/iomem`、`dmesg`、`/sys/firmware/acpi/tables/*`、`/sys/bus/pci/devices/*/config`）、实际 `lfs-aarch64-disk.img`（GPT/FAT32/ext4 原始字段）、实际 `Image-7.1.8`（ARM64 Image/PE32+ 头）。
>
> 说明 1：L4 实际运行配置是 **GICv2 + GICv2m**（FDT `/intc@8000000` 为 `arm,cortex-a15-gic`，子节点 `v2m@8020000` 为 `arm,gic-v2m-frame`；ACPI MADT GICD 版本 2；内核日志 `Root IRQ handler: gic_handle_irq`、`GICv2m: ACPI overriding V2M MSI_TYPER (base:80, num:64)`）。现有启动文档 `qemu-aarch64-aavmf-grub-boot.md` 中“GICv3”的表述与 L4 实际配置不符，本文以实际 DTB/ACPI/内核日志为准。
> 说明 2：L4 实际通过 **ACPI** 枚举设备（`/sys/firmware/devicetree/base` 不存在），但 Linux 早期仍解析 EFI stub 传入的 FDT（用于 `/chosen`、内存、早期参数等）；因此 FDT 与 ACPI 两套结构都必须理解。AAVMF 同时把 QEMU DTB 转交给后续阶段，并构建 ACPI/SMBIOS 供 OS 使用。
> 说明 3：本场景 `-machine virt` 默认关闭 EL3/EL2（`vms->secure=false`、`vms->virt=false`），CPU 从 EL1 启动；PSCI 通过 HVC 通道由 QEMU 模拟；PL031 虽在 QEMU/DTB 中存在，但 UEFI 场景下 DSDT 不生成 RTC 设备，Linux 实际使用 `rtc-efi`（EFI Runtime Services）。

## 1. 场景、设备清单与地址/中断总览

### 1.1 启动命令与设备拓扑

```text
QEMU (LFS-aarch64) L4 启动命令（scripts/lfs/stages/chapter11-diskboot-uefi.sh: aarch64 分支）
└── qemu-system-aarch64（宿主 Debian QEMU 10.0.13）
    ├── -machine virt -cpu max
    │   ├── virt：EL3/EL2 默认关闭（secure=false, virt=false），1 vCPU，highmem 默认开启
    │   └── max：TCG 下 = Cortex-A57 基础 + aarch64_max_tcg_initfn 扩展
    │       ├── DTB compatible 仍为 "arm,cortex-a57"
    │       ├── MIDR_EL1 = 0x000f0510（Implementer 0x00, Arch 0xF, Part 0x051 'Q'）
    │       └── CNTFRQ_EL0 取消 A57 向后兼容值，固定 1 GHz
    ├── -m 512M -smp 1 -no-reboot
    │   └── DRAM：0x4000_0000 .. 0x5fff_ffff（512 MiB）
    ├── -display none -serial stdio -monitor none
    ├── -drive if=pflash,format=raw,readonly=on,file=fw-code.fd
    │   └── pflash0 = AAVMF code（64 MiB @0x0000_0000，只读）
    ├── -drive if=pflash,format=raw,file=fw-vars.fd
    │   └── pflash1 = 清零的 AAVMF vars（64 MiB @0x0400_0000，可写）
    ├── -drive if=none,id=vd0,file=lfs-aarch64-disk.img,format=raw,snapshot=on
    │   └── -device virtio-blk-pci,drive=vd0
    │       └── PCIe 00:01.0，1AF4:1001（transitional，Linux 实际绑定 modern）
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    │   └── PCIe 00:02.0，1AF4:1000（transitional，Linux 实际绑定 modern）
    └── 未传 -bios / -kernel / -append / -dtb
        └── QEMU 走“固件启动”路径：
            ├── CPU 复位 PC=0x0（pflash0 起始）
            ├── pflash0 首指令 0x14000400（B +0x1000）跳到 AAVMF FV
            ├── QEMU 把 FDT 放到 0x4000_0000（DRAM 起始，最多 1 MiB）
            └── AAVMF 从 pflash 运行，构建 ACPI/SMBIOS，枚举 PCIe，读取 ESP 的 BOOTAA64.EFI
```

```text
virt 机器实际实例化的设备（hw/arm/virt.c: virt_machine_init / virt_machine_done）
├── CPU：1 × ARMv8-A AArch64（-cpu max；EL1 only；PSCI conduit HVC）
├── DRAM：512 MiB @0x4000_0000
├── 中断控制器：GICv2 + GICv2m
│   ├── GICD  0x0800_0000 / 0x1_0000（distributor）
│   ├── GICC  0x0801_0000 / 0x1_0000（CPU interface）
│   └── GICv2m 0x0802_0000 / 0x1000（MSI frame，SPI 80..143）
├── Generic Timer：ARM arch timer（CNTFRQ=1 GHz；虚拟定时器 IRQ 27）
├── 固件存储
│   ├── pflash0 0x0000_0000 / 64 MiB（AAVMF code，只读）
│   ├── pflash1 0x0400_0000 / 64 MiB（AAVMF vars，可写）
│   └── fw_cfg 0x0902_0000 / 0x18（data/ctl/DMA）
├── 低端外设
│   ├── PL011 UART0 0x0900_0000 / 0x1000（IRQ 33，ttyAMA0）
│   ├── PL031 RTC    0x0901_0000 / 0x1000（IRQ 34；ACPI/UEFI 下 Linux 用 rtc-efi）
│   ├── ACPI GED     0x0908_0000 / 4 字节事件选择器（IRQ 41；无 PL061）
│   ├── virtio-mmio × 32：0x0A00_0000 + i*0x200（i=0..31，IRQ 48..79，空槽）
│   └── platform-bus 0x0C00_0000 / 32 MiB（64 IRQ，本场景未挂设备）
├── PCIe
│   ├── GPEX host bridge 00:00.0（1B36:0008）
│   ├── ECAM highmem 0x40_1000_0000 / 256 MiB（bus 0..255）
│   ├── PIO 0x3EFF_0000 / 64 KiB
│   ├── MMIO32 0x1000_0000 / 0x2EFF_0000
│   ├── MMIO64 0x80_0000_0000 / 512 GiB
│   ├── INTx → GIC SPI 3..6（INTID 35..38）
│   └── 设备：virtio-blk-pci（00:01.0）、virtio-net-pci（00:02.0）
├── 未实例化/未启用
│   ├── PL061 GPIO 0x0903_0000（只有非 ACPI firmware 路径才创建；L4 走 GED）
│   ├── UART1 0x0904_0000（未传第二个 -serial）
│   ├── SMMU 0x0905_0000（iommu=none）
│   ├── GIC ITS/Redistributor（GICv2 不创建）
│   └── TPM / RNG device / CXL / NVDIMM（均未配置）
└── 块盘
    └── lfs-aarch64-disk.img：4,365,221,888 B = 8,525,824 × 512 B
        ├── p1 FAT32 ESP 64 MiB（LBA 2048..133119）
        └── p2 ext4 root 4 GiB（LBA 133120..8521727）
```

### 1.2 物理地址空间（QEMU memmap / 实际 FDT / ACPI / 运行期）

```text
QEMU virt base_memmap（hw/arm/virt.c: base_memmap[]）
地址区间                                     大小/属性        来源/使用者
─────────────────────────────────────────────────────────────────────────────────────
0x0000_0000 .. 0x03FF_FFFF                   64 MiB           pflash0（AAVMF code；只读）
0x0400_0000 .. 0x07FF_FFFF                   64 MiB           pflash1（AAVMF vars；可写）
0x0800_0000 .. 0x0801_FFFF                   128 KiB          CPUPERIPHS（GIC 区域）
  ├── 0x0800_0000 .. 0x0800_FFFF             64 KiB           GICD（GICv2 distributor）
  ├── 0x0801_0000 .. 0x0801_FFFF             64 KiB           GICC（GICv2 CPU interface）
  ├── 0x0802_0000 .. 0x0802_0FFF             4 KiB            GICv2m MSI frame
  ├── 0x0803_0000 .. 0x0803_FFFF             64 KiB           GICH（memmap 保留；EL2 关闭，未映射）
  ├── 0x0804_0000 .. 0x0804_FFFF             64 KiB           GICV（memmap 保留；EL2 关闭，未映射）
  ├── 0x0808_0000 .. 0x0809_FFFF             128 KiB          GIC ITS（GICv2 不创建）
  └── 0x080A_0000 .. 0x08FF_FFFF             0xF60000         GICv3 redistributor（不创建）
0x0900_0000 .. 0x0900_0FFF                   4 KiB            PL011 UART0
0x0901_0000 .. 0x0901_0FFF                   4 KiB            PL031 RTC
0x0902_0000 .. 0x0902_0017                   0x18             fw_cfg（data/ctl/DMA）
0x0903_0000 .. 0x0903_0FFF                   4 KiB            PL061 GPIO（L4 未实例化）
0x0904_0000 .. 0x0904_0FFF                   4 KiB            UART1（未实例化）
0x0905_0000 .. 0x0906_FFFF                   0x20000          SMMU（未启用）
0x0907_0000 ..                                0x1000           PCDIMM_ACPI（未启用）
0x0908_0000 .. 0x0908_0FFF                   4 KiB            ACPI GED（实际只映射事件选择器 4 B）
0x0909_0000 ..                                0x1000           NVDIMM_ACPI（未启用）
0x090A_0000 .. 0x090A_FFFF                   64 KiB           PVTIME（未启用）
0x0A00_0000 .. 0x0A00_3FFF                   16 KiB           virtio-mmio × 32（每槽 0x200）
0x0C00_0000 .. 0x0DFF_FFFF                   32 MiB           platform-bus
0x0E00_0000 .. 0x0EFF_FFFF                   16 MiB           secure memory（secure=false，不映射）
0x1000_0000 .. 0x3EFE_FFFF                   0x2EFF0000       PCIe MMIO32 窗口
0x3EFF_0000 .. 0x3EFF_FFFF                   64 KiB           PCIe PIO 窗口
0x3F00_0000 .. 0x3FFF_FFFF                   16 MiB           legacy ECAM（highmem_ecam=true，未使用）
0x4000_0000 .. 0x5FFF_FFFF                   512 MiB          DRAM（-m 512M）
─────────────────────────────────────────────────────────────────────────────────────
highmem 实际布局（extended_memmap + virt_set_high_memmap；512M RAM）
├── VIRT_HIGH_PCIE_ECAM = 0x40_1000_0000 / 0x1000_0000（256 MiB，256 buses）
│   └── 实际 FDT /pcie@10000000 reg = <0x40 0x10000000 0x0 0x10000000>
├── VIRT_HIGH_PCIE_MMIO = 0x80_0000_0000 / 0x80_0000_0000（512 GiB）
│   └── 实际 FDT ranges 的 MMIO64 窗口
├── VIRT_HIGH_GIC_REDIST2：GICv2 不创建
└── VIRT_CXL_HOST：CXL 未启用
```

```text
实际运行期关键地址（L4 启动日志 / 客体内核探针）
├── DTB（QEMU 放置）                    0x4000_0000（DRAM 起始；arm_setup_firmware_boot: dtb_start=loader_start）
├── ACPI RSDP                           0x5CB4_3018（v02，长度 0x24，OEM "BOCHS "）
├── ACPI XSDT                           0x5CB4_3F18（长度 0x64，8 个表项）
├── ACPI FACP                           0x5CB4_3B18（长度 0x114，v06）
├── ACPI DSDT                           0x5CB4_1018（长度 0x144C，v02）
├── ACPI APIC（MADT）                   0x5CB4_3C98（长度 0xAC，v04）
├── ACPI PPTT                           0x5CB4_3D98（长度 0x4C，v02）
├── ACPI GTDT                           0x5CB4_3E18（长度 0x68，v03）
├── ACPI MCFG                           0x5CB4_3098（长度 0x3C，v01）
├── ACPI SPCR                           0x5CB4_3A18（长度 0x50，v02）
├── ACPI DBG2                           0x5CB4_3A98（长度 0x57，v00）
├── ACPI IORT                           0x5CB4_3798（长度 0x80，v03）
├── EFI SMBIOS3 表指针                  0x5FED_0000（dmesg: SMBIOS 3.0=0x5fed0000）
├── EFI Memory Attributes Table         0x5E89_9018（dmesg: MEMATTR=0x5e899018）
├── EFI RNG 表                          0x5CB4_3898（dmesg: RNG=0x5cb43898）
├── EFI MemReserve 表                   0x5CB4_0A98（dmesg: MEMRESERVE=0x5cb40a98）
├── 内核物理代码（KASLR 实测之一）      0x4F21_0000 .. 0x512E_FFFF（Kernel code）
├── 内核物理数据（同次启动）            0x5165_0000 .. 0x51C3_FFFF（Kernel data）
├── CMA 预留                            0x5A20_0000 .. 0x5C1F_FFFF（32 MiB）
├── ACPI 表所在 RAM 区间                0x5CB4_0000 .. 0x5CB4_3FFF（EFI/ACPI 保留）
└── SMBIOS 表所在 RAM 区间              0x5FED_0000 附近（EFI 保留）
```

```text
/proc/iomem（L4 客体内核实测节选）
├── 09000000-09000fff : ARMH0011:00                  # PL011 UART0（ACPI COM0）
├── 09020000-09020017 : QEMU0002:00                  # fw_cfg（ACPI FWCF）
├── 0a000000-0a003fff : LNRO0005:00 .. LNRO0005:1f   # 32 个 virtio-mmio（DSDT VR00..VR31）
├── 10000000-3efeffff : PCI Bus 0000:00              # PCIe MMIO32
│   ├── 10000000-1003ffff : 0000:00:02.0             # virtio-net ROM
│   ├── 10040000-10040fff : 0000:00:01.0             # virtio-blk BAR1
│   └── 10041000-10041fff : 0000:00:02.0             # virtio-net BAR1
├── 40000000-5c76ffff : System RAM
│   ├── 4f210000-512effff : Kernel code              # KASLR 后代码
│   ├── 512f0000-5164ffff : reserved
│   └── 51650000-51c3ffff : Kernel data
├── 5c770000-5cb3ffff : reserved
├── 5cb40000-5fe1ffff : System RAM（含 ACPI/EFI 保留）
├── 5fe20000-5feaffff : reserved
├── 5feb0000-5febffff : System RAM
├── 5fec0000-5ffdffff : reserved
├── 5ffe0000-5fffffff : System RAM
├── 4010000000-401fffffff : PCI ECAM                # ACPI RES0/PCI0 ECAM
└── 8000000000-ffffffffff : PCI Bus 0000:00         # PCIe MMIO64
    ├── 8000000000-8000003fff : 0000:00:01.0        # virtio-blk BAR4（modern）
    └── 8000004000-8000007fff : 0000:00:02.0        # virtio-net BAR4（modern）
```

### 1.3 中断路由矩阵（GICv2 + GICv2m 实际拓扑）

```text
GICv2（hw/intc/arm_gic.c；GICD 0x0800_0000，GICC 0x0801_0000）
├── num_irq = NUM_IRQS + 32 = 256 + 32 = 288
│   ├── INTID 0..15     SGI（软件生成中断）
│   ├── INTID 16..31    PPI（每 CPU 私有外设中断）
│   └── INTID 32..287   SPI（外部共享外设中断；QEMU virt irqmap 以 SPI 号 1..255 表示）
├── GICD_TYPER = 0x0000_0008（ITLinesNumber=8 → 9*32=288；CPU 数 1；无 security ext）
├── GICD_IIDR  = 0x0000_043B（源码返回 byte0=0x3b、byte1=0x04）
├── GICC_IIDR  = 0x0002_043B（revision=2，实现者 0x43b）
├── 单 CPU：GICD_ITARGETSR 读为 RAZ/WI（QEMU: num_cpu==1 且非 11MPCore）
└── 中断源映射（QEMU virt irqmap[]；SPI 号 → INTID = SPI + 32）
    ├── SPI 1    → INTID 33  PL011 UART0（Level）
    ├── SPI 2    → INTID 34  PL031 RTC（Level；L4 未用）
    ├── SPI 3..6 → INTID 35..38  PCIe INTx INTA..INTD（GPEX）
    ├── SPI 7    → INTID 39  PL061 GPIO（L4 未实例化）
    ├── SPI 8    → INTID 40  UART1（未实例化）
    ├── SPI 9    → INTID 41  ACPI GED（Edge）
    ├── SPI 16..47 → INTID 48..79  virtio-mmio × 32（空槽）
    ├── SPI 48..111 → INTID 80..143  GICv2m MSI（64 个 SPI）
    ├── SPI 74..77 → INTID 106..109 SMMU（未实例化；与 V2M 范围重叠但 SMMU 不存在）
    └── SPI 112..175 → INTID 144..207 platform-bus × 64（未挂设备）

PPI（FDT /timer、/pmu；ACPI GTDT/MADT GICC）
├── INTID 26 = PPI 10  Secure EL1 physical timer（GTDT: GSIV 26）
├── INTID 27 = PPI 11  Virtual timer（GTDT: GSIV 27）           ← Linux arch_timer 实际使用
├── INTID 29 = PPI 13  Secure EL1 physical timer（GTDT: GSIV 29）
├── INTID 30 = PPI 14  Non-secure EL1 physical timer（GSIV 30, always-on）
└── INTID 23 = PPI 7   PMUv3（FDT `<1 7 0x104>`；MADT GICC perf GSIV 23）← arm-pmu 实际使用

GICv2m MSI 路由（hw/intc/arm_gicv2m.c + drivers/irqchip/irq-gic-v2m.c）
├── 帧基址：0x0802_0000 / 0x1000
├── base_spi=48（QEMU irqmap 的 SPI 号），num_spi=64
├── 对外 SPI 范围：SPI 80..143（INTID 80..143）
├── MSI 写地址：0x0802_0000 + 0x040 = 0x0802_0040（V2M_MSI_SETSPI_NS）
├── MSI data：SPI 号（80..143）；QEMU 写寄存器取 `value & 0x3ff` 再减 80 得到索引
└── 实际 MSI-X 分配（Linux 从 80 起连续分配；/proc/interrupts 实测）
    ├── virtio-blk 00:01.0（2 vectors）
    │   ├── vector 0 → SPI 80（config）   → Linux IRQ 50，`virtio0-config`
    │   └── vector 1 → SPI 81（req.0）    → Linux IRQ 51，`virtio0-req.0`
    ├── virtio-net 00:02.0（4 vectors）
    │   ├── vector 0 → SPI 82（config）   → Linux IRQ 52，`virtio1-config`
    │   ├── vector 1 → SPI 83（input.0）  → Linux IRQ 53，`virtio1-input.0`
    │   ├── vector 2 → SPI 84（output.0） → Linux IRQ 54，`virtio1-output.0`
    │   └── vector 3 → SPI 85（未使用）
    └── 说明：SPI 号由 Linux GICv2m 位图从 spi_start=80 顺序分配；实际 /proc/interrupts
        显示的是 vector 序号与设备名，SPI 号由分配顺序与 QEMU 日志推导。

PCIe INTx swizzle（hw/pci-host/gpex.c: gpex_swizzle_map_irq_fn + virt.c: create_pcie_irq_map）
├── 公式：INTID = 35 + ((pin + PCI_SLOT(devfn)) % 4)
├── 00:01.0（slot 1）INTA..INTD → INTID 36,37,38,35
└── 00:02.0（slot 2）INTA..INTD → INTID 37,38,35,36
    （实际 L4 的 virtio-pci 使用 MSI-X，不走 INTx；ACPI _PRT 仍提供 L000..L003）

实际 /proc/interrupts（L4 客体内核实测）
├── 10: GIC-0 27 Level arch_timer
├── 12: GIC-0 33 Level uart-pl011
├── 49: GIC-0 41 Edge ACPI:Ged
├── 50: GICv2m-PCI-MSIX-0000:00:01.0 0 Edge virtio0-config
├── 51: GICv2m-PCI-MSIX-0000:00:01.0 1 Edge virtio0-req.0
├── 52: GICv2m-PCI-MSIX-0000:00:02.0 0 Edge virtio1-config
├── 53: GICv2m-PCI-MSIX-0000:00:02.0 1 Edge virtio1-input.0
├── 54: GICv2m-PCI-MSIX-0000:00:02.0 2 Edge virtio1-output.0
└── 55: GIC-0 23 Level arm-pmu
```

### 1.4 启动链各阶段涉及的设备与数据结构

```text
阶段                     特权级/环境   关键设备/寄存器/表                     主要数据结构
────────────────────────────────────────────────────────────────────────────────────────────
QEMU reset               EL1           pflash0 @0x0、FDT @0x4000_0000           ARM64 Image/PE 头（后续）
AAVMF PEI/DXE            EL1           pflash0/1、fw_cfg、GICv2、UART0、RTC     FV、GICD/GICC、PL011
  ├── PCIe 枚举          EL1           GPEX ECAM 0x4010000000、virtio-blk/net   PCI config/BAR/MSI-X
  ├── ACPI/SMBIOS 构建   EL1           fw_cfg、GICv2m、GED、PCIe                ACPI RSDP/XSDT/FACP/DSDT/MADT...
  └── BdsDxe             EL1           GPT p1 FAT32 ESP                         GPT/FAT32/PE32+
GRUB standalone          EL1           p2 ext4、/boot/Image-7.1.8               GRUB 内嵌配置/模块
  └── linux 命令         EL1           读取 Image-7.1.8（PE32+ EFI 应用）        ARM64 Image/PE/EFI stub
Linux EFI stub           EL1           EFI System Table、FDT、EFI config table  EFI 核心结构/FDT 更新
  ├── handle_kernel_image EL1          KASLR 物理重定位、EFI memreserve        Image 布局/EFI memory map
  ├── ExitBootServices   EL1           更新 FDT /chosen、bootargs、memmap       FDT、EFI memory map
  └── efi_enter_kernel   EL1           x0=FDT、x1..x3=0、MMU off                primary_entry
Linux head.S             EL1           MAIR_EL1/TCR_EL1/SCTLR_EL1、VBAR_EL1    页表、CPU 系统寄存器
setup_arch               EL1           FDT 早期解析、ACPI、PSCI、GICv2、timer   ACPI/FDT/PSCI
  ├── gic_init           EL1           GICD/GICC/GICv2m                         GICState/MSI domain
  ├── arch_timer         EL1           CNTVCT/CNTV_CVAL/CNTV_CTL、IRQ 27        arch_timer
  ├── PL011 console      EL1           UART0 0x9000000、IRQ 33                  ttyAMA0/SPCR/COM0
  ├── PCIe/virtio        EL1           ECAM、BAR、MSI-X、GICv2m                 virtio-pci/virtqueue
  ├── ext4 root          EL1           /dev/vda2（virtio-blk）                  ext4 superblock/inode
  └── rtc-efi            EL1           EFI Runtime Services GetTime/SetTime     EFI time
systemd (PID 1)          EL1           ttyAMA0、ext4、virtio-net                systemd units
poweroff                 EL1           PSCI SYSTEM_OFF（HVC）                    PSCI ABI
```

## 2. CPU（ARMv8-A AArch64，`-cpu max`）可编程状态

### 2.1 实际 CPU 型号、MIDR 与特征

```text
QEMU CPU 对象创建（hw/arm/virt.c: virt_machine_init -> target/arm/cpu64.c）
├── -cpu max
│   └── aarch64_max_initfn()
│       ├── TCG 路径先调用 aarch64_a57_initfn()
│       │   ├── dtb_compatible = "arm,cortex-a57"
│       │   ├── midr = 0x411fd070（A57 原始值）
│       │   ├── reset_sctlr = 0x00c50838
│       │   ├── reset_pmcr_el0 = 0x41013000
│       │   ├── ctr = 0x8444c004
│       │   └── has_el2 = true, has_el3 = true（CPU 模型层）
│       └── 再调用 aarch64_max_tcg_initfn()
│           ├── unset ARM_FEATURE_BACKCOMPAT_CNTFRQ → CNTFRQ 固定 1 GHz
│           ├── 重写 MIDR：IMPLEMENTER=0x00, ARCHITECTURE=0xF, PARTNUM='Q'(0x51),
│           │              VARIANT=0, REVISION=0 → MIDR_EL1 = 0x000f0510
│           ├── CTR_EL0.IDC=1, DIC=1（无需 D/I cache 维护）
│           ├── CLIDR_EL1.LoUU=0, LoUIS=0（FEAT_S2FWB 要求）
│           └── 扩展 ID_AA64* 特征寄存器（见下）
├── 机器层：vms->secure=false（无 EL3）、vms->virt=false（无 EL2）
│   └── guest 实际从 EL1 启动；dmesg: "CPU: All CPU(s) started at EL1"
└── PSCI：vms->psci_conduit = QEMU_PSCI_CONDUIT_HVC（因 vms->virt=false）
    └── FDT /psci method="hvc"；ACPI FADT ARM_BOOT_ARCH=0x3（PSCI+HVC）

实际 MIDR_EL1（客体内核 dmesg）
├── raw: 0x000f0510
├── [31:24] Implementer = 0x00（软件实现保留值）
├── [23:20] Variant     = 0x0
├── [19:16] Architecture= 0xF（v7 或更高，具体看 ID 寄存器）
├── [15:4]  PartNum     = 0x051（ASCII 'Q'，QEMU 自定义）
└── [3:0]   Revision    = 0x0
/proc/cpuinfo:
├── CPU implementer : 0x00
├── CPU architecture: 8
├── CPU variant     : 0x0
├── CPU part        : 0x051
└── CPU revision    : 0
```

```text
实际 /proc/cpuinfo Features（L4 客体内核实测，按内核输出顺序）
├── 基础/浮点/向量：fp asimd
├── 加密/哈希：aes pmull sha1 sha2 crc32 sha3 sm3 sm4 sha512
├── 原子/内存序/屏障：atomics lrcpc ilrcpc flagm flagm2 ssbs sb
├── 浮点扩展：fphp asimdhp cpuid asimdrdm jscvt fcma dcpop asimddp asimdfhm
│              dit uscat dcpodp frint afp rpres
├── 标量/系统：cpuid evtstrm
├── SVE/SVE2：sve sve2 sveaes svepmull svebitperm svesha3 svesm4
│              svei8mm svef32mm svef64mm svebf16 sveebf16
├── SME：sme smei16i64 smef64f64 smei8i32 smef16f32 smeb16f32 smef32f32 smefa64
├── 矩阵/半精度：i8mm bf16 ebf16
├── 指针认证/分支保护：paca pacg bti
├── 其他：rng dgh ecv wfxt mops hbc
└── 未出现 mte：QEMU max 初始置 MTE3，但 virt 未提供 tag memory 时 realize 会降级；
    内核配置有 CONFIG_ARM64_MTE，但实际 /proc/cpuinfo 未暴露 mte。
```

```text
内核 dmesg 关键 CPU 特征（L4 实测）
├── Booting Linux on physical CPU 0x0000000000 [0x000f0510]
├── CPU features: detected: Address authentication (IMP DEF algorithm)
├── CPU features: detected: HCRX_EL2 register
├── CPU features: detected: 52-bit Virtual Addressing (LPA2)
├── CPU features: detected: Spectre-v4
├── CPU features: detected: Branch Target Identification
├── CPU features: detected: 32-bit EL0 Support / 32-bit EL1 Support
├── CPU features: detected: ARMv8.4 Translation Table Level
├── CPU features: detected: Instruction cache invalidation not required for I/D coherence
├── CPU features: detected: Data cache clean to the PoU not required for I/D coherence
├── CPU features: detected: Common not Private translations
├── CPU features: detected: CRC32 instructions
├── CPU features: detected: Data independent timing control (DIT)
├── CPU features: detected: E0PD
├── CPU features: detected: Enhanced Counter Virtualization (ECV/CNTPOFF)
├── CPU features: detected: Enhanced Privileged Access Never (EPAN)
├── CPU features: detected: Enhanced Virtualization Traps
├── CPU features: detected: Fine Grained Traps
├── CPU features: detected: Generic authentication (IMP DEF algorithm)
├── CPU features: detected: RCpc load-acquire (LDAPR)
├── CPU features: detected: 52-bit Virtual Addressing for KVM (LPA2)
├── CPU features: detected: LSE atomic instructions
├── CPU features: detected: Memory Copy and Memory Set instructions (MOPS)
├── CPU features: detected: Privileged Access Never (PAN)
├── CPU features: detected: PMUv3
├── CPU features: detected: RAS Extension Support / RASv1p1 Extension Support
├── CPU features: detected: Random Number Generator
├── CPU features: detected: Speculation barrier (SB)
├── CPU features: detected: Stage-2 Force Write-Back (S2FWB)
├── CPU features: detected: Trap EL0 IMPLEMENTATION DEFINED functionality
├── CPU features: detected: TLB range maintenance instructions
├── CPU features: detected: WFx with timeout
├── CPU features: detected: XNX
├── CPU features: detected: Scalable Matrix Extension (SME) / FA64
├── CPU features: detected: Speculative Store Bypassing Safe (SSBS)
├── CPU features: detected: Scalable Vector Extension (SVE)
├── CPU features: detected: Hardware dirty bit management on CPU0
├── SVE: maximum available vector length 256 bytes per vector
├── SVE: default vector length 64 bytes per vector
├── SME: minimum available vector length 16 bytes per vector
├── SME: maximum available vector length 256 bytes per vector
├── SME: default vector length 32 bytes per vector
├── hw-breakpoint: found 6 breakpoint and 4 watchpoint registers
└── ASID allocator initialised with 65536 entries
```

```text
QEMU aarch64_max_tcg_initfn() 写入的关键 ID 寄存器字段（target/arm/tcg/cpu64.c）
├── ID_AA64ISAR0_EL1
│   ├── AES=2（FEAT_PMULL）
│   ├── SHA1=1, SHA2=2（FEAT_SHA512）
│   ├── CRC32=1
│   ├── ATOMIC=3（FEAT_LSE + FEAT_LSE128）
│   ├── RDM=1（FEAT_RDM）
│   ├── SHA3=1, SM3=1, SM4=1
│   ├── DP=1（FEAT_DotProd）
│   ├── FHM=1（FEAT_FHM）
│   ├── TS=2（FEAT_FlagM2）
│   ├── TLB=2（FEAT_TLBIRANGE）
│   └── RNDR=1（FEAT_RNG）
├── ID_AA64ISAR1_EL1
│   ├── DPB=2（FEAT_DPB2）
│   ├── APA=PauthFeat_FPACCOMBINED（FEAT_PAuth + FPAC）
│   ├── API=1（FEAT_PAuth 指令）
│   ├── JSCVT=1, FCMA=1
│   ├── LRCPC=2（FEAT_LRCPC2）
│   ├── FRINTTS=1
│   ├── SB=1（FEAT_SB）
│   ├── SPECRES=1
│   ├── BF16=2（FEAT_BF16 + FEAT_EBF16）
│   ├── DGH=1, I8MM=1, XS=1
├── ID_AA64ISAR2_EL1
│   ├── RPRES=1, MOPS=1, BC=1（FEAT_HBC）
│   ├── WFXT=2（FEAT_WFxT）
│   ├── CSSC=1, ATS1A=1
├── ID_AA64PFR0_EL1
│   ├── FP=1, ADVSIMD=1（FEAT_FP16）
│   ├── RAS=2（RASv1p1 + DoubleFault）
│   ├── SVE=1, SEL2=1
│   ├── DIT=1, CSV2=3, CSV3=1
├── ID_AA64PFR1_EL1
│   ├── BT=1（FEAT_BTI）
│   ├── SSBS=2（FEAT_SSBS2）
│   ├── MTE=3（FEAT_MTE3；virt 无 tag memory 时 realize 降级）
│   ├── SME=2（FEAT_SME2）
│   ├── NMI=1, GCS=1
├── ID_AA64MMFR0_EL1
│   ├── PARANGE=6（FEAT_LPA：52-bit PA）
│   ├── TGRAN16=1, TGRAN16_2=2, TGRAN64_2=2, TGRAN4_2=2
│   ├── FGT=1（FEAT_FGT）
│   └── ECV=2（FEAT_ECV）
├── ID_AA64MMFR1_EL1
│   ├── HAFDBS=2（FEAT_HAFDBS）
│   ├── VMIDBITS=2, VH=1（FEAT_VHE）
│   ├── HPDS=2, LO=1, PAN=3, XNX=1
│   ├── ETS=2, HCX=1, AFP=1, TIDCP1=1, CMOW=1
├── ID_AA64MMFR2_EL1
│   ├── CNP=1（FEAT_TTCNP）
│   ├── UAO=1, IESB=1
│   ├── VARANGE=1（FEAT_LVA：52-bit VA）
│   ├── NV=2（FEAT_NV2）
│   ├── ST=1, AT=1, IDS=1, FWB=1, TTL=1
│   ├── BBM=2, EVT=2, E0PD=1
└── 说明：ID 字段值表示 QEMU 模拟能力；Linux 会再按 CPU 实现/勘误/配置做能力收敛。
```

### 2.2 AArch64 异常级别、PSTATE 与通用寄存器

```text
异常级别（实际仅 EL1 + EL0）
├── EL3：vms->secure=false → 不向 guest 提供；无 Secure Monitor
├── EL2：vms->virt=false → 不向 guest 提供；无 Hypervisor
├── EL1：内核运行级；UEFI/AAVMF、GRUB、Linux 内核均在此级
└── EL0：用户态（systemd、shell、应用）
    └── Linux 启动时全部 CPU 在 EL1；dmesg "CPU: All CPU(s) started at EL1"

AArch64 异常向量（VBAR_EL1）
├── 0x0000: Current EL with SP0（同步/IRQ/FIQ/SError）
├── 0x0200: Current EL with SPx（同步/IRQ/FIQ/SError）
├── 0x0400: Lower EL using AArch64（同步/IRQ/FIQ/SError）
└── 0x0600: Lower EL using AArch32（同步/IRQ/FIQ/SError）
    └── Linux __primary_switched 中 `msr vbar_el1, vectors` 设置

PSTATE（AArch64 进程状态；QEMU 以 SPSR 格式存放在 env->pstate）
├── [31:28] N/Z/C/V 条件标志（QEMU 另以 CF/VF/NF/ZF 缓存）
├── [9] D（Debug 异常屏蔽）
├── [8] A（SError 异常屏蔽）
├── [7] I（IRQ 屏蔽）
├── [6] F（FIQ 屏蔽）
├── [4:0] M（运行模式：0b00000=EL0t, 0b00100=EL1t, 0b00101=EL1h）
├── [22] PAN（Privileged Access Never）
├── [23] UAO（User Access Override）
├── [24] DIT（Data Independent Timing）
├── [25] TCO（Tag Check Override）
├── [11:10] BTYPE（分支目标类型，BTI）
├── [12] SSBS（Speculative Store Bypass Safe）
└── SM/ZA（SME 状态，保存在 SVCR）
    └── Linux INIT_PSTATE_EL1 = PSR_D_BIT|PSR_A_BIT|PSR_I_BIT|PSR_F_BIT|PSR_MODE_EL1h
        = 0x200|0x100|0x80|0x40|0x5 = 0x0000_03C5
        （DAIF 全屏蔽、EL1h）

通用/系统寄存器（AArch64）
├── X0..X30：64-bit 通用寄存器；X31 为 SP（当 Rn=31）或 XZR（当 Rd/Rn 语义）
│   ├── 启动约定：x0 = FDT 物理地址；x1..x3 = 0（EFI stub 传 0）
│   ├── head.S：x21 保存 x0(FDT)，x19 保存进入时 MMU 状态，x20 保存 CPU boot mode
│   └── Linux 启动后 x18 由平台/影子调用栈使用（CONFIG_SHADOW_CALL_STACK）
├── SP_EL0 / SP_EL1：EL0/EL1 栈指针
├── ELR_EL1：异常返回地址
├── SPSR_EL1：异常返回 PSTATE
├── ESR_EL1：异常综合征（EC/IL/ISS）
├── FAR_EL1：故障地址
├── VBAR_EL1：异常向量基址
├── MPIDR_EL1：0（单核；Aff0=0）
├── MIDR_EL1：0x000f0510
├── REVIDR_EL1：0
├── CTR_EL0：缓存类型/最小行；A57 基础 0x8444C004，max 置 IDC/DIC → 0xB444C004
├── CLIDR_EL1：缓存层级；A57 基础 0x0a200023，max 清 LoUU/LoUIS
├── DCZID_EL0：数据缓存清零块大小（QEMU dcz_blocksize=4 → 64 B）
└── TPIDR_EL0 / TPIDR_EL1 / TPIDRRO_EL0：线程/CPU 私有指针
```

### 2.3 关键系统控制寄存器（EL1）
```text
SCTLR_EL1（系统控制寄存器；arch/arm64/include/asm/sysreg.h）
├── [0]  M       MMU enable
├── [1]  A       Alignment check enable
├── [2]  C       Data cache enable
├── [3]  SA      Stack alignment check
├── [4]  SA0     EL0 stack alignment check
├── [5]  CP15BEN CP15 barrier enable（AArch32）
├── [6]  nAA     AArch32 alignment check disable
├── [7]  ITD     IT instruction disable（AArch32）
├── [8]  THEE    T32 exception endianness
├── [9]  UMA     User mask access
├── [11] EOS     Exception exit is context synchronizing
├── [12] I       Instruction cache enable
├── [13] ENDB    Big-endian data access（EL0）
├── [19] WXN     Write permission implies XN
├── [20] TSCXT   FEAT_CSSC 相关控制
├── [21] IESB    Implicit error synchronization barrier
├── [22] EIS     Exception entry is context synchronizing
├── [25] EE      Big-endian exception vector/data
├── [27] ENDA    Big-endian data access（EL1）
├── [28] nTLSMD  FEAT_LSMAOC 相关控制
├── [29] LSMAOE  Load/store multiple atomicity
├── [30] ENIB    BTI enable for EL0
├── [31] ENIA    BTI enable for EL1
├── [37] ITFSB   FEAT_ITFSB 相关控制
├── [43] ATA     Allocation tag access（MTE）
├── [44] DSSBS   Default SSBS
└── Linux 写入值（INIT_SCTLR_EL1_MMU_ON）
    ├── MMU 关闭阶段：INIT_SCTLR_EL1_MMU_OFF（EIS/TSCXT/EOS/LSMAOE/nTLSMD 等）
    ├── MMU 开启阶段：INIT_SCTLR_EL1_MMU_ON（M/C/SA/SA0/SED/I/DZE/UCT/nTWE/
    │                  IESB/SPAN/ITFSB/UCI/EPAN/LSMAOE/nTLSMD/EIS/TSCXT/EOS）
    └── 说明：具体数值随配置/勘误变化，以 sysreg.h 宏为准；M/C/I 最终置位。

CPACR_EL1（架构特性访问控制）
├── [21:20] FPEN：bit20 EL1 FP/SIMD 访问，bit21 EL0 访问
├── [17:16] ZEN ：bit16 EL1 SVE，bit17 EL0 SVE
├── [25:24] SMEN：bit24 EL1 SME，bit25 EL0 SME
└── Linux __cpu_setup 先清零 CPACR_EL1，后续由 cpufeature 按特性置 FPEN/ZEN/SMEN

TCR_EL1（翻译控制；Linux 4K + 52-bit VA/PA + LPA2）
├── [5:0]   T0SZ      TTBR0 地址空间位数：64 - 48 = 16（TTBR0/IDMAP 48-bit）
├── [7]     EPD0      TTBR0 禁用（否）
├── [9:8]   IRGN0     TTBR0 内层缓存属性（WBWA）
├── [11:10] ORGN0     TTBR0 外层缓存属性（WBWA）
├── [13:12] SH0       TTBR0 共享域（Inner Shareable）
├── [15:14] TG0       TTBR0 粒度：0=4 KiB
├── [21:16] T1SZ      TTBR1 地址空间位数：64 - 52 = 12（内核 52-bit VA）
├── [22]    A1        ASID 使用 TTBR1
├── [23]    EPD1      TTBR1 禁用（否）
├── [25:24] IRGN1     TTBR1 内层缓存属性（WBWA）
├── [27:26] ORGN1     TTBR1 外层缓存属性（WBWA）
├── [29:28] SH1       TTBR1 共享域（Inner Shareable）
├── [31:30] TG1       TTBR1 粒度：2=4 KiB
├── [34:32] IPS       物理地址位数：6=52-bit PA（PARANGE=6）
├── [36]    AS        16-bit ASID
├── [37]    TBI0      TTBR0 顶字节忽略（地址标签/MTE）
├── [38]    TBI1      TTBR1 顶字节忽略
├── [39]    HA        硬件 Access Flag 更新
├── [40]    HD        硬件 Dirty 状态更新
├── [41]    HPD0     TTBR0 层级权限禁用（Hierarchical Permission Disable）
├── [42]    HPD1     TTBR1 层级权限禁用
├── [47]    TTA0     TTBR0 Top-Byte Ignore 控制（TBI0 生效条件）
├── [48]    TTA1     TTBR1 Top-Byte Ignore 控制
├── [51]    TBID0    TTBR0 地址标签/MTE 控制
├── [52]    TBID1    TTBR1 地址标签/MTE 控制
├── [53]    NFD0     TTBR0 NFD 控制
├── [54]    NFD1     TTBR1 NFD（CONFIG_RANDOMIZE_BASE 时 TCR_KASLR_FLAGS 置位）
├── [55]    E0PD0    TTBR0 E0PD 控制（FEAT_E0PD）
├── [56]    E0PD1    TTBR1 E0PD 控制
├── [57]    TCMA0    MTE 匹配全部标签
├── [58]    TCMA1    MTE 匹配全部标签（MTE 时置位）
├── [59]    DS       LPA2 52-bit 描述符格式（CONFIG_ARM64_LPA2 时置位）
└── [60]    NF       FEAT_NF 控制
    └── 运行期关键字段：T0SZ=16, T1SZ=12, TG0=0, TG1=2, IPS=6, DS=1,
        SH0/SH1=Inner, IRGN/ORGN=WBWA, AS=1, TBI0=1, A1=1, NFD1=1（KASLR）。

TTBR0_EL1 / TTBR1_EL1
├── [63:48] ASID（16-bit ASID；Linux ASID allocator 65536 项）
├── [47:1]  BADDR（页表基址；LPA2 下按 TTBR_BADDR_MASK_52 处理）
├── [0]     CnP（Common not Private；Linux 检测并可能使用）
└── 说明：TTBR0 用户/IDMAP（48-bit VA），TTBR1 内核线性映射（52-bit VA）。

MAIR_EL1（内存属性；Linux MAIR_EL1_SET）
├── index 0 = MT_NORMAL        = 0xFF（Normal, Inner/Outer WBWA）
├── index 1 = MT_NORMAL_TAGGED = 0xFF（初始；MTE 启用时改为 0xF0）
├── index 2 = MT_NORMAL_NC     = 0x44（Normal Non-Cacheable）
├── index 3 = MT_DEVICE_nGnRnE = 0x00（Device nGnRnE）
├── index 4 = MT_DEVICE_nGnRE  = 0x04（Device nGnRE）
├── index 5..7 = 0
└── 初始 64-bit 值 = 0x0000_0004_0044_FFFF
    （若 MT_NORMAL_TAGGED 改为 0xF0，则 = 0x0000_0004_0044_F0FF）

VBAR_EL1
└── Linux __primary_switched 设置为 `vectors`（arch/arm64/kernel/entry.S 向量表）

TPIDR_EL1 / TPIDR_EL0 / TPIDRRO_EL0
├── TPIDR_EL1：per-CPU 基址（Linux `this_cpu_offset`/per-cpu 数据）
├── TPIDR_EL0：用户 TLS 指针
└── TPIDRRO_EL0：EL0 只读 TLS 指针

MDSCR_EL1
└── Linux __cpu_setup 写 MDSCR_EL1_TDCC（禁用 EL0 访问 DCC），并清零其他调试状态

ESR_EL1 / FAR_EL1 / ELR_EL1 / SPSR_EL1
├── ESR_EL1.EC[31:26]：异常类别（SVC/HVC/数据中止/指令中止/IRQ 等）
├── ESR_EL1.IL[25]：指令长度（1=32-bit）
├── ESR_EL1.ISS[24:0]：异常综合征
├── FAR_EL1：数据/指令中止故障虚拟地址
├── ELR_EL1：异常返回 PC
└── SPSR_EL1：异常返回 PSTATE
```

### 2.4 页表与 52-bit VA/PA（LPA2）

```text
实际内核配置（build/targets/aarch64/lfs/boot/config-7.1.8）
├── CONFIG_ARM64_4K_PAGES=y
├── CONFIG_ARM64_VA_BITS=52
├── CONFIG_ARM64_PA_BITS=52
├── CONFIG_ARM64_LPA2=y
├── CONFIG_PGTABLE_LEVELS=5
├── CONFIG_RANDOMIZE_BASE=y
├── CONFIG_ARM64_PTR_AUTH=y
├── CONFIG_ARM64_BTI=y
├── CONFIG_ARM64_MTE=y（配置启用；实际 CPU 特征可能未暴露 mte）
├── CONFIG_ARM64_SVE=y
├── CONFIG_ARM64_SME=y
└── CONFIG_EFI_STUB=y

页表几何（arch/arm64/include/asm/pgtable-hwdef.h）
├── PAGE_SHIFT = 12（4 KiB）
├── PTDESC_ORDER = 3
├── PTDESC_TABLE_SHIFT = PAGE_SHIFT - PTDESC_ORDER = 9（每级 512 项）
├── ARM64_HW_PGTABLE_LEVELS(52) = ((52 - 3 - 1) / 9) = 5 级
│   ├── level -1（PGD）  ：PGDIR_SHIFT = 9*(4-(-1))+3 = 48；PGDIR_SIZE = 256 TiB
│   │                      PTRS_PER_PGD = 1 << (52-48) = 16
│   ├── level 0（P4D）   ：P4D_SHIFT = 9*(4-0)+3 = 39；P4D_SIZE = 512 GiB
│   ├── level 1（PUD）   ：PUD_SHIFT = 9*(4-1)+3 = 30；PUD_SIZE = 1 GiB
│   ├── level 2（PMD）   ：PMD_SHIFT = 9*(4-2)+3 = 21；PMD_SIZE = 2 MiB
│   └── level 3（PTE）   ：PAGE_SHIFT = 12；PAGE_SIZE = 4 KiB
└── 说明：52-bit VA 使用 5 级页表；VA_BITS_MIN=48，用于模块/早期 IDMAP 等兼容布局。

页表描述符位域（Linux 4K granule）
├── [1:0]  类型：0b11 = table/page（L0-L2 表项、L3 页）；0b01 = block（L1/L2 大页）
├── [4:2]  AttrIndx[2:0]：选择 MAIR_EL1 的 8 个属性槽
├── [5]    NS：Non-secure（无安全扩展时按 1/保留）
├── [6]    AP[1]：EL0 可访问（PTE_USER）
├── [7]    AP[2]：只读（PTE_RDONLY）
├── [9:8]  SH[1:0]：共享域（0b11=Inner Shareable）
├── [10]   AF：Access Flag
├── [11]   nG：非全局
├── [50]   GP：BTI guarded page（PTE_GP）
├── [51]   DBM：Dirty Bit Management
├── [52]   Contiguous：连续页提示（PTE_CONT）
├── [53]   PXN：Privileged Execute Never
├── [54]   UXN：User Execute Never
├── [58:55] 软件位（Linux 使用）
└── [62:60] PTE_PO_IDX[2:0]：Permission Overlay 索引（FEAT_POE）

内核虚拟布局宏（arch/arm64/include/asm/memory.h）
├── VA_BITS = 52
├── VA_BITS_MIN = 48（4K/64K 配置下；52-bit 内核线性映射的兼容下限）
├── PAGE_OFFSET = -(1 << VA_BITS)（线性映射起始，TTBR1 空间）
├── MODULES_VADDR = _PAGE_END(VA_BITS_MIN)
├── KIMAGE_VADDR = MODULES_END（内核镜像虚拟基址）
├── VMEMMAP_START / VMEMMAP_END：vmemmap 区域
├── PCI_IO_START / PCI_IO_END：PCI I/O 映射
└── FIXADDR_TOP：固定映射区
    └── 实际 KASLR 开启后，物理内核镜像由 EFI stub 选择重定位地址；
        虚拟基址仍按 KIMAGE_VADDR + 偏移布局。
```

### 2.5 Generic Timer（ARM arch timer）

```text
实际定时器（dmesg / FDT / GTDT）
├── 时钟频率：CNTFRQ_EL0 = 1,000,000,000 Hz（1 GHz）
│   └── dmesg: "arch_timer: cp15 timer running at 1000.00MHz (virt)"
├── 时钟源：arch_sys_counter（rating 400；mask 0x1fffffffffffffff；
│           max_cycles 0x1cd42e4dffb；max_idle_ns 881590591483）
├── 时钟事件：arch_timer（oneshot）
│   └── 实际使用虚拟定时器（CNTV_*）；/proc/interrupts: GIC-0 27 Level arch_timer
├── 中断（FDT /timer 与 ACPI GTDT）
│   ├── Secure EL1 physical timer：PPI 13 → INTID 29（GTDT GSIV 29）
│   ├── Non-secure EL1 physical timer：PPI 14 → INTID 30（GTDT GSIV 30, always-on）
│   ├── Virtual timer：PPI 11 → INTID 27（GTDT GSIV 27）← 实际使用
│   └── Non-secure EL2 physical timer：PPI 10 → INTID 26（GTDT GSIV 26）
└── FDT /timer
    ├── compatible = "arm,armv8-timer", "arm,armv7-timer"
    ├── always-on
    └── interrupts = <1 0x0d 0x104 1 0x0e 0x104 1 0x0b 0x104 1 0x0a 0x104>
        （type=1 PPI；number=13/14/11/10；flags=0x104=Level High + CPU0 mask）

寄存器（AArch64 系统寄存器）
├── CNTFRQ_EL0：计数器频率（1 GHz；max CPU 取消 BACKCOMPAT_CNTFRQ 后固定）
├── CNTPCT_EL0：物理计数器值（64-bit）
├── CNTVCT_EL0：虚拟计数器值（64-bit）
├── CNTP_CTL_EL0 / CNTV_CTL_EL0：定时器控制
│   ├── [0] ENABLE：使能
│   ├── [1] IMASK：中断屏蔽
│   └── [2] ISTATUS：条件满足状态（只读）
├── CNTP_CVAL_EL0 / CNTV_CVAL_EL0：64-bit 比较值
├── CNTP_TVAL_EL0 / CNTV_TVAL_EL0：32-bit 相对定时值（写时更新 CVAL）
├── CNTKCTL_EL1：EL0 访问计数器/定时器控制
├── CNTVOFF_EL2：虚拟计数器偏移（EL2 寄存器；guest EL1 不可直接访问）
└── CNTHCTL_EL2：EL2 定时器控制（EL2 关闭，guest 不可访问）

Linux 使用方式（drivers/clocksource/arm_arch_timer.c）
├── 读取 GTDT（ACPI）或 /timer（DT）获取 4 个 PPI
├── 选择虚拟定时器（CNTVCT/CNTV_CVAL/CNTV_CTL）作为 clocksource/clockevent
├── 通过 `arch_timer_read_counter()` 读取 CNTVCT_EL0
├── 写 CNTV_CVAL_EL0 = 当前计数 + delta，清 CNTV_CTL_EL0.IMASK，置 ENABLE
└── 中断到来 → GIC PPI 11（INTID 27）→ arch_timer_handler_virt
```

### 2.6 PMUv3（Performance Monitor Unit）

```text
实际 PMU（dmesg）
├── PMUv3：dmesg "CPU features: detected: PMUv3"
├── 计数器：7 个（dmesg "hw perfevents: enabled with armv8_pmuv3_0 PMU driver,
│            7 (0,8000003f) counters available"）
├── 中断：FDT /pmu interrupts = <1 7 0x104>（PPI 7 → INTID 23）
│   └── /proc/interrupts: 55: GIC-0 23 Level arm-pmu
└── QEMU reset_pmcr_el0 = 0x41013000（A57 基础值）

关键 PMU 寄存器
├── PMCR_EL0：控制/配置
│   ├── [0] E：使能所有计数器
│   ├── [1] P：复位事件计数器
│   ├── [2] C：复位周期计数器
│   ├── [3] D：禁用周期计数器
│   ├── [4] X：导出事件
│   ├── [5] DP：PMCR_EL0.DP 位
│   ├── [6] LC：长周期计数
│   ├── [7] LP：长事件计数
│   ├── [15:11] N：计数器数量 - 1（7 个计数器 → N=6）
│   └── [31:24] IMP：实现者
├── PMCNTENSET_EL0 / PMCNTENCLR_EL0：计数器使能置位/清除
├── PMOVSSET_EL0 / PMOVSCLR_EL0：计数器溢出标志置位/清除
├── PMINTENSET_EL1 / PMINTENCLR_EL1：溢出中断使能
├── PMSELR_EL0：选择事件计数器（0..6）
├── PMXEVTYPER_EL0：选择计数器的事件类型
├── PMXEVCNTR_EL0：选择计数器的计数值
├── PMCCNTR_EL0：周期计数器
├── PMUSERENR_EL0：EL0 访问 PMU 权限
└── PMMIR_EL1：PMU 实现信息（计数器位宽等）
```

### 2.7 QEMU 中 CPU 状态结构

```text
CPUARMState（target/arm/cpu.h: struct CPUArchState）
├── 通用寄存器
│   ├── uint32_t regs[16]              # AArch32 当前模式寄存器
│   ├── uint64_t xregs[32]             # AArch64 X0..X30 + SP/XZR
│   ├── uint64_t pc                    # PC
│   └── uint64_t pstate                # PSTATE（SPSR 格式）
├── 执行状态
│   ├── bool aarch64                   # 1=AArch64；PSTATE.nRW 的反值
│   ├── bool thumb
│   ├── uint64_t daif                  # DAIF 屏蔽位
│   ├── uint64_t svcr                  # PSTATE.{SM,ZA}
│   └── uint32_t btype                 # BTI 分支类型
├── 异常状态
│   ├── uint64_t elr_el[4]             # ELR_EL1..EL3
│   ├── uint64_t sp_el[4]              # SP_EL0..EL3
│   └── uint64_t banked_spsr[8] / banked_r13/r14[8]（AArch32 bank）
├── CP15/系统寄存器
│   ├── sctlr_el[4]                    # SCTLR_EL1..EL3
│   ├── sctlr2_el[4]
│   ├── cpacr_el1                      # CPACR_EL1
│   ├── cptr_el[4]                     # CPTR_EL2/EL3
│   ├── ttbr0_el[4] / ttbr1_el[4]      # TTBR0/1_EL1..EL3
│   ├── tcr_el[4] / tcr2_el[3]         # TCR_EL1..EL3 / TCR2_EL1/2
│   ├── mair_el[4]                     # MAIR_EL1..EL3
│   ├── vbar_el[4]                     # VBAR_EL1..EL3
│   ├── tpidr_el[4] / tpidrro_el[1]    # TPIDR_EL0/1/2/3, TPIDRRO_EL0
│   ├── hcr_el2 / scr_el3              # 虚拟化/安全配置（guest 不暴露）
│   ├── c9_pmcr                        # PMCR_EL0
│   ├── mdscr_el1                      # MDSCR_EL1
│   └── c14_cntfrq                     # CNTFRQ_EL0
├── 定时器
│   ├── ARMGenericTimer c14_timer[NUM_GTIMERS]  # CNTP/CNTV/CNTHP/CNTHV...
│   └── NUM_GTIMERS（QEMU 定义）
├── 浮点/SVE/SME
│   ├── vfp 状态（FPCR/FPSR/V0..V31）
│   ├── SVE Z/P 寄存器状态
│   └── SME ZA 状态
└── 其他：exception、spsr、uncached_cpsr、hflags、CPUARMTBFlags 等

ArchCPU（target/arm/cpu.h: struct ArchCPU）
├── CPUState parent_obj
├── CPUARMState env
├── GHashTable *cp_regs
├── QEMUTimer *gt_timer[NUM_GTIMERS]     # 每个 generic timer 的 QEMU 定时器
├── QEMUTimer *pmu_timer                 # PMU 溢出定时器
├── QEMUTimer *wfxt_timer                # WFxT 超时定时器
├── qemu_irq gt_timer_outputs[NUM_GTIMERS]
├── qemu_irq gicv3_maintenance_interrupt
├── qemu_irq pmu_interrupt
├── const char *dtb_compatible           # "arm,cortex-a57"
├── uint32_t psci_version                # 0x00010001（PSCI 1.1）
├── ARMPSCIState power_state
├── bool has_el2 / has_el3 / has_pmu / has_vfp / has_neon
├── uint32_t psci_conduit                # 0=disabled,1=smc,2=hvc
├── uint64_t gt_cntfrq_hz                # 1,000,000,000
├── uint64_t reset_pmcr_el0              # 0x41013000
├── ARMISARegisters isar                 # idregs[ID_AA64*...] / feature 位图
└── 其他 KVM/迁移/调试字段
```

## 3. 中断控制器与定时器

### 3.1 GIC 版本选择：实际为 GICv2（不是 GICv3）

```text
QEMU 选择逻辑（hw/arm/virt.c: virt_instance_init / finalize_gic_version / create_gic）
├── vms->gic_version = VIRT_GIC_VERSION_NOSEL
├── max_cpus = 1（-smp 1）
├── TCG 支持：GICv2（始终）+ GICv3（模块存在时）
├── finalize_gic_version_do(NOSEL)
│   └── 若支持 GICv2 且 max_cpus <= GIC_NCPU(8) → 选择 VIRT_GIC_VERSION_2
├── create_gic(revision=2)
│   ├── gictype = "arm-gic"（TYPE_ARM_GIC）
│   ├── num-cpu = 1
│   ├── num-irq = NUM_IRQS + 32 = 256 + 32 = 288
│   ├── has-security-extensions = vms->secure = false
│   ├── 映射 GICD 0x0800_0000 / 0x1_0000
│   ├── 映射 GICC 0x0801_0000 / 0x1_0000
│   └── GICv2 分支 → create_v2m(vms)
│       ├── base-spi = irqmap[VIRT_GIC_V2M] = 48
│       ├── num-spi = NUM_GICV2M_SPIS = 64
│       └── 映射 GICv2m 0x0802_0000 / 0x1000
└── 实际证据
    ├── FDT /intc@8000000 compatible = "arm,cortex-a15-gic"
    ├── FDT 子节点 /intc/v2m@8020000 compatible = "arm,gic-v2m-frame"
    ├── ACPI MADT GICD version = 2
    ├── dmesg: Root IRQ handler: gic_handle_irq
    └── dmesg: GICv2m: ACPI overriding V2M MSI_TYPER (base:80, num:64)
```

### 3.2 GIC Distributor（GICD）

```text
GICD 寄存器映射（GICD base = 0x0800_0000；QEMU hw/intc/arm_gic.c）
├── 0x0000 GICD_CTLR       distributor 控制
│   ├── [0] EnableGrp0
│   ├── [1] EnableGrp1
│   └── 无 security extensions：QEMU 仅保留 EN_GRP0/EN_GRP1；Linux 写 1
├── 0x0004 GICD_TYPER     类型
│   ├── [4:0] ITLinesNumber = (num_irq/32)-1 = 8 → 9*32=288 个中断
│   ├── [7:5] CPUNumber = num_cpu-1 = 0
│   ├── [9]   SecurityExtn = 0
│   └── 实际值（源码推导）：0x0000_0008
├── 0x0008 GICD_IIDR      实现者 ID
│   └── QEMU 返回 byte0=0x3b、byte1=0x04、byte2/3=0 → 0x0000_043B
├── 0x0080 GICD_IGROUP    中断分组（每 bit 一个 IRQ；GICv2 有 groups）
├── 0x0100 GICD_ISENABLER 使能置位（每 bit 一个 IRQ；写 1 使能）
├── 0x0180 GICD_ICENABLER 使能清除（写 1 禁用）
├── 0x0200 GICD_ISPENDR   挂起置位（写 1 置 pending）
├── 0x0280 GICD_ICPENDR   挂起清除（写 1 清 pending）
├── 0x0300 GICD_ISACTIVER 激活置位
├── 0x0380 GICD_ICACTIVER 激活清除
├── 0x0400 GICD_IPRIORITYR 优先级（每 IRQ 1 字节，0x00..0xFF；QEMU 实现 8 bit）
├── 0x0800 GICD_ITARGETSR  目标 CPU（单 CPU 时 QEMU 读 RAZ/WI）
├── 0x0C00 GICD_ICFGR      触发配置（每 IRQ 2 bit）
│   ├── bit[2n]   model（QEMU 仅 11MPCore 使用）
│   └── bit[2n+1] edge：0=level，1=edge（Linux gic_configure_irq 写此位）
├── 0x0F00 GICD_SGIR       软件生成 SGI
│   ├── [25:24] TargetListFilter
│   ├── [23:16] CPUTargetList
│   └── [3:0]   SGIINTID
├── 0x0F10 GICD_CPENDSGIRn SGI pending 清除（每 CPU 4 字节）
├── 0x0F20 GICD_SPENDSGIRn SGI pending 置位
└── 0x0FD0..0x0FFC GICD_ID  PrimeCell/实现 ID（QEMU GICv2 表）
```

```text
GICD 实际配置/初始化（Linux drivers/irqchip/irq-gic.c）
├── gic_dist_init()
│   ├── 写 GICD_CTLR = GICD_DISABLE (0)
│   ├── 对 SPI 32..287 写 GICD_ITARGETSR = cpumask（单 CPU 时为 0x01010101）
│   ├── gic_dist_config(base, gic_irqs=288, GICD_INT_DEF_PRI=0xA0)
│   │   ├── 对每个 16 个 SPI 写 GICD_ICFGR = 0（level）
│   │   ├── 对每个 4 个 SPI 写 GICD_IPRIORITYR = 0xA0A0A0A0
│   │   └── 清 GICD_ICACTIVER / GICD_ICENABLER（SPI）
│   └── 写 GICD_CTLR = GICD_ENABLE (1)
├── 每个外设 request_irq 时：
│   ├── gic_configure_irq(hwirq, type, GICD_ICFGR)：按 FDT/ACPI flags 设置 level/edge
│   ├── gic_irq_unmask → 写 GICD_ISENABLER 对应 bit
│   └── gic_irq_mask   → 写 GICD_ICENABLER 对应 bit
└── 实际 L4 中断类型（/proc/interrupts）
    ├── arch_timer / uart-pl011 / arm-pmu：Level
    ├── ACPI:Ged：Edge
    └── GICv2m MSI（virtio0/1）：Edge
```

### 3.3 GIC CPU Interface（GICC）

```text
GICC 寄存器映射（GICC base = 0x0801_0000；GICv2 无 virt 扩展）
├── 0x0000 GICC_CTLR        CPU interface 控制
│   ├── [0] EnableGrp0
│   ├── [1] EnableGrp1
│   ├── [2] AckCtl
│   ├── [3] FIQEn
│   ├── [4] CBPR
│   └── [9] EOImodeNS（EOI 分离模式）
├── 0x0004 GICC_PMR         优先级屏蔽（Linux 写 0xF0）
├── 0x0008 GICC_BPR         二进制点（group priority）
├── 0x000C GICC_IAR         中断应答（读）
│   ├── [9:0]  INTID（0..287；1023=spurious）
│   └── 读 IAR 会标记 active、清 pending
├── 0x0010 GICC_EOIR        中断结束（写 INTID）
├── 0x0014 GICC_RPR         运行优先级（读）
├── 0x0018 GICC_HPPIR       最高优先级 pending 中断（读）
├── 0x001C GICC_ABPR        别名二进制点
├── 0x00D0..0x00DC GICC_APR0..3  活动优先级
├── 0x00E0..0x00EC GICC_NSAPR0..3 非安全活动优先级（无 security 时 RAZ/WI）
├── 0x00FC GICC_IIDR        实现者 ID：QEMU 返回 (revision<<16)|0x43b = 0x0002_043B
└── 0x1000 GICC_DIR         中断去激活（EOImode=1 时使用）
    └── QEMU 对未实现偏移（如 AIAR/AEOIR/AHPPIR）默认读 0/写忽略并记录 guest error

Linux GICv2 初始化（drivers/irqchip/irq-gic.c）
├── gic_cpu_init()
│   ├── gic_cpu_config(dist_base, 32, 0xA0)：配置 PPI/SGI 优先级
│   ├── 写 GICC_PMR = 0xF0（GICC_INT_PRI_THRESHOLD）
│   └── gic_cpu_if_up()
│       ├── 检查 GICC_IIDR（gic_check_gicv2: (val & 0xff0fff)==0x02043B）
│       ├── 清 GICC_APR0..3
│       ├── 保留 bypass 位，写 GICC_CTLR = bypass | mode | GICC_ENABLE
│       └── mode 可能含 GICC_CTLR_EOImodeNS（bit9），由 supports_deactivate_key 决定
└── 中断处理
    ├── CPU IRQ 异常 → `gic_handle_irq`
    ├── 读 GICC_IAR → intid = irqstat & 0x3ff
    ├── 若 intid >= 1020 → spurious 处理
    ├── generic_handle_domain_irq(gic->domain, intid)
    ├── 设备 handler 执行
    └── 写 GICC_EOIR = irqstat（或 EOImode=1 时写 EOIR 后再写 DIR）
```

```text
QEMU GICState（include/hw/intc/arm_gic_common.h: struct GICState）
├── SysBusDevice parent_obj
├── qemu_irq parent_irq[GIC_NCPU] / parent_fiq / parent_virq / parent_vfiq
├── qemu_irq parent_nmi / parent_vnmi / maintenance_irq
├── uint32_t ctlr                         # GICD_CTLR
├── uint32_t cpu_ctlr[GIC_NCPU_VCPU]      # GICC_CTLR
├── gic_irq_state irq_state[GIC_MAXIRQ]   # 每 IRQ 状态位（enabled/pending/active/level/edge/group）
├── uint8_t irq_target[GIC_MAXIRQ]        # SPI 目标 CPU
├── uint8_t priority1[GIC_INTERNAL][GIC_NCPU]  # SGI/PPI 优先级（按 CPU bank）
├── uint8_t priority2[GIC_MAXIRQ-GIC_INTERNAL] # SPI 优先级
├── uint8_t sgi_pending[GIC_NR_SGIS][GIC_NCPU]
├── uint16_t priority_mask[GIC_NCPU_VCPU] # GICC_PMR
├── uint16_t running_priority[GIC_NCPU_VCPU]
├── uint16_t current_pending[GIC_NCPU_VCPU]
├── uint32_t n_prio_bits                  # 8（QEMU GICv2）
├── uint8_t bpr[GIC_NCPU_VCPU] / abpr[GIC_NCPU_VCPU]
├── uint32_t apr[GIC_NR_APRS][GIC_NCPU] / nsapr
├── uint32_t h_hcr / h_misr / h_lr / h_apr（虚拟接口；virt_extn=false 未用）
├── uint32_t num_lrs
├── uint32_t num_cpu                      # 1
├── uint32_t first_cpu_index
├── MemoryRegion iomem                    # distributor
├── MemoryRegion cpuiomem[GIC_NCPU+1]    # CPU interfaces
├── uint32_t num_irq                      # 288
├── uint32_t revision                     # 2
├── bool security_extn                    # false
├── bool virt_extn                        # false
└── 其他迁移/设备字段
```

### 3.4 GICv2m（MSI frame）

```text
GICv2m 参数与地址（hw/arm/virt.c: create_v2m + hw/intc/arm_gicv2m.c）
├── 帧基址：0x0802_0000 / 0x1000
├── base-spi = 48（QEMU irqmap 的 SPI 号）
├── num-spi = 64（GICV2M_NUM_SPI_MAX=128，本机 64）
├── 对外 SPI：48+32=80 .. 80+64-1=143
├── 状态结构 ARMGICv2mState
│   ├── SysBusDevice parent_obj
│   ├── MemoryRegion iomem
│   ├── qemu_irq spi[128]
│   ├── uint32_t base_spi = 48
│   └── uint32_t num_spi = 64
└── 每个 MSI SPI 连接到 GIC 输入：`qdev_get_gpio_in(vms->gic, 48 + i)`
    └── GIC 输入 48+i 对应 SPI 48+i（INTID 80+i）

GICv2m 寄存器（仅 4 字节访问；little-endian）
├── 0x008 V2M_MSI_TYPER（读）
│   ├── [25:16] lowest SPI = base_spi + 32 = 80
│   ├── [9:0]   num SPI = 64
│   └── 实际读值（源码计算）：(80<<16)|64 = 0x0050_0040
├── 0x040 V2M_MSI_SETSPI_NS（写）
│   ├── 写值 [9:0] = SPI 号（80..143）
│   ├── QEMU: spi = (value & 0x3ff) - (base_spi + 32)
│   └── 若 0 <= spi < num_spi → 触发 spi[spi] 对应的 GIC SPI
├── 0xFCC V2M_MSI_IIDR（读）
│   └── QEMU: PRODUCT_ID_QEMU(0x51) << 20 = 0x0510_0000
└── 0xFD0..0xFFC V2M_IIDR0..11（读）
    └── QEMU 未实现可选 ID 寄存器，全部返回 0

MSI 消息格式（Linux drivers/irqchip/irq-gic-v2m.c）
├── 地址：frame_base + V2M_MSI_SETSPI_NS = 0x0802_0040
├── 数据：SPI 号（80..143）
├── Linux 分配：
│   ├── v2m->spi_start = 80（ACPI MADT MSI frame override）
│   ├── v2m->nr_spis = 64
│   ├── bitmap 从 0 分配连续 nr_irqs
│   └── gicv2m_irq_gic_domain_alloc() 把父 GIC 中断配置为 edge rising
└── 实际内核日志
    ├── "GICv2m: ACPI overriding V2M MSI_TYPER (base:80, num:64)"
    ├── "GICv2m: range[mem 0x08020000-0x08020fff], SPI[80:143]"
    └── /proc/interrupts 中 5 个 MSI-X 向量（IRQ 50..54）
```

### 3.5 FDT 与 ACPI 中的 GIC/定时器节点

```text
FDT 实际节点（通过 `-machine virt,dumpdtb=$TMP_ROOT/aarch64-virt-fw.dtb` + pflash 导出）
├── /intc@8000000
│   ├── compatible = "arm,cortex-a15-gic"
│   ├── #interrupt-cells = <3>
│   ├── interrupt-controller
│   ├── #address-cells = <2>, #size-cells = <2>
│   ├── reg = <0x00 0x08000000 0x00 0x10000
│   │          0x00 0x08010000 0x00 0x10000>
│   ├── phandle = <0x8002>
│   └── v2m@8020000
│       ├── compatible = "arm,gic-v2m-frame"
│       ├── msi-controller
│       ├── reg = <0x00 0x08020000 0x00 0x1000>
│       └── phandle = <0x8003>
├── /timer
│   ├── compatible = "arm,armv8-timer", "arm,armv7-timer"
│   ├── always-on
│   └── interrupts = <1 13 0x104 1 14 0x104 1 11 0x104 1 10 0x104>
└── /pmu
    ├── compatible = "arm,armv8-pmuv3"
    └── interrupts = <1 7 0x104>

ACPI MADT 实际子表（APIC @0x5CB43C98，长度 0xAC，rev 4）
├── Header（36 B）：sig "APIC", len 0xAC, rev 4, checksum 0x47,
│                  OEM "BOCHS ", OEM table "BXPC    ", OEM rev 1,
│                  creator "BXPC", creator rev 1
├── Local Interrupt Controller Address = 0
├── Flags = 0
├── Type 0x0C GIC Distributor（长度 24）
│   ├── GIC ID = 0
│   ├── Physical Base = 0x0800_0000
│   ├── Global IRQ Base = 0
│   ├── GIC Version = 2
│   └── Reserved = 0
├── Type 0x0B GIC CPU Interface（长度 80）
│   ├── CPU Interface Number = 0
│   ├── ACPI Processor UID = 0
│   ├── Flags = 1（Enabled）
│   ├── Parking Protocol Version = 0
│   ├── Performance Interrupt GSIV = 23
│   ├── Parked Address = 0
│   ├── Physical Base Address = 0x0801_0000
│   ├── GICV = 0x0804_0000（memmap 值；EL2 关闭，guest 不访问）
│   ├── GICH = 0x0803_0000（memmap 值；EL2 关闭，guest 不访问）
│   ├── VGIC Maintenance IRQ = 0
│   ├── GICR Base = 0
│   ├── MPIDR = 0
│   ├── Efficiency Class = 0
│   └── Reserved = 0
└── Type 0x0D GIC MSI Frame（长度 24）
    ├── MSI Frame ID = 0
    ├── Physical Base = 0x0802_0000
    ├── Flags = 1（ACPI_MADT_OVERRIDE_SPI_VALUES）
    ├── SPI Count = 64
    └── SPI Base = 80

ACPI GTDT 实际子表（GTDT @0x5CB43E18，长度 0x68，rev 3）
├── CntControlBase = 0xFFFF_FFFF_FFFF_FFFF（未实现）
├── Reserved = 0
├── Secure EL1 timer GSIV = 29, flags = 0
├── Non-secure EL1 timer GSIV = 30, flags = 4（Always-on）
├── Virtual timer GSIV = 27, flags = 0
├── Non-secure EL2 timer GSIV = 26, flags = 0
├── CntReadBase = 0xFFFF_FFFF_FFFF_FFFF（未实现）
├── Platform Timer Count = 0, Offset = 0
└── Virtual EL2 Timer GSIV = 0, flags = 0
```

### 3.6 GICv2 编程序列（Linux 实际启动）

```text
1. 发现 GIC
   ├── ACPI 路径：解析 MADT（APIC）GICD/GICC/MSI Frame
   │   ├── gic_acpi_init()（IRQCHIP_ACPI_DECLARE）
   │   ├── 读取 GICD/GICC 地址、版本 2、CPU 接口 0
   │   └── 读取 MSI frame 0x0802_0000 / SPI base 80 / count 64
   └── DT 路径（备用）：/intc@8000000 compatible arm,cortex-a15-gic
2. 初始化 GICv2 distributor
   ├── gic_dist_init()
   │   ├── 写 GICD_CTLR = 0
   │   ├── 设置 SPI target = CPU0
   │   ├── 配置所有 SPI 为 level、优先级 0xA0
   │   ├── 清 active/enable
   │   └── 写 GICD_CTLR = 1
3. 初始化 GICv2 CPU interface
   ├── gic_cpu_init()
   │   ├── 配置 PPI/SGI 优先级 0xA0
   │   ├── 写 GICC_PMR = 0xF0
   │   └── 写 GICC_CTLR = 1（+ 可选 EOImodeNS）
4. 初始化 GICv2m
   ├── gicv2m_init_one()
   │   ├── ioremap 0x0802_0000 / 0x1000
   │   ├── ACPI override → spi_start=80, nr_spis=64
   │   ├── 读 V2M_MSI_IIDR=0x0510_0000（非 XGENE/BCM，无 quirk）
   │   ├── 创建 MSI parent irq domain
   │   └── 日志 range SPI[80:143]
5. 外设请求中断
   ├── 设备驱动 request_irq() → GIC irq_domain_alloc
   ├── 对 SPI：写 GICD_ICFGR 设置 level/edge；写 GICD_IPRIORITYR；写 GICD_ISENABLER
   ├── 对 PPI：写 GICD_IPRIORITYR；写 GICD_ISENABLER（banked）
   └── 对 MSI-X：PCI MSI-X 表写入 addr=0x0802_0040, data=SPI 号
6. 中断到达
   ├── GIC 拉高 CPU IRQ → EL1 IRQ 异常 → gic_handle_irq
   ├── 读 GICC_IAR → INTID
   ├── generic_handle_domain_irq → 设备 handler
   └── 写 GICC_EOIR（或 EOImode 分离：EOIR + DIR）
7. MSI 到达
   ├── 设备向 0x0802_0040 写 SPI 号
   ├── GICv2m 触发对应 SPI（80..143）
   ├── GIC 按普通 SPI 处理（edge）
   └── 进入相同 gic_handle_irq 路径
```

## 4. 固件存储与配置设备

### 4.1 pflash CFI01（QEMU hw/block/pflash_cfi01.c + hw/arm/virt.c）

```text
QEMU 创建参数（hw/arm/virt.c: virt_flash_create1 / virt_flash_map1）
├── 类型：TYPE_PFLASH_CFI01 "cfi.pflash01"
├── sector-length = VIRT_FLASH_SECTOR_SIZE = 256 KiB = 0x40000
├── width = 4（bank 宽度 4 字节）
├── device-width = 2（单设备 2 字节）
├── big-endian = false（little-endian）
├── id0 = 0x89, id1 = 0x18, id2 = 0x00, id3 = 0x00
├── num-blocks = size / sector-length
│   ├── flash0：base 0x0000_0000，size 64 MiB → 64 MiB / 256 KiB = 256 块
│   └── flash1：base 0x0400_0000，size 64 MiB → 256 块
├── 映射方式：memory_region_init_rom_device（MMIO 读 array / 写命令）
└── 属性名：virt.flash0 / pflash0，virt.flash1 / pflash1

PFlashCFI01 状态结构（hw/block/pflash_cfi01.c: struct PFlashCFI01）
├── BlockBackend *blk
├── uint32_t nb_blocs                 # 256
├── uint64_t sector_len               # 0x40000
├── uint8_t bank_width                # 4
├── uint8_t device_width              # 2
├── uint8_t max_device_width
├── uint32_t features                 # PFLASH_BE=0, PFLASH_SECURE=1
├── uint8_t wcycle                    # 命令周期计数：0=read array
├── bool ro                           # flash0=true（只读），flash1=false
├── uint8_t cmd                       # 当前命令
├── uint8_t status                    # 状态寄存器（0x80=Ready）
├── uint16_t ident0..3                # 0x89,0x18,0x00,0x00
├── uint8_t cfi_table[0x52]           # CFI 查询表
├── uint64_t counter                  # 写缓冲计数
├── uint32_t writeblock_size          # 4096
├── MemoryRegion mem
├── char *name
├── void *storage
├── VMChangeStateEntry *vmstate
├── bool old_multiple_chip_handling   # false
├── unsigned char *blk_bytes          # 写缓冲
└── uint32_t blk_offset               # 写缓冲偏移（-1 表示未使用）
```

```text
CFI 查询表实际值（本机参数：64 MiB、256 块、sector=256 KiB、width=4、device-width=2）
├── 计算（pflash_cfi01_fill_cfi_table）
│   ├── num_devices = bank_width / device_width = 4 / 2 = 2
│   ├── blocks_per_device = nb_blocs = 256
│   ├── sector_len_per_device = sector_len / num_devices = 256 KiB / 2 = 128 KiB
│   ├── device_len = 128 KiB * 256 = 32 MiB = 0x0200_0000
│   ├── cfi[0x27] = ctz32(device_len) = 25 = 0x19
│   └── writeblock_size = (1 << 0x0B) * 2 = 0x800 * 2 = 0x1000（4096）
├── cfi[0x10..0x12] = 'Q','R','Y'
├── cfi[0x13..0x14] = 0x01,0x00（Intel 命令集）
├── cfi[0x15..0x16] = 0x31,0x00（主扩展表地址）
├── cfi[0x1B..0x1C] = 0x45,0x55（Vcc 范围）
├── cfi[0x20..0x26] = 超时字段（0x00..0x04 等）
├── cfi[0x27] = 0x19（32 MiB 单设备容量）
├── cfi[0x28..0x29] = 0x02,0x00（8/16 位接口）
├── cfi[0x2A] = 0x0B（最大多字节写：2^11 字节；bank_width!=1）
├── cfi[0x2C] = 0x01（1 个擦除块区域）
├── cfi[0x2D..0x2E] = 0xFF,0x00（blocks_per_device-1=255）
├── cfi[0x2F..0x30] = 0x00,0x02（sector_len_per_device=0x20000）
└── cfi[0x31..0x35] = 'P','R','I','1','0'
```

```text
pflash 命令集（pflash_write 状态机；cmd=value 低 8 位）
├── 0x00  → read array（QEMU 模型复位值）
├── 0x10 / 0x40  单字节编程（第二周期写数据）
├── 0x20 / 0x28  块擦除（第二周期 0xD0 确认；擦除 256 KiB sector 为 0xFF）
├── 0x50  清 status 位（回 read array）
├── 0x60  块加锁/解锁（0xD0/0x01 确认）
├── 0x70  读状态寄存器
├── 0x90  读设备 ID（ident0..3）
├── 0x98  CFI 查询（返回 cfi_table）
├── 0xE8  写缓冲区（先写计数，再写数据，最后 0xD0 确认）
├── 0xF0  探测 AMD flash（回 read array）
└── 0xFF  读数组（read array）
状态寄存器位（status）
├── 0x80  Ready（编程/擦除完成）
├── 0x20  Block erase error
└── 0x10  Programming error

本机 pflash0 实际内容（fw-code.fd 实测）
├── 大小 67,108,864 B（64 MiB）
├── 首 4 字节：00 04 00 14（小端 u32 = 0x14000400，ARM64 `B +0x1000`）
├── FV 起始：0x0000_1000
├── FV 长度：0x001F_F000（2 MiB - 4 KiB）
├── FV 属性：0x000C_FEFF
├── FV HeaderLength：0x48（72）
├── FV Checksum：0x656E
├── `_FVH` 签名位置：0x0000_1028
└── 说明：AAVMF 代码从 pflash0 0x0 开始执行，首指令跳过 0x1000 的 FV 头/前导区。

本机 pflash1 实际内容（fw-vars.fd 实测）
├── 模板：vendor/firmware/edk2-arm-vars.fd（64 MiB），脚本 truncate 清零
├── 启动前：全 0（无默认 BootOrder）
├── AAVMF 首次启动写入 NVRAM 后（运行时副本 `$TMP_ROOT/aarch64-efivars.fd` 实测）
│   ├── 大小 67,108,864 B
│   ├── FV 起始：0x0000_0000
│   ├── FV 长度：0x000C_0000（768 KiB）
│   ├── FV 属性：0x0000_0E36
│   ├── FV HeaderLength：0x48
│   ├── FV Checksum：0xF8F8
│   └── `_FVH` 签名位置：0x0000_0028
└── 说明：EDK2 VariableRuntimeDxe/FaultTolerantWriteDxe 运行期把变量存储格式化为 FV。

FDT 实际节点（/flash@0）
├── compatible = "cfi-flash"
├── reg = <0x00 0x00000000 0x00 0x04000000
│          0x00 0x04000000 0x00 0x04000000>
│   ├── bank0：0x0000_0000 / 64 MiB（pflash0）
│   └── bank1：0x0400_0000 / 64 MiB（pflash1）
└── bank-width = <4>

使用方
├── AAVMF（EDK2）从 pflash0 执行，读写 pflash1 变量
├── GRUB/内核不直接把 pflash 当根盘
└── Linux 内核：CONFIG_MTD/CFI 驱动可用，但 ACPI 路径下无 pflash ACPI 设备，
    DSDT 未生成 FLS0/FLS1（vmc->acpi_expose_flash=false），根盘来自 virtio-blk。
```

### 4.2 fw_cfg（QEMU hw/nvram/fw_cfg.c + include/standard-headers/linux/qemu_fw_cfg.h）

```text
MMIO 布局（hw/arm/virt.c: create_fw_cfg）
├── fw_cfg_init_mem_wide(ctl_addr = base+8 = 0x0902_0008,
│                         data_addr = base = 0x0902_0000,
│                         data_width = 8,
│                         dma_addr = base+16 = 0x0902_0010,
│                         dma_as = &address_space_memory)
├── 0x0902_0000 .. 0x0902_0007  DATA 端口（8 字节宽；MemoryRegion BIG_ENDIAN）
│   └── 可按 1/2/4/8 字节读/写（wide data ops 最大 8 字节）
├── 0x0902_0008 .. 0x0902_0009  CTL 端口（2 字节写，BIG_ENDIAN）：写 selector
└── 0x0902_0010 .. 0x0902_0017  DMA 端口（8 字节，BIG_ENDIAN）
    ├── 读：返回 FW_CFG_DMA_SIGNATURE = 0x51454d5520434647（"QEMU CFG"）
    └── 写：guest 物理地址，读取 FWCfgDmaAccess 并执行传输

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
├── uint32_t count (BE)
└── f[count]：
    ├── uint32_t size（BE）
    ├── uint16_t select（BE，= FW_CFG_FILE_FIRST(0x20)+index）
    ├── uint16_t reserved
    └── char name[56]（NUL 结尾）

Selector 常量（qemu_fw_cfg.h）
├── 0x00 FW_CFG_SIGNATURE      "QEMU" 签名
├── 0x01 FW_CFG_ID             version/DMA 能力（bit0 VERSION, bit1 DMA）
├── 0x02 FW_CFG_UUID           16 字节 UUID
├── 0x03 FW_CFG_RAM_SIZE       （本机未由 virt 添加）
├── 0x04 FW_CFG_NOGRAPHIC      1 = 无图形
├── 0x05 FW_CFG_NB_CPUS        u16（本机 1；create_fw_cfg 添加）
├── 0x0E FW_CFG_BOOT_MENU      1 = 显示启动菜单
├── 0x19 FW_CFG_FILE_DIR       文件目录（FWCfgFiles）
├── 0x20+ FW_CFG_FILE_FIRST    文件条目
└── 0x4000 WRITE 通道前缀、0x8000 ARCH 局部前缀、0xFFFF INVALID

本场景 QEMU 添加的条目（源码/日志）
├── 标量
│   ├── 0x00 SIGNATURE = "QEMU"
│   ├── 0x01 ID = FW_CFG_VERSION | FW_CFG_VERSION_DMA = 0x03
│   ├── 0x02 UUID = qemu_uuid
│   ├── 0x04 NOGRAPHIC = 1（-display none）
│   ├── 0x05 NB_CPUS = 1（-smp 1）
│   └── 0x0E BOOT_MENU = 0（默认）
├── 文件（按文件名排序的目录项）
│   ├── etc/acpi/rsdp                  # ACPI RSDP blob
│   ├── etc/acpi/tables                # 所有 ACPI 表 blob（BIOS linker 操作对象）
│   ├── etc/boot-fail-wait             # 4 字节（默认 0xFFFFFFFF）
│   ├── etc/smbios/smbios-anchor       # SMBIOS 3.0 入口锚点
│   ├── etc/smbios/smbios-tables       # SMBIOS 结构表
│   └── etc/table-loader               # BIOS linker 命令流（alloc/pointer/checksum）
├── EDK2 启动日志（典型）
│   ├── Found FwCfg @ 0x09020008/0x09020000
│   ├── Found FwCfg DMA @ 0x09020010
│   ├── DetectSmbiosVersion: SMBIOS 3.x DocRev from QEMU: 0x00
│   ├── DetectSmbiosVersion: SMBIOS version from QEMU: 0x0300
│   └── InstallQemuFwCfgTables: installed 6 tables
└── Linux 驱动（drivers/firmware/qemu_fw_cfg.c）
    ├── 通过 ACPI 节点 "QEMU0002" 或 DT "qemu,fw-cfg-mmio" 发现
    ├── sysfs 导出 /sys/firmware/qemu_fw_cfg/by_name/...
    └── 本机 ACPI DSDT：FWCF（_HID="QEMU0002", _STA=0xB, _CCA=1）
        └── /proc/iomem: 09020000-09020017 : QEMU0002:00
```

### 4.3 platform-bus（可选设备容器）

```text
平台总线（hw/arm/virt.c: create_platform_bus；include/hw/core/platform-bus.h）
├── MMIO 基址：0x0C00_0000，大小 0x0200_0000（32 MiB）
├── IRQ：VIRT_PLATFORM_BUS_IRQ=112..175（QEMU SPI 号）→ GIC INTID 144..207
├── num_irqs = PLATFORM_BUS_NUM_IRQS = 64
├── mmio_size = 0x2000000
├── L4 场景：未挂 TPM/其他 sysbus 设备，仅保留区域
└── FDT 实际节点
    ├── /platform-bus@c000000
    ├── compatible = "qemu,platform", "simple-bus"
    ├── ranges = <0x0 0x0 0x0c000000 0x2000000>
    ├── #address-cells = <0x1>
    ├── #size-cells = <0x1>
    └── interrupt-parent = <0x8002>（GIC）
```

### 4.4 virtio-mmio 占位设备（32 槽，本场景为空）

```text
QEMU 创建（hw/arm/virt.c: create_virtio_devices）
├── 32 个 "virtio-mmio"（NUM_VIRTIO_TRANSPORTS=32）
├── base = 0x0A00_0000 + i*0x200（i=0..31）
├── size = 0x200（每槽 512 B）
├── IRQ = irqmap[VIRT_MMIO] + i = 16 + i（QEMU SPI 号）→ INTID 48 + i
└── 本场景未挂任何 -device virtio-mmio-* 后端 → device_id = 0（空槽）
    ├── 读 MAGIC(0x000)  = 0x74726976（"virt"）
    ├── 读 VERSION(0x004) = 2（modern；QEMU 默认 force-legacy=false）
    ├── 读 DEVICE_ID(0x008) = 0
    ├── 读 VENDOR_ID(0x00C) = 0x554D4551（"QEMU"）
    └── Linux virtio_mmio 驱动检查 DEVICE_ID==0 → 返回 -ENODEV，不注册设备
        └── 根盘来自 virtio-pci，不是 virtio-mmio

FDT 实际节点（32 个）
├── /virtio_mmio@a000000 .. @a003e00
├── compatible = "virtio,mmio"
├── reg = <0x00 (0x0A000000 + i*0x200) 0x00 0x200>
├── interrupts = <0x00 (16+i) 0x01>   # type=SPI, number=16+i, flags=edge
└── dma-coherent

ACPI DSDT 实际节点（32 个）
├── VR00 .. VR31
├── _HID = "LNRO0005"
├── _UID = 0..31
├── _CCA = 1
└── _CRS：memory32 0x0A00_0000 + i*0x200 / 0x200，interrupt (48+i) level high
    └── /proc/iomem: 0a000000-0a003fff : LNRO0005:00 .. LNRO0005:1f

virtio-mmio 寄存器映射（include/standard-headers/linux/virtio_mmio.h）
├── 0x000 MAGIC_VALUE（RO）
├── 0x004 VERSION（RO：1=legacy，2=modern）
├── 0x008 DEVICE_ID（RO）
├── 0x00C VENDOR_ID（RO）
├── 0x010 DEVICE_FEATURES（RO）
├── 0x014 DEVICE_FEATURES_SEL（WO）
├── 0x020 DRIVER_FEATURES（WO）
├── 0x024 DRIVER_FEATURES_SEL（WO）
├── 0x030 QUEUE_SEL（WO）
├── 0x034 QUEUE_NUM_MAX（RO）
├── 0x038 QUEUE_NUM（WO）
├── 0x044 QUEUE_READY（RW，modern）
├── 0x050 QUEUE_NOTIFY（WO）
├── 0x060 INTERRUPT_STATUS（RO）
├── 0x064 INTERRUPT_ACK（WO）
├── 0x070 STATUS（RW）
├── 0x080/0x084 QUEUE_DESC_LOW/HIGH
├── 0x090/0x094 QUEUE_AVAIL_LOW/HIGH
├── 0x0A0/0x0A4 QUEUE_USED_LOW/HIGH
├── 0x0FC CONFIG_GENERATION
└── 0x100.. CONFIG（设备特定）
```

## 5. 串口、RTC、ACPI GED、PSCI 与可选 GPIO

### 5.1 PL011 UART（QEMU hw/char/pl011.c + Linux drivers/tty/serial/amba-pl011.c）

```text
QEMU 创建（hw/arm/virt.c: create_uart）
├── 类型：TYPE_PL011 "pl011"（ARM PrimeCell PL011）
├── base = 0x0900_0000，size = 0x1000
├── IRQ = irqmap[VIRT_UART0] = 1（SPI 1）→ GIC INTID 33
├── chardev = serial_hd(0)（-serial stdio / 窗口模式 serhub）
├── 时钟：/apb-pclk fixed-clock 24,000,000 Hz（0x016E3600）
├── 连接：只连接 QEMU PL011 的 IRQ 0（combined UARTINTR）到 GIC
└── 其余 5 根独立 IRQ（RX/TX/RT/MS/E）未连接 GIC

FDT 实际节点（/pl011@9000000）
├── compatible = "arm,pl011", "arm,primecell"
├── reg = <0x00 0x09000000 0x00 0x1000>
├── interrupts = <0x00 0x01 0x04>   # SPI 1, Level High
├── clocks = <0x8000 0x8000>        # uartclk + apb_pclk（/apb-pclk）
├── clock-names = "uartclk", "apb_pclk"
├── /aliases/serial0 = "/pl011@9000000"
└── /chosen/stdout-path = "/pl011@9000000"

ACPI 实际描述
├── DSDT COM0
│   ├── _HID = "ARMH0011"
│   ├── _UID = 0
│   └── _CRS：memory32 0x0900_0000 / 0x1000（RW），interrupt 33（Level High）
├── SPCR @0x5CB43A18（rev 2，长度 0x50）
│   ├── interface_type = 3（ARM PL011 UART）
│   ├── serial_port GAS：space=SystemMemory, width=32, offset=0, size=3,
│   │                   address=0x0900_0000
│   ├── interrupt_type = 0x08（bit3 = ARM GIC）
│   ├── pc_interrupt = 0
│   ├── interrupt = 33
│   ├── baud_rate = 3（9600）
│   ├── parity = 0（No Parity）
│   ├── stop_bits = 1（1 Stop bit）
│   ├── flow_control = 2（RTS/CTS）
│   ├── terminal_type = 0（VT100）
│   ├── language = 0
│   └── pci_device_id/vendor_id = 0xFFFF（非 PCI）
├── DBG2 @0x5CB43A98（rev 0，长度 0x57）
│   ├── OffsetDbgDeviceInfo = 44, NumberDbgDeviceInfo = 1
│   ├── Port Type = 0x8000（Serial）
│   ├── Port Subtype = 3（ARM PL011 UART）
│   ├── BaseAddressRegister GAS = 0x0900_0000 / 0x1000
│   └── NamespaceString = "COM0\0"
└── 实际内核日志
    ├── "ACPI: SPCR: console: pl011,mmio32,0x9000000,9600"
    ├── "Serial: AMBA PL011 UART driver"
    └── "printk: console [ttyAMA0] enabled"

PL011 寄存器映射（QEMU pl011_read/write；offset >> 2 索引）
├── 0x000 UARTDR   数据寄存器（读 RX FIFO；写 TX FIFO；bit10=BE break）
├── 0x004 UARTRSR  接收状态（读）；UARTECR（写清错误）
├── 0x018 UARTFR   标志寄存器（只读）
│   ├── [8] RI     Ring Indicator（QEMU 扩展/PL011 FR 位）
│   ├── [7] TXFE   TX FIFO empty
│   ├── [6] RXFF   RX FIFO full
│   ├── [5] TXFF   TX FIFO full
│   ├── [4] RXFE   RX FIFO empty
│   ├── [3] BUSY   UART busy
│   ├── [2] DCD    Data Carrier Detect
│   ├── [1] DSR    Data Set Ready
│   └── [0] CTS    Clear To Send
├── 0x020 UARTILPR  IrDA 低功耗计数器（QEMU 仅存储）
├── 0x024 UARTIBRD  整数波特率分频（16 bit）
├── 0x028 UARTFBRD  小数波特率分频（6 bit）
├── 0x02C UARTLCR_H 线控制
│   ├── [0] BRK    发送 break
│   ├── [1] PEN    奇偶校验使能
│   ├── [2] EPS    偶校验选择
│   ├── [3] STP2   2 位停止位
│   ├── [4] FEN    FIFO 使能（切换时 QEMU 复位 RX/TX FIFO）
│   ├── [6:5] WLEN 字长（00=5,01=6,10=7,11=8）
│   └── [7] SPS    Stick parity
├── 0x030 UARTCR   控制
│   ├── [0] UARTEN UART 使能
│   ├── [7] LBE    回环使能
│   ├── [8] TXE    发送使能
│   ├── [9] RXE    接收使能
│   ├── [10] DTR   Data Terminal Ready
│   ├── [11] RTS   Request To Send
│   ├── [12] OUT1  输出 1
│   ├── [13] OUT2  输出 2
│   ├── [14] RTSEn RTS 硬件流控
│   └── [15] CTSEn CTS 硬件流控
├── 0x034 UARTIFLS FIFO 触发水位
│   ├── [2:0] TXIFLSEL
│   └── [5:3] RXIFLSEL
├── 0x038 UARTIMSC 中断屏蔽
│   ├── [0] RI, [1] CTS, [2] DCD, [3] DSR
│   ├── [4] RX, [5] TX, [6] RT
│   └── [7] FE, [8] PE, [9] BE, [10] OE
├── 0x03C UARTRIS  原始中断状态
├── 0x040 UARTMIS  屏蔽后中断状态（RIS & IMSC）
├── 0x044 UARTICR  中断清除（写 1 清对应位）
├── 0x048 UARTDMACR DMA 控制
│   ├── [0] RXDMAE
│   ├── [1] TXDMAE
│   └── [2] DMAONERR
└── 0xFE0..0xFFC PrimeCell ID（QEMU 返回 ARM PL011 ID）
    ├── 0xFE0 = 0x11, 0xFE4 = 0x10, 0xFE8 = 0x14, 0xFEC = 0x00
    └── 0xFF0 = 0x0D, 0xFF4 = 0xF0, 0xFF8 = 0x05, 0xFFC = 0xB1

PL011State（include/hw/char/pl011.h）
├── SysBusDevice parent_obj
├── MemoryRegion iomem
├── uint32_t flags                 # UARTFR
├── uint32_t lcr                   # UARTLCR_H
├── uint32_t rsr                   # UARTRSR
├── uint32_t cr                    # UARTCR
├── uint32_t dmacr                 # UARTDMACR
├── uint32_t int_enabled           # UARTIMSC
├── uint32_t int_level             # UARTRIS
├── uint32_t read_fifo[16]         # RX FIFO（PL011_FIFO_DEPTH=16）
├── uint32_t ilpr / ibrd / fbrd / ifl
├── int read_pos / read_count / read_trigger
├── CharFrontend chr
├── qemu_irq irq[6]                # combined/RX/TX/RT/MS/E
├── Clock *clk
├── bool migrate_clk
├── const unsigned char *id
└── uint8_t padding_for_rust[16]

Linux 驱动（drivers/tty/serial/amba-pl011.c + drivers/acpi/arm64/amba.c）
├── ACPI 匹配 ARMH0011（COM0），DT 匹配 arm,pl011
├── 通过 SPCR 提供 earlycon 参数（pl011,mmio32,0x9000000,9600）
├── 注册 ttyAMA0（amba-pl011 平台设备）
├── 使能 UART：UARTCR.UARTEN/TXE/RXE；配置 FIFO/LCR/波特率
├── 中断：只使用 combined IRQ 33；读 UARTMIS/UARTICR 处理
└── 实际 /proc/interrupts: 12: GIC-0 33 Level uart-pl011
```

### 5.2 PL031 RTC（QEMU hw/rtc/pl031.c + Linux rtc-efi/rtc-pl031）

```text
QEMU 创建（hw/arm/virt.c: create_rtc）
├── 类型：TYPE_PL031 "pl031"（ARM AMBA PrimeCell PL031）
├── base = 0x0901_0000，size = 0x1000
├── IRQ = irqmap[VIRT_RTC] = 2（SPI 2）→ GIC INTID 34
├── FDT /pl031@9010000
│   ├── compatible = "arm,pl031", "arm,primecell"
│   ├── reg = <0x00 0x09010000 0x00 0x1000>
│   ├── interrupts = <0x00 0x02 0x04>
│   └── clocks = <0x8000>（apb_pclk）
└── 注意：QEMU virt 在 UEFI + ACPI 场景下不生成 RTC ACPI 设备（见 DSDT 注释）

PL031 寄存器（QEMU pl031_read/write；4 字节）
├── 0x00 RTCDR   数据读寄存器（当前计数；读返回 tick_offset + now）
├── 0x04 RTCMR   匹配寄存器（alarm match）
├── 0x08 RTCLR   数据加载寄存器（写设置当前时间并重算 alarm）
├── 0x0C RTCCR   控制寄存器（QEMU 永远读 1；写忽略）
├── 0x10 RTCIMSC 中断屏蔽置位（bit0）
├── 0x14 RTCRIS  原始中断状态（bit0）
├── 0x18 RTCMIS  屏蔽后中断状态（IS & IM）
├── 0x1C RTCICR  中断清除（写 1 清 bit0）
└── 0xFE0..0xFFC PrimeCell ID
    ├── 0xFE0=0x31, 0xFE4=0x10, 0xFE8=0x14, 0xFEC=0x00
    └── 0xFF0=0x0D, 0xFF4=0xF0, 0xFF8=0x05, 0xFFC=0xB1

PL031State（include/hw/rtc/pl031.h）
├── SysBusDevice parent_obj
├── MemoryRegion iomem
├── QEMUTimer *timer
├── qemu_irq irq
├── uint32_t tick_offset_vmstate
├── uint32_t tick_offset
├── bool tick_offset_migrated / migrate_tick_offset
├── uint32_t mr     # match
├── uint32_t lr     # load
├── uint32_t cr     # control
├── uint32_t im     # interrupt mask
└── uint32_t is     # raw interrupt status

Linux 实际路径（L4 实测）
├── DSDT 无 RTC 设备（QEMU 注释：UEFI 拥有 RTC 硬件，ACPI 不生成 RTC 设备）
├── 内核配置：CONFIG_RTC_DRV_EFI=y、CONFIG_RTC_DRV_PL031=y
├── 实际绑定：rtc-efi（EFI Runtime Services GetTime/SetTime）
│   ├── dmesg: "rtc-efi rtc-efi.0: registered as rtc0"
│   ├── dmesg: "rtc-efi rtc-efi.0: setting system clock to 2026-12-25T17:07:25 UTC"
│   └── /sys/class/rtc/rtc0 -> .../rtc-efi.0
├── PL031 驱动未绑定（ACPI 下无 RTC 设备；DT 未 unflatten）
└── 说明：如果关闭 ACPI 或直接 DT 启动，Linux 才会通过 /pl031@9010000 绑定 rtc-pl031。
```

### 5.3 ACPI GED / PWRB（QEMU hw/acpi/generic_event_device.c + Linux drivers/acpi/evged.c）

```text
QEMU 创建（hw/arm/virt.c: create_acpi_ged）
├── 条件：aarch64 && firmware_loaded && virt_is_acpi_enabled(vms)
│   └── L4 满足 → 创建 GED，不创建 PL061 GPIO
├── 类型：TYPE_ACPI_GED "acpi-ged"
├── MMIO：0x0908_0000（事件选择器 evt 区，4 字节）
├── IRQ：irqmap[VIRT_ACPI_GED] = 9（SPI 9）→ GIC INTID 41
├── ged-event 位图 = ACPI_GED_PWR_DOWN_EVT | ACPI_GED_ERROR_EVT = 0x02 | 0x20 = 0x22
│   ├── 未置 MEM(0x1)/NVDIMM(0x4)/CPU(0x8)/PCI(0x10)
│   └── acpi-pcihp 默认 false
└── 另外映射：memhp 容器到 0x0907_0000（即使本场景未使用）

GED 事件位（include/hw/acpi/generic_event_device.h）
├── 0x01 MEM_HOTPLUG_EVT
├── 0x02 PWR_DOWN_EVT
├── 0x04 NVDIMM_HOTPLUG_EVT
├── 0x08 CPU_HOTPLUG_EVT
├── 0x10 PCI_HOTPLUG_EVT
├── 0x20 ERROR_EVT
└── 本机 0x22 = PWR_DOWN + ERROR

GED 寄存器模型（generic_event_device.c / .h）
├── GEDState
│   ├── MemoryRegion evt         # 事件选择器，长度 4
│   ├── MemoryRegion regs        # sleep/reset 寄存器，长度 3
│   └── uint32_t sel             # 事件位图（写 sel |= event；读后清 0）
├── AcpiGedState
│   ├── SysBusDevice parent_obj
│   ├── MemHotplugState memhp_state / MemoryRegion container_memhp
│   ├── CPUHotplugState cpuhp_state / MemoryRegion container_cpuhp
│   ├── AcpiPciHpState pcihp_state / MemoryRegion container_pcihp
│   ├── GEDState ged_state
│   ├── uint32_t ged_event_bitmap  # 0x22
│   ├── qemu_irq irq
│   └── AcpiGhesState ghes_state
├── 事件选择器区（evt）
│   ├── 偏移 0x00（ACPI_GED_EVT_SEL_OFFSET）：4 字节，little-endian
│   ├── 读：返回 sel 并清零（`val = sel; sel = 0`）
│   ├── 写：忽略（GED 事件由 QEMU 内部触发）
│   └── 实际映射到 0x0908_0000（4 字节）
├── regs 区（ACPI_GED_REG_*）
│   ├── 0x00 SLEEP_CTL：SLP_TYP[4:2]（mask 0x7，S5=5），SLP_EN[5]
│   ├── 0x01 SLEEP_STS：读 0
│   ├── 0x02 RESET：写 0x42 触发 qemu_system_reset_request
│   └── 长度 3；注意 virt 机器当前未把 regs 区映射到 sysmem，
│       FADT sleep_control/sleep_status 也未填 S5 寄存器；实际关机走 PSCI。
└── 事件发送（acpi_ged_send_event）
    ├── 根据 ACPI 事件选择 sel：MEM/PWR_DOWN/ERROR/NVDIMM/CPU/PCI
    ├── ged_st->sel |= sel
    └── qemu_irq_pulse(s->irq) → GIC SPI 9（INTID 41，edge）

ACPI DSDT 实际 GED/PWRB/GEDD
├── \_SB.GED
│   ├── _HID = "ACPI0013"
│   ├── _UID = "GED"
│   ├── _CRS：interrupt (41) Edge ActiveHigh Exclusive
│   ├── OperationRegion (EREG, SystemMemory, 0x0908_0000, 0x04)
│   ├── Field (EREG, DWordAcc, NoLock, WriteAsZeros) { ESEL, 32 }
│   └── Method (_EVT, 1, Serialized)
│       ├── Local0 = ESEL
│       ├── If (Local0 & 0x2) → Notify (\_SB.PWRB, 0x80)
│       └── If (Local0 & 0x20) → Notify (\_SB.GEDD, 0x80)
├── \_SB.PWRB
│   ├── _HID = "PNP0C0C"
│   ├── _UID = 0
│   └── 无 _CRS（GED 负责中断）
└── \_SB.GEDD
    ├── _HID = "PNP0C33"（ACPI APEI Error Device）
    ├── _UID = 0
    └── 用于 GED ERROR 事件的 Notify 目标

Linux 实际驱动/日志
├── drivers/acpi/evged.c：ACPI0013 平台驱动
│   ├── 解析 _CRS 中的 GSI 41，request_irq 注册 `ACPI:Ged`
│   ├── 中断处理：调用 ACPI _EVT 方法，读取 ESEL，分发 Notify
│   └── /proc/interrupts: 49: GIC-0 41 Edge ACPI:Ged
├── drivers/acpi/button.c：PNP0C0C → "ACPI: button: Power Button [PWRB]"
└── 关机路径
    ├── FADT flags=HW_REDUCED，sleep_control/status 未提供 S5 → ACPI S5 不可用
    ├── PSCI 注册 pm_power_off = psci_sys_poweroff
    ├── systemd poweroff → kernel_power_off → psci_sys_poweroff
    └── HVC SYSTEM_OFF(0x84000008) → QEMU qemu_system_shutdown_request
        └── 启动日志: "reboot: Power down"
```

### 5.4 PSCI（QEMU target/arm/tcg/psci.c + Linux drivers/firmware/psci/psci.c）

```text
QEMU PSCI 配置
├── virt 机器：vms->secure=false, vms->virt=false
│   └── psci_conduit = QEMU_PSCI_CONDUIT_HVC
├── QEMU PSCI_VERSION 返回 0x0001_0001（PSCI v1.1）
├── FDT /psci 实际节点
│   ├── method = "hvc"
│   ├── compatible = "arm,psci-1.0", "arm,psci-0.2", "arm,psci"
│   ├── migrate = <0xc4000005>
│   ├── cpu_on = <0xc4000003>
│   ├── cpu_off = <0x84000002>
│   └── cpu_suspend = <0xc4000001>
└── ACPI FADT
    ├── flags = 0x0010_0000（HW_REDUCED_ACPI）
    └── ARM_BOOT_ARCH = 0x0003（PSCI_COMPLIANT | PSCI_USE_HVC）

PSCI 标准函数 ID（Linux include/uapi/linux/psci.h；QEMU target/arm/kvm-consts.h）
├── 0x84000000  PSCI_VERSION
├── 0x84000001  CPU_SUSPEND（32-bit）
├── 0xC4000001  CPU_SUSPEND_64
├── 0x84000002  CPU_OFF
├── 0x84000003  CPU_ON（32-bit）
├── 0xC4000003  CPU_ON_64
├── 0x84000004  AFFINITY_INFO（32-bit）
├── 0xC4000004  AFFINITY_INFO_64
├── 0x84000005  MIGRATE（32-bit）
├── 0xC4000005  MIGRATE_64
├── 0x84000006  MIGRATE_INFO_TYPE
├── 0x84000007  MIGRATE_INFO_UP_CPU（32-bit）
├── 0xC4000007  MIGRATE_INFO_UP_CPU_64
├── 0x84000008  SYSTEM_OFF
├── 0x84000009  SYSTEM_RESET
├── 0x8400000A  PSCI_FEATURES
├── 0x84000012  SYSTEM_RESET2（32-bit）
├── 0xC4000012  SYSTEM_RESET2_64
├── 0x84000015  SYSTEM_OFF2（32-bit）
└── 0xC4000015  SYSTEM_OFF2_64

PSCI 返回码（QEMU/Linux 共用）
├──  0  SUCCESS
├── -1  NOT_SUPPORTED
├── -2  INVALID_PARAMS
├── -3  DENIED
├── -4  ALREADY_ON
├── -5  ON_PENDING
├── -6  INTERNAL_FAILURE
├── -7  NOT_PRESENT
└── -8  DISABLED

QEMU arm_handle_psci_call() 行为（target/arm/tcg/psci.c）
├── PSCI_VERSION → 返回 0x0001_0001
├── MIGRATE_INFO_TYPE → 返回 2（No Trusted OS / migration not required）
├── AFFINITY_INFO → 读取目标 CPU power_state
├── SYSTEM_RESET → qemu_system_reset_request + CPU off
├── SYSTEM_OFF   → qemu_system_shutdown_request + CPU off
├── CPU_ON       → arm_set_cpu_on(mpidr, entry, context_id, target_el, aarch64)
│   └── target_el = has_el2 ? 2 : 1；本机 EL2 关闭 → EL1
├── CPU_OFF      → CPU 进入 powered-off 状态
├── CPU_SUSPEND  → QEMU 不实现 powerdown，直接 WFI 后返回 0
├── PSCI_FEATURES → 对已实现标准 ID 返回 0，否则 NOT_SUPPORTED
└── MIGRATE / 未知 → NOT_SUPPORTED

Linux PSCI 初始化（drivers/firmware/psci/psci.c）
├── psci_acpi_init()
│   ├── acpi_psci_present() 检查 FADT ARM_BOOT_ARCH
│   ├── acpi_psci_use_hvc() 为真 → set_conduit(SMCCC_CONDUIT_HVC)
│   └── psci_probe()
│       ├── 调 PSCI_VERSION → 0x10001
│       ├── 日志: "PSCIv1.1 detected in firmware."
│       ├── psci_0_2_set_functions()：注册标准 v0.2 函数 ID
│       ├── 日志: "Using standard PSCI v0.2 function IDs"
│       ├── 日志: "Trusted OS migration not required"
│       ├── 日志: "SMC Calling Convention v1.0"
│       ├── register_restart_handler(psci_sys_reset_nb)
│       └── pm_power_off = psci_sys_poweroff
└── 实际运行
    ├── CPU_OFF：离线 CPU（本机仅 1 核，未触发）
    ├── SYSTEM_RESET：reboot 时走 SYSTEM_RESET/SYSTEM_RESET2
    └── SYSTEM_OFF：poweroff 时走 SYSTEM_OFF，QEMU 退出
```

### 5.5 PL061 GPIO（本场景未实例化；仅非 ACPI firmware 路径）

```text
QEMU 条件（hw/arm/virt.c: virt_machine_init）
├── if (aarch64 && firmware_loaded && virt_is_acpi_enabled(vms))
│   └── create_acpi_ged(vms) → 本场景走此分支
└── else
    └── create_gpio_devices(vms, VIRT_GPIO, sysmem)
        ├── PL061 @0x0903_0000 / 0x1000
        ├── IRQ = irqmap[VIRT_GPIO] = 7（SPI 7）→ INTID 39
        ├── pullups=0, pulldowns=0xFF
        └── gpio-keys（GPIO_PIN_POWER_BUTTON）→ /gpio-keys

本场景实际
├── DTB（带 pflash 的固件配置）无 /pl061@9030000、无 /gpio-keys
├── DSDT 无 GPO0（ARMH0061）；有 GED（ACPI0013）
├── /sys/class/gpio 为空（内核配置 CONFIG_GPIO_PL061=y，但无 ACPI 设备）
└── 说明：若改用无 pflash 的直接 -kernel 启动，QEMU 会创建 PL061 + gpio-keys，
    DTB 会包含 /pl061 与 /gpio-keys；L4 不采用该路径。
```

## 6. PCIe GPEX 与 virtio 设备

### 6.1 GPEX PCIe host bridge（QEMU hw/pci-host/gpex.{c,h} + hw/arm/virt.c: create_pcie）

```text
QEMU 配置（hw/arm/virt.c: create_pcie）
├── 类型：TYPE_GPEX_HOST "gpex-pcihost"
├── highmem_ecam = true（默认）
├── ecam_base = 0x40_1000_0000（VIRT_HIGH_PCIE_ECAM）
├── ecam_size = 0x1000_0000（256 MiB，256 buses）
├── below_4g_mmio_base = 0x1000_0000，size = 0x2EFF_0000
├── above_4g_mmio_base = 0x80_0000_0000，size = 0x80_0000_0000（512 GiB）
├── pio_base = 0x3EFF_0000，pio_size = 0x10000（64 KiB）
├── num_irqs = PCI_NUM_PINS = 4
├── INTx 连接：gpex_set_irq_num(GPEX_HOST, i, irq + i)
│   └── irq = irqmap[VIRT_PCIE] = 3（SPI 3）→ INTID 35..38
├── 根设备：gpex_root，addr = PCI_DEVFN(0,0) = 00:00.0
│   ├── vendor_id = 0x1B36（Red Hat）
│   └── device_id = 0x0008
├── 状态结构（include/hw/pci-host/gpex.h）
│   ├── GPEXConfig { ecam, mmio32, mmio64, pio, irq, bus, pci_native_hotplug }
│   ├── GPEXHost { PCIExpressHost parent_obj; GPEXRootState gpex_root;
│   │               MemoryRegion io_ioport/io_mmio/io_*_window;
│   │               GPEXIrq *irq; uint8_t num_irqs;
│   │               bool allow_unmapped_accesses; GPEXConfig gpex_cfg; }
│   └── GPEXIrq { qemu_irq irq; int irq_num; }
└── INTx swizzle：gpex_swizzle_map_irq_fn
    └── (PCI_SLOT(devfn) + pin) % 4

ECAM 配置地址编码（include/hw/pci/pcie_host.h）
├── PCIE_MMCFG_SIZE_MIN = 1 MiB（每 bus 1 MiB）
├── PCIE_MMCFG_BUS_BIT   = 20，BUS_MASK = 0xFF
├── PCIE_MMCFG_DEVFN_BIT = 12，DEVFN_MASK = 0xFF
└── offset = (bus << 20) | (devfn << 12) | (reg & 0xFFF)
    ├── bus  = (addr >> 20) & 0xFF
    ├── devfn = (addr >> 12) & 0xFF（dev=devfn>>3, fn=devfn&7）
    └── reg  = addr & 0xFFF（PCI 配置空间 4 KiB）
    实际基址 0x40_1000_0000：
    ├── 00:00.0 配置：0x40_1000_0000 + 0x00000
    ├── 00:01.0 配置：0x40_1000_0000 + 0x01000
    └── 00:02.0 配置：0x40_1000_0000 + 0x02000

FDT 实际节点（/pcie@10000000）
├── compatible = "pci-host-ecam-generic"
├── device_type = "pci"
├── #address-cells = <3>，#interrupt-cells = <1>，#size-cells = <2>
├── linux,pci-domain = <0>
├── bus-range = <0 0xff>
├── dma-coherent
├── reg = <0x40 0x10000000 0x00 0x10000000>
│   └── ECAM 基址 0x40_1000_0000 / 256 MiB
├── ranges
│   ├── I/O：flags 0x01000000, child 0x0, parent 0x3eff0000, size 0x10000
│   ├── MMIO32：flags 0x02000000, child 0x10000000, parent 0x10000000, size 0x2eff0000
│   └── MMIO64：flags 0x03000000, child 0x8000000000, parent 0x8000000000,
│                 size 0x8000000000
├── msi-map = <0x00 0x8003 0x00 0x10000>
│   └── 0x8003 = GICv2m phandle（msi-controller）
└── interrupt-map / interrupt-map-mask
    ├── mask = <0x1800 0x0 0x0 0x7>（devfn/slot + pin）
    └── 映射到 GIC SPI 3..6（INTID 35..38）

ACPI DSDT 实际 PCI0 / RES0
├── \_SB.PCI0
│   ├── _HID = "PNP0A08"
│   ├── _CID = "PNP0A03"
│   ├── _SEG = 0
│   ├── _BBN = 0
│   ├── _UID = 0
│   ├── _STR = "PCIe 0 Device"
│   ├── _CCA = 1（coherent）
│   ├── _CBA：返回 ECAM base 0x40_1000_0000
│   ├── _CRS
│   │   ├── Bus number：0..255
│   │   ├── MMIO32：0x1000_0000 .. 0x3EFE_FFFF
│   │   ├── I/O：0x0000 .. 0xFFFF，translation 0x3EFF_0000
│   │   └── MMIO64：0x80_0000_0000 .. 0xFF_FFFF_FFFF
│   ├── _PRT
│   │   ├── L000 -> GSIV 35
│   │   ├── L001 -> GSIV 36
│   │   ├── L002 -> GSIV 37
│   │   └── L003 -> GSIV 38
│   └── _OSC / _DSM（PCIe host bridge 方法）
└── \_SB.PCI0.RES0
    ├── _HID = "PNP0C02"
    └── _CRS：ECAM 0x40_1000_0000 .. 0x40_1FFF_FFFF

ACPI MCFG 实际值（MCFG @0x5CB43098，长度 0x3C，rev 1）
├── Header 36 B + Reserved 8 B
└── Allocation[0]
    ├── Base Address = 0x40_1000_0000
    ├── PCI Segment = 0
    ├── Start Bus = 0
    ├── End Bus = 0xFF
    └── Reserved = 0

实际内核 PCI 日志（L4 实测）
├── ACPI: MCFG table detected, 1 entries
├── ACPI: PCI: Interrupt link L000 configured for IRQ 35
├── ACPI: PCI: Interrupt link L001 configured for IRQ 36
├── ACPI: PCI: Interrupt link L002 configured for IRQ 37
├── ACPI: PCI: Interrupt link L003 configured for IRQ 38
├── ACPI: PCI Root Bridge [PCI0] (domain 0000 [bus 00-ff])
├── acpi PNP0A08:00: ECAM area [mem 0x4010000000-0x401fffffff] reserved by PNP0C02:00
├── acpi PNP0A08:00: ECAM at [mem 0x4010000000-0x401fffffff] for [bus 00-ff]
├── ACPI: Remapped I/O 0x000000003eff0000 to [io 0x0000-0xffff window]
├── pci_bus 0000:00: root bus resource [mem 0x10000000-0x3efeffff window]
├── pci_bus 0000:00: root bus resource [io 0x0000-0xffff window]
└── pci_bus 0000:00: root bus resource [mem 0x8000000000-0xffffffffff window]
```

### 6.2 实际 PCI 设备、BAR 与资源

```text
PCI 设备发现（L4 实测）
├── 00:00.0  VID=1B36 DID=0008  class=060000  GPEX host bridge（root device）
├── 00:01.0  VID=1AF4 DID=1001  class=010000  virtio-blk-pci（transitional）
│   ├── subsystem 1AF4:0002
│   ├── BAR0：I/O 0x1000-0x107F（0x80）
│   ├── BAR1：Mem32 0x10040000-0x10040FFF（4 KiB）
│   ├── BAR4：Mem64 pref 0x8000000000-0x8000003FFF（16 KiB）
│   └── MSI-X：2 vectors；table/PBA 在 BAR1
└── 00:02.0  VID=1AF4 DID=1000  class=020000  virtio-net-pci（transitional）
    ├── subsystem 1AF4:0001
    ├── BAR0：I/O 0x1080-0x109F（0x20）
    ├── BAR1：Mem32 0x10041000-0x10041FFF（4 KiB）
    ├── BAR4：Mem64 pref 0x8000004000-0x8000007FFF（16 KiB）
    ├── ROM：0x10000000-0x1003FFFF（256 KiB）
    └── MSI-X：4 vectors；table/PBA 在 BAR1

资源分配（dmesg 初始 BAR 与最终 assigned；/proc/iomem 实测）
├── I/O 窗口：0x0000..0xFFFF（重映射到 0x3EFF_0000）
│   ├── virtio-blk BAR0：0x1000..0x107F
│   └── virtio-net BAR0：0x1080..0x109F
├── Mem32 窗口：0x1000_0000..0x3EFE_FFFF
│   ├── virtio-net ROM：0x1000_0000..0x1003_FFFF
│   ├── virtio-blk BAR1：0x1004_0000..0x1004_0FFF
│   └── virtio-net BAR1：0x1004_1000..0x1004_1FFF
└── Mem64 窗口：0x80_0000_0000..0xFF_FFFF_FFFF
    ├── virtio-blk BAR4：0x80_0000_0000..0x80_0000_3FFF
    └── virtio-net BAR4：0x80_0000_4000..0x80_0000_7FFF

virtio-blk 实际容量（dmesg / 块层）
├── 块大小：512 B
├── 逻辑块数：8,525,824 sectors
├── 容量：8,525,824 * 512 = 4,365,221,888 B（4.07 GiB）
├── 设备名：vda
└── 分区：vda1（ESP）、vda2（ext4 root）

virtio-net 实际配置（QEMU 默认 + 内核日志）
├── 设备名：enp0s2（内核由 eth0 重命名）
├── 队列：RX 0、TX 1、control 2（若协商 CTRL_VQ）
├── MAC：QEMU 未指定 mac → qemu_macaddr_default_if_unset()
│   └── 默认 52:54:00:12:34:56（最后一个字节由 qemu_macaddr_get_free 从 0x56 起分配）
├── status = VIRTIO_NET_S_LINK_UP（bit0）
└── dmesg: "virtio_net virtio1 enp0s2: renamed from eth0"
```

### 6.3 PCI 配置空间与 MSI-X（实际 256 字节配置头）

```text
PCI Type 0 配置头（Linux include/uapi/linux/pci_regs.h）
├── 0x00 u16 vendor_id
├── 0x02 u16 device_id
├── 0x04 u16 command（bit0 IO, bit1 MEMORY, bit2 MASTER, bit10 INTX_DISABLE）
├── 0x06 u16 status（bit4 CAP_LIST, bit3 INTERRUPT, ...）
├── 0x08 u8 revision_id, 0x09 class_prog, 0x0A u16 class_device
├── 0x0C u8 cache_line_size, 0x0D u8 latency_timer
├── 0x0E u8 header_type（0=normal）
├── 0x0F u8 bist
├── 0x10..0x27 BAR0..BAR5（6 × 32 位；64 位 BAR 占两项）
│   ├── bit0 SPACE（0=memory, 1=I/O）
│   ├── bit2:1 MEM_TYPE（0=32-bit, 2=64-bit）
│   ├── bit3 MEM_PREFETCH
│   └── bit3:0 掩码低 4 位
├── 0x2C u16 subsystem_vendor_id, 0x2E u16 subsystem_id
├── 0x30 u32 rom_address
├── 0x34 u8 capability_list（首个 capability 偏移）
├── 0x3C u8 interrupt_line, 0x3D u8 interrupt_pin
├── 0x3E u8 min_gnt, 0x3F u8 max_lat
└── 配置空间大小：传统 256 B，PCIe 4 KiB（0x1000）

实际配置头（L4 客体内核 /sys/bus/pci/devices/*/config 实测）
├── 00:01.0 virtio-blk
│   ├── 0x00 vendor/device = F4 1A 01 10 → 1AF4:1001
│   ├── 0x04 command = 0x0407（IO|MEMORY|MASTER|INTX_DISABLE）
│   ├── 0x06 status = 0x0010（CAP_LIST）
│   ├── 0x08 revision = 0, class = 0x010000（Mass Storage）
│   ├── 0x0E header_type = 0
│   ├── 0x2C subsystem = F4 1A 02 00 → 1AF4:0002
│   ├── 0x34 cap_list = 0x98
│   ├── 0x3C interrupt_line = 0xFF, interrupt_pin = 1
│   ├── BAR0 = 0x00001001（I/O base 0x1000）
│   ├── BAR1 = 0x10040000
│   └── BAR4 = 64-bit 0x80_0000_0000（low=0x0C, high=0x80）
│       ├── BAR4 low  = 0x0000000C（64-bit + prefetch）
│       └── BAR4 high = 0x00000080 → 0x0000_0080_0000_0000 = 0x80_0000_0000
└── 00:02.0 virtio-net
    ├── 0x00 vendor/device = F4 1A 00 10 → 1AF4:1000
    ├── 0x04 command = 0x0407
    ├── 0x06 status = 0x0010
    ├── 0x08 revision = 0, class = 0x020000（Network）
    ├── 0x2C subsystem = F4 1A 01 00 → 1AF4:0001
    ├── 0x34 cap_list = 0x98
    ├── 0x3C interrupt_line = 0xFF, interrupt_pin = 1
    ├── BAR0 = 0x00001081（I/O base 0x1080）
    ├── BAR1 = 0x10041000
    ├── BAR4 low = 0x0000000C, BAR4 high = 0x00000080 → 0x80_0000_4000
    └── ROM BAR = 0xFFFC0000（未分配前；分配后 0x1000_0000）

Capability 链（两个 virtio-pci 设备相同结构，0x98 起）
├── 0x98 MSI-X（id=0x11）
│   ├── next = 0x84
│   ├── message_control = 0x8001（virtio-blk；bit15 ENABLE，QSIZE=1 → 2 vectors）
│   │                    = 0x8003（virtio-net；QSIZE=3 → 4 vectors）
│   ├── table = 0x00000001（BIR=1，BAR1 offset 0）
│   │   ├── virtio-blk → 0x1004_0000
│   │   └── virtio-net → 0x1004_1000
│   └── pba = 0x00000801（BIR=1，BAR1 offset 0x800）
│       ├── virtio-blk → 0x1004_0800
│       └── virtio-net → 0x1004_1800
├── 0x84 VIRTIO_PCI_CAP_PCI_CFG（id=0x09，cfg_type=5，len=0x14，next=0x70）
│   └── bar=0, offset=0, length=0
├── 0x70 VIRTIO_PCI_CAP_NOTIFY_CFG（id=0x09，cfg_type=2，len=0x14，next=0x60）
│   └── bar=4, offset=0x3000, length=0x1000
├── 0x60 VIRTIO_PCI_CAP_DEVICE_CFG（id=0x09，cfg_type=4，len=0x14，next=0x50）
│   └── bar=4, offset=0x2000, length=0x1000
├── 0x50 VIRTIO_PCI_CAP_ISR_CFG（id=0x09，cfg_type=3，len=0x14，next=0x40）
│   └── bar=4, offset=0x1000, length=0x1000
└── 0x40 VIRTIO_PCI_CAP_COMMON_CFG（id=0x09，cfg_type=1，len=0x14，next=0）
    └── bar=4, offset=0, length=0x1000

MSI-X 表项（16 字节/项；Linux 写入 GICv2m 消息）
├── +0x00 u32 msg_addr_lo = 0x0802_0040
├── +0x04 u32 msg_addr_hi = 0x0000_0000
├── +0x08 u32 msg_data    = SPI 号（80..143）
└── +0x0C u32 vector_ctrl = bit0 MASK（0=unmasked）
    ├── virtio-blk：2 项（vector0 config，vector1 req.0）
    └── virtio-net：4 项（vector0 config，vector1 input，vector2 output，vector3 未用）
```

### 6.4 virtio-pci 传输层（QEMU hw/virtio/virtio-pci.c + Linux drivers/virtio/virtio_pci_modern.c）

```text
设备 ID（include/uapi/linux/virtio_ids.h）
├── 1 = VIRTIO_ID_NET
├── 2 = VIRTIO_ID_BLOCK
└── 其他：VIRTIO_ID_CONSOLE=3, SCSI=8, BALLOON=5, ...

本场景 PCI 设备
├── 00:01.0：1AF4:1001（virtio-blk-pci，transitional）
│   ├── 同时提供 legacy I/O BAR0 与 modern BAR4 capabilities
│   └── Linux 实际选择 modern（/proc/iomem: virtio-pci-modern）
└── 00:02.0：1AF4:1000（virtio-net-pci，transitional）
    └── 同样选择 modern

modern 能力寄存器区（BAR4 = 0x80_0000_0000 / 0x4000）
├── +0x0000 .. +0x0FFF  COMMON_CFG（0x1000）
├── +0x1000 .. +0x1FFF  ISR_CFG（0x1000；读清中断）
├── +0x2000 .. +0x2FFF  DEVICE_CFG（0x1000；virtio_blk_config / virtio_net_config）
├── +0x3000 .. +0x3FFF  NOTIFY_CFG（0x1000；notify_off_multiplier=4）
└── 说明：notify 区大小 = 4 * VIRTIO_QUEUE_MAX(1024) = 0x1000；
    notify 地址 = notify_base + queue_notify_off * 4。

struct virtio_pci_cap（PCI capability，16 字节）
├── u8 cap_vndr = 0x09（PCI_CAP_ID_VNDR）
├── u8 cap_next
├── u8 cap_len = 0x14
├── u8 cfg_type（1=COMMON,2=NOTIFY,3=ISR,4=DEVICE,5=PCI_CFG）
├── u8 bar
├── u8 id
├── u8 padding[2]
├── le32 offset
└── le32 length

struct virtio_pci_common_cfg（COMMON_CFG，小端）
├── 0x00 le32 device_feature_select
├── 0x04 le32 device_feature
├── 0x08 le32 guest_feature_select
├── 0x0C le32 guest_feature
├── 0x10 le16 msix_config
├── 0x12 le16 num_queues
├── 0x14 u8   device_status
├── 0x15 u8   config_generation
├── 0x16 le16 queue_select
├── 0x18 le16 queue_size
├── 0x1A le16 queue_msix_vector
├── 0x1C le16 queue_enable
├── 0x1E le16 queue_notify_off
├── 0x20 le32 queue_desc_lo
├── 0x24 le32 queue_desc_hi
├── 0x28 le32 queue_avail_lo
├── 0x2C le32 queue_avail_hi
├── 0x30 le32 queue_used_lo
├── 0x34 le32 queue_used_hi
├── 0x38 le16 queue_notify_data
├── 0x3A le16 queue_reset
├── 0x3C le16 admin_queue_index
└── 0x3E le16 admin_queue_num

设备状态位（VIRTIO_CONFIG_S_*）
├── 0x01 ACKNOWLEDGE
├── 0x02 DRIVER
├── 0x04 DRIVER_OK
├── 0x08 FEATURES_OK
├── 0x40 DEVICE_NEEDS_RESET
└── 0x80 FAILED

Linux modern 初始化流程（drivers/virtio/virtio_pci_modern.c）
├── 读取 PCI capabilities：COMMON/NOTIFY/ISR/DEVICE
├── 映射 BAR4 各区域
├── 写 device_status = ACKNOWLEDGE → DRIVER
├── 读 device_feature（两个 32-bit 窗口）并写 guest_feature
├── 写 device_status |= FEATURES_OK，回读确认
├── 配置 MSI-X：
│   ├── msix_config = vector 0
│   ├── queue_msix_vector = 1/2/...
│   └── 写 MSI-X table entry（addr=0x0802_0040, data=SPI 号）
├── 对每个队列：
│   ├── queue_select = i
│   ├── queue_size = 读回/协商（256 等）
│   ├── queue_desc/avail/used = DMA 物理地址
│   ├── queue_msix_vector = 向量号
│   ├── queue_enable = 1
│   └── queue_notify_off = i
├── 写 device_status |= DRIVER_OK
└── 之后通过 notify 地址写队列索引触发 QEMU

legacy 兼容寄存器（BAR0；本场景未使用，但 transitional 设备仍提供）
├── 0x00 VIRTIO_PCI_HOST_FEATURES
├── 0x04 VIRTIO_PCI_GUEST_FEATURES
├── 0x08 VIRTIO_PCI_QUEUE_PFN
├── 0x0C VIRTIO_PCI_QUEUE_NUM
├── 0x0E VIRTIO_PCI_QUEUE_SEL
├── 0x10 VIRTIO_PCI_QUEUE_NOTIFY
├── 0x12 VIRTIO_PCI_STATUS
├── 0x13 VIRTIO_PCI_ISR
└── 0x14/0x18 设备配置（依 MSI-X 是否启用偏移 20/24）
```

### 6.5 virtqueue（split ring）数据结构

```text
struct vring_desc（16 字节，VRING_DESC_ALIGN_SIZE=16）
├── +0x00 le64 addr      # guest 物理地址
├── +0x08 le32 len       # 缓冲区长度
├── +0x0A le16 flags     # bit0 NEXT, bit1 WRITE, bit2 INDIRECT
└── +0x0C le16 next      # 下一个描述符索引（NEXT=1 时有效）
    ├── VRING_DESC_F_NEXT=1
    ├── VRING_DESC_F_WRITE=2
    └── VRING_DESC_F_INDIRECT=4

struct vring_avail（2 字节对齐）
├── +0x00 le16 flags     # bit0 NO_INTERRUPT
├── +0x02 le16 idx       # 驱动写入的可用索引（自由运行）
└── +0x04 le16 ring[num] # 描述符链头索引
    └── 可选 used_event（VIRTIO_RING_F_EVENT_IDX）位于 ring[num]

struct vring_used_elem（8 字节，4 字节对齐）
├── +0x00 le32 id        # 描述符链头索引
└── +0x04 le32 len       # 设备写入的总长度

struct vring_used（4 字节对齐）
├── +0x00 le16 flags     # bit0 NO_NOTIFY
├── +0x02 le16 idx       # 设备写入的已用索引
└── +0x04 vring_used_elem ring[num]
    └── 可选 avail_event 位于 ring[num]

环形布局（vring_init / vring_size）
├── desc[num]：num * 16 B
├── avail：2 + 2 + 2*num + 2（可选）
├── 对齐到 align（通常 4096）
└── used：2 + 2 + 8*num + 2（可选）
    └── 实际 QEMU/Linux 队列大小：
        ├── virtio-blk：queue_size=256（QEMU 默认）
        ├── virtio-net RX：256，TX：256，control：64
        └── 队列地址由 Linux 分配并写入 COMMON_CFG.queue_desc/avail/used
```

### 6.6 virtio-blk 设备（Linux include/uapi/linux/virtio_blk.h + drivers/block/virtio_blk.c）

```text
struct virtio_blk_config（DEVICE_CFG，小端，packed）
├── 0x00 le64 capacity                 # 扇区数（512 B）
├── 0x08 le32 size_max                 # 最大段大小（若 SIZE_MAX）
├── 0x0C le32 seg_max                  # 最大段数（若 SEG_MAX）
├── 0x10 le16 geometry.cylinders
├── 0x12 u8   geometry.heads
├── 0x13 u8   geometry.sectors
├── 0x14 le32 blk_size                 # 逻辑块大小（若 BLK_SIZE）
├── 0x18 u8   physical_block_exp       # 若 TOPOLOGY
├── 0x19 u8   alignment_offset
├── 0x1A le16 min_io_size
├── 0x1C le32 opt_io_size
├── 0x20 u8   wce                      # 若 CONFIG_WCE
├── 0x21 u8   unused
├── 0x22 le16 num_queues               # 若 MQ
├── 0x24 le32 max_discard_sectors      # 若 DISCARD
├── 0x28 le32 max_discard_seg
├── 0x2C le32 discard_sector_alignment
├── 0x30 le32 max_write_zeroes_sectors # 若 WRITE_ZEROES
├── 0x34 le32 max_write_zeroes_seg
├── 0x38 u8   write_zeroes_may_unmap
├── 0x39 u8   unused1[3]
├── 0x3C le32 max_secure_erase_sectors # 若 SECURE_ERASE
├── 0x40 le32 max_secure_erase_seg
├── 0x44 le32 secure_erase_sector_alignment
└── 0x48 ..  zoned 特性（若 ZONED）

本场景实际/默认值
├── capacity = 8,525,824（0x0082_1800）
├── blk_size = 512
├── num_queues = 1（QEMU 默认 VIRTIO_BLK_AUTO_NUM_QUEUES → 1）
├── queue_size = 256（QEMU 默认）
├── seg_max = queue_size - 2 = 254（seg_max_adjust=true）
├── size_max = 0
├── geometry：默认 0/0/0（未配置 CHS）
├── wce = 后端写缓存使能（blk_enable_write_cache）
└── 实际内核日志
    ├── "virtio_blk virtio0: 1/0/0 default/read/poll queues"
    ├── "virtio_blk virtio0: [vda] 8525824 512-byte logical blocks (4.37 GB/4.07 GiB)"
    └── " vda: vda1 vda2"

请求结构（split ring 中典型 3 个描述符）
├── struct virtio_blk_outhdr（16 字节）
│   ├── le32 type   # VIRTIO_BLK_T_IN=0, OUT=1, FLUSH=4, GET_ID=8, DISCARD=11,
│   │               # WRITE_ZEROES=13, SECURE_ERASE=14, ZONE_APPEND=15,
│   │               # ZONE_REPORT=16, ZONE_OPEN=18, ZONE_CLOSE=20,
│   │               # ZONE_FINISH=22, ZONE_RESET=24, ZONE_RESET_ALL=26
│   ├── le32 ioprio
│   └── le64 sector # 512 B 扇区偏移
├── 数据缓冲区（IN 时设备写，OUT 时设备读）
└── u8 status（1 字节）
    ├── 0 = VIRTIO_BLK_S_OK
    ├── 1 = VIRTIO_BLK_S_IOERR
    └── 2 = VIRTIO_BLK_S_UNSUPP

Linux 驱动路径（drivers/block/virtio_blk.c）
├── virtblk_probe()：读 capacity/blk_size/num_queues，注册 gendisk
├── 每个请求：分配 virtblk_req，填充 outhdr + 数据 sg + status sg
├── virtqueue_add_sgs() → notify
├── 中断（MSI-X vector 1）→ 完成 used ring → blk_mq_end_request
└── 根盘 /dev/vda2 由 ext4 挂载
```

### 6.7 virtio-net 设备（Linux include/uapi/linux/virtio_net.h + drivers/net/virtio_net.c）

```text
struct virtio_net_config（DEVICE_CFG，packed）
├── 0x00 u8 mac[6]               # 若 VIRTIO_NET_F_MAC
├── 0x06 le16 status             # 若 STATUS；bit0 LINK_UP, bit1 ANNOUNCE
├── 0x08 le16 max_virtqueue_pairs# 若 MQ
├── 0x0A le16 mtu                # 若 MTU
├── 0x0C le32 speed              # 若 SPEED_DUPLEX
├── 0x10 u8 duplex
├── 0x11 u8 rss_max_key_size
├── 0x12 le16 rss_max_indirection_table_length
└── 0x14 le32 supported_hash_types

本场景默认
├── mac = 52:54:00:12:34:56（未传 mac）
├── status = 1（LINK_UP）
├── max_virtqueue_pairs = 1（未启用 MQ）
├── mtu = 0（未配置 host_mtu）
├── 队列：RX queue 0（256）、TX queue 1（256）、control queue 2（64）
└── 实际内核：virtio1 → enp0s2（原 eth0）

关键 feature bits（include/uapi/linux/virtio_net.h）
├── 0  CSUM
├── 1  GUEST_CSUM
├── 2  CTRL_GUEST_OFFLOADS
├── 3  MTU
├── 5  MAC
├── 7/8 GUEST_TSO4/6
├── 9  GUEST_ECN
├── 10 GUEST_UFO
├── 11/12 HOST_TSO4/6
├── 13 HOST_ECN
├── 14 HOST_UFO
├── 15 MRG_RXBUF
├── 16 STATUS
├── 17 CTRL_VQ
├── 18 CTRL_RX
├── 19 CTRL_VLAN
├── 20 CTRL_RX_EXTRA
├── 21 GUEST_ANNOUNCE
├── 22 MQ
├── 23 CTRL_MAC_ADDR
├── 50 DEVICE_STATS
├── 52 VQ_NOTF_COAL
├── 53 NOTF_COAL
├── 54/55 GUEST_USO4/6
├── 56 HOST_USO
├── 57 HASH_REPORT
├── 59 GUEST_HDRLEN
├── 60 RSS
├── 61 RSC_EXT
├── 62 STANDBY
└── 63 SPEED_DUPLEX

数据包头（virtio_net_hdr_v1，12 字节；若 MRG_RXBUF 再加 num_buffers）
├── u8 flags（NEEDS_CSUM=1, DATA_VALID=2, RSC_INFO=4, UDP_TUNNEL_CSUM=8）
├── u8 gso_type（NONE=0, TCPV4=1, UDP=3, TCPV6=4, UDP_L4=5, ...）
├── le16 hdr_len
├── le16 gso_size
├── le16 csum_start / le16 csum_offset
└── le16 num_buffers

控制队列（control queue 2）
├── struct virtio_net_ctrl_hdr { u8 class; u8 cmd; }
├── u8 ack（0=OK, 1=ERR）
├── class 0：RX mode（PROMISC/ALLMULTI/ALLUNI/NOMULTI/NOUNI/NOBCAST）
├── class 1：MAC（TABLE_SET/ADDR_SET）
├── class 2：VLAN（ADD/DEL）
├── class 3：ANNOUNCE_ACK
├── class 4：MQ（VQ_PAIRS_SET）
└── class 5：OFFLOADS

Linux 驱动（drivers/net/virtio_net.c）
├── 注册 netdev（eth0 → systemd 重命名 enp0s2）
├── RX queue 0 / TX queue 1 / control queue 2
├── MSI-X：vector0 config、vector1 input（RX）、vector2 output（TX）
└── 实际 /proc/interrupts：virtio1-config / virtio1-input.0 / virtio1-output.0
```

## 7. 引导协议与固件表结构

### 7.1 ARM64 Image 头（arch/arm64/include/asm/image.h + 实际 Image-7.1.8）

```text
struct arm64_image_header（64 字节；实际 build/targets/aarch64/lfs/boot/Image-7.1.8）
├── +0x00 u32 code0        = 0xfa405a4d（低两字节 4d 5a = "MZ"；efi_signature_nop: ccmp x18,#0,#0xd,pl）
├── +0x04 u32 code1        = 0x1483503b（ARM64 `b primary_entry`）
├── +0x08 u64 text_offset  = 0x0000000000000000（加载偏移 0）
├── +0x10 u64 image_size   = 0x0000000002a30000（44,236,800 B，含 BSS）
├── +0x18 u64 flags        = 0x000000000000000a
│   ├── bit0 BE=0（little-endian）
│   ├── bits2:1 PAGE_SIZE=1（4 KiB）
│   └── bit3 PHYS_BASE=1（物理基址 0x4000_0000 相对）
├── +0x20 u64 reserved0    = 0
├── +0x28 u64 reserved1    = 0
├── +0x30 u64 reserved2    = 0
├── +0x38 u32 magic        = "ARMd"（字节 41 52 4d 64；小端 u32 = 0x644d5241）
├── +0x3c u32 pe_off       = 0x00000040（PE 头文件偏移）
└── +0x40 PE/COFF header（见 7.2）

文件大小与实际布局
├── 文件大小：43,375,104 B = 0x0295_DA00
├── .text 原始数据：0x021E_0000 B（从文件偏移 0x10000 到 0x21F0000）
├── .data 原始数据：0x0076_DA00 B（从文件偏移 0x21F0000 到 0x295DA00）
├── .data 虚拟大小：0x0084_0000 B
├── BSS/零初始化差值：0x0084_0000 - 0x0076_DA00 = 0x000D_2600（不在文件中）
└── image_size 0x02A3_0000 = 44,236,800 B > 文件大小，差值即 BSS/对齐。

头宏（arch/arm64/include/asm/image.h / kernel/image.h）
├── ARM64_IMAGE_MAGIC = "ARM\x64"
├── ARM64_IMAGE_FLAG_LE = 0
├── ARM64_IMAGE_FLAG_PAGE_SIZE_4K = 1
├── ARM64_IMAGE_FLAG_PHYS_BASE = 1
├── __HEAD_FLAG_PAGE_SIZE = (PAGE_SHIFT - 10) / 2 = (12-10)/2 = 1
├── __HEAD_FLAG_PHYS_BASE = 1
└── __HEAD_FLAGS = BE(0) | PAGE_SIZE(1)<<1 | PHYS_BASE(1)<<3 = 0xA
```

### 7.2 PE/COFF 与 EFI stub（arch/arm64/kernel/efi-header.S + drivers/firmware/efi/libstub/arm64*）

```text
实际 PE/COFF 头（Image-7.1.8，PE 偏移 0x40）
├── PE 签名            = "PE\0\0"（0x00004550）
├── COFF Header（20 字节，0x44 起）
│   ├── Machine              = 0xAA64（IMAGE_FILE_MACHINE_ARM64）
│   ├── NumberOfSections     = 2
│   ├── TimeDateStamp        = 0
│   ├── PointerToSymbolTable = 0
│   ├── NumberOfSymbols      = 0
│   ├── SizeOfOptionalHeader = 0x00A0（160）
│   └── Characteristics      = 0x0206（DEBUG_STRIPPED|EXECUTABLE_IMAGE|LINE_NUMS_STRIPPED）
├── Optional Header（PE32+，0x58 起，0xA0 字节）
│   ├── Magic                    = 0x020B（PE32+）
│   ├── Major/MinorLinkerVersion = 0x02 / 0x14（2.20）
│   ├── SizeOfCode               = 0x021E_0000
│   ├── SizeOfInitializedData    = 0x0084_0000
│   ├── SizeOfUninitializedData  = 0
│   ├── AddressOfEntryPoint      = 0x0216_79A0（__efistub_efi_pe_entry - .L_head）
│   ├── BaseOfCode               = 0x0001_0000
│   ├── ImageBase                = 0
│   ├── SectionAlignment         = 0x0001_0000（SEGMENT_ALIGN=64 KiB）
│   ├── FileAlignment            = 0x0000_0200（PECOFF_FILE_ALIGNMENT）
│   ├── Major/MinorImageVersion  = 3 / 0（LINUX_EFISTUB_MAJOR/MINOR）
│   ├── SizeOfImage              = 0x02A3_0000
│   ├── SizeOfHeaders            = 0x0001_0000
│   ├── Subsystem                = 10（IMAGE_SUBSYSTEM_EFI_APPLICATION）
│   ├── DllCharacteristics       = 0x0100（NX_COMPAT）
│   ├── NumberOfRvaAndSizes      = 6
│   └── DataDirectories[6]       = 全 0（Export/Import/Resource/Exception/Cert/BaseReloc）
└── Section Table（0xF8 起，每项 40 字节）
    ├── .text：VirtualSize 0x021E_0000，VirtualAddress 0x0001_0000，
    │          SizeOfRawData 0x021E_0000，PointerToRawData 0x0001_0000，
    │          Characteristics 0x60000020（CNT_CODE|MEM_READ|MEM_EXECUTE）
    └── .data：VirtualSize 0x0084_0000，VirtualAddress 0x021F_0000，
               SizeOfRawData 0x0076_DA00，PointerToRawData 0x021F_0000，
               Characteristics 0xC0000040（CNT_INITIALIZED_DATA|MEM_READ|MEM_WRITE）

EFI stub 执行流程（drivers/firmware/efi/libstub/）
├── efi_pe_entry(handle, systab)（efi-stub-entry.c:35）
│   ├── WRITE_ONCE(efi_system_table, systab)
│   ├── 检查 systab->hdr.signature == EFI_SYSTEM_TABLE_SIGNATURE
│   │   └── 0x5453595320494249（"IBI SYST" 小端）
│   ├── efi_bs_call(handle_protocol, handle, LOADED_IMAGE_PROTOCOL_GUID, &image)
│   │   └── GUID = 5b1b31a1-9562-11d2-8e3f-00a0c969723b
│   ├── efi_handle_cmdline(image, &cmdline_ptr)（efi-stub.c:115）
│   │   └── efi_convert_cmdline(image) 从 image->load_options 取
│   │       "root=/dev/vda2 rw console=ttyAMA0 loglevel=2 panic=-1 init=/sbin/init"
│   ├── handle_kernel_image(&image_addr, &image_size, &reserve_addr, &reserve_size, image, handle)
│   │   （arm64-stub.c:17）
│   │   ├── 校验 image->image_base == _text；不对则告警并修正
│   │   ├── 校验 _text 按 SEGMENT_ALIGN（64 KiB）对齐
│   │   ├── kernel_size = _edata - _text
│   │   ├── kernel_codesize = __inittext_end - _text
│   │   ├── kernel_memsize = kernel_size + (_end - _edata)
│   │   ├── *reserve_size = kernel_memsize
│   │   ├── *image_addr = (unsigned long)_text
│   │   └── efi_kaslr_relocate_kernel(image_addr, reserve_addr, reserve_size,
│   │                                  kernel_size, kernel_codesize, kernel_memsize,
│   │                                  efi_kaslr_get_phys_seed(image_handle))
│   │       └── CONFIG_RANDOMIZE_BASE=y：按种子选择物理重定位地址；
│   │           实际 dmesg "KASLR enabled"；两次探针 Kernel code 起始不同
│   │           （0x4e0d0000 / 0x4f210000）
│   ├── kernel_image_offset = image_addr - image->image_base
│   └── efi_stub_common(handle, image, image_addr, cmdline_ptr)（efi-stub.c:153）
│       ├── check_platform_features()（arm64.c:58）
│       │   ├── VA_BITS_MIN >= 48（本机 VA_BITS=52/4K → VA_BITS_MIN=48）
│       │   │   && !system_needs_vamap() → efi_novamap = true
│       │   └── CONFIG_ARM64_4K_PAGES=y → 直接返回 EFI_SUCCESS
│       ├── setup_primary_display()（-display none，无显示）
│       ├── efi_retrieve_eventlog()
│       ├── efi_enable_reset_attack_mitigation()
│       ├── efi_load_initrd(...)（L4 无 initrd）
│       ├── efi_random_get_seed()
│       ├── efi_novamap |= !(runtime 支持 SetVirtualAddressMap)
│       ├── install_memreserve_table()
│       └── efi_boot_kernel(handle, image, image_addr, cmdline_ptr)（fdt.c:344）
│           ├── allocate_new_fdt_and_exit_boot()
│           │   ├── get_fdt()：从 EFI config table DEVICE_TREE_GUID 取 FDT
│           │   │   └── GUID = b1b621d5-f19c-41a5-830b-d9152c69aae0
│           │   ├── update_fdt()：写入 /chosen
│           │   │   ├── bootargs = cmdline
│           │   │   ├── linux,uefi-system-table
│           │   │   ├── linux,uefi-mmap-start / size / desc-size / desc-ver
│           │   │   └── kaslr-seed（若存在）
│           │   ├── efi_exit_boot_services()
│           │   └── efi_novamap=true → 跳过 SetVirtualAddressMap()
│           └── efi_enter_kernel(kernel_addr, fdt_addr, fdt_size)（arm64.c:131）
│               ├── enter_kernel = entrypoint + primary_entry_offset()
│               │   └── primary_entry_offset() = primary_entry - _text（arm64-stub.c:48）
│               └── enter_kernel(fdt_addr, 0, 0, 0)
│                   ├── x0 = FDT 物理地址
│                   ├── x1/x2/x3 = 0（Linux setup_arch 会检查）
│                   └── 进入 Linux primary_entry（EL1）
└── 说明：EFI stub 调用 efi_icache_sync()（caches_clean_inval_pou）同步 I-cache；
    EFI runtime 区域在 efi_novamap=true 时 virt_addr=phys_addr（1:1 映射）。
```

### 7.3 EFI 核心结构与实际配置表

```text
EFI 表头与系统表（include/linux/efi.h）
├── efi_table_hdr_t
│   ├── u64 signature
│   ├── u32 revision
│   ├── u32 headersize
│   ├── u32 crc32
│   └── u32 reserved
├── efi_system_table_t（AArch64 64-bit 布局）
│   ├── efi_table_hdr_t hdr
│   ├── unsigned long fw_vendor        # CHAR16* 厂商字符串物理地址
│   ├── u32 fw_revision
│   ├── unsigned long con_in_handle / con_in
│   ├── unsigned long con_out_handle / con_out
│   ├── unsigned long stderr_handle / stderr
│   ├── efi_runtime_services_t *runtime
│   ├── efi_boot_services_t *boottime
│   ├── unsigned long nr_tables
│   └── unsigned long tables           # efi_config_table_t 数组
├── efi_config_table_t
│   ├── efi_guid_t guid
│   └── void *table
├── efi_loaded_image_t
│   ├── u32 revision
│   ├── efi_handle_t parent_handle
│   ├── efi_system_table_t *system_table
│   ├── efi_handle_t device_handle
│   ├── efi_device_path_t *file_path
│   ├── void *reserved
│   ├── u32 load_options_size
│   ├── void *load_options
│   ├── void *image_base
│   ├── u64 image_size
│   ├── efi_memory_type_t image_code_type
│   ├── efi_memory_type_t image_data_type
│   └── efi_status_t (*unload)(efi_handle_t)
└── efi_memory_desc_t
    ├── u32 type
    ├── u32 pad
    ├── u64 phys_addr
    ├── u64 virt_addr
    ├── u64 num_pages
    ├── u64 attribute
    └── ...（ARM64 使用 40 字节描述符；EFI_MEMORY_RUNTIME 等属性）

实际 EFI 启动日志（L4 实测）
├── efi: EFI v2.7 by EDK II
├── efi: SMBIOS 3.0=0x5fed0000
├── efi: MEMATTR=0x5e899018
├── efi: ACPI 2.0=0x5cb43018
├── efi: RNG=0x5cb43898
├── efi: MEMRESERVE=0x5cb40a98
├── Remapping and enabling EFI services.
├── efivars: Registered efivars operations
├── rtc-efi rtc-efi.0: registered as rtc0
└── pstore: Registered efi_pstore as persistent store backend

EFI 配置表 GUID（include/linux/efi.h）
├── LOADED_IMAGE_PROTOCOL_GUID = 5b1b31a1-9562-11d2-8e3f-00a0c969723b
├── DEVICE_TREE_GUID           = b1b621d5-f19c-41a5-830b-d9152c69aae0
├── ACPI_20_TABLE_GUID         = 8868e871-e4f1-11d3-bc22-0080c73c8881
├── SMBIOS3_TABLE_GUID         = f2fd1544-9794-4a2c-992e-e5bbcf20e394
├── EFI_MEMORY_ATTRIBUTES_TABLE_GUID = dcfa911d-26eb-469f-a220-38b7dc461220
├── LINUX_EFI_MEMRESERVE_TABLE_GUID  = 888eb0c6-8ede-4ff5-a8f0-9aee5cb977c2
└── EFI_RNG_PROTOCOL_GUID      = 3152bca5-eade-433d-862e-c01cdc291f44

实际 EFI 运行时行为
├── efi_novamap = true（VA_BITS_MIN>=48，非 Ampere）
│   ├── 不调用 SetVirtualAddressMap
│   ├── EFI_MEMORY_RUNTIME 区域 virt_addr = phys_addr
│   └── Linux 在 efi_mm 中建立 1:1 runtime 映射
├── rtc-efi：EFI Runtime Services GetTime/SetTime 提供 RTC
├── efivars：pflash1 上的变量存储（AAVMF vars FV）
├── efi_pstore：EFI 变量持久化
└── 说明：ACPI 2.0 配置表指针指向 RSDP（0x5cb43018），Linux 由此解析 XSDT/表集合。
```

### 7.4 Linux arm64 入口、setup_arch 与 ACPI 路径

```text
head.S 主路径（arch/arm64/kernel/head.S）
├── primary_entry()（head.S:85）
│   ├── record_mmu_state()
│   │   ├── 读 CurrentEL
│   │   ├── 读 SCTLR_EL1（或 EL2）
│   │   ├── 检查 EE 位/端序
│   │   └── 记录 M/C 位到 x19（是否 MMU on）
│   ├── preserve_boot_args()
│   │   ├── x21 = x0（FDT 物理地址）
│   │   └── 保存 x0..x3 到 boot_args[4]
│   ├── 切到 early_init_stack
│   ├── __pi_create_init_idmap()
│   │   └── 建立早期恒等映射页表（IDMAP_VA_BITS=48，4K，5级页表）
│   ├── init_kernel_el()
│   │   ├── 读 CurrentEL
│   │   ├── 若 EL1：INIT_SCTLR_EL1_MMU_OFF、INIT_PSTATE_EL1=0x3C5、
│   │   │           ELR_EL1=lr、ERET → EL1h
│   │   └── 若 EL2：init_el2（本机不经过；EL2 关闭）
│   ├── __cpu_setup()（arch/arm64/mm/proc.S:487）
│   │   ├── tlbi vmalle1 + dsb nsh
│   │   ├── CPACR_EL1 = 0
│   │   ├── MDSCR_EL1 = MDSCR_EL1_TDCC
│   │   ├── reset_pmuserenr_el0 / reset_amuserenr_el0
│   │   ├── MAIR_EL1 = MAIR_EL1_SET
│   │   ├── TCR_EL1 = TCR_T0SZ(48)|TCR_T1SZ(48)|缓存|共享|TG|KASLR|AS|TBI0|A1
│   │   │              + 52-bit VA 分支：T1SZ(12)、DS=1（LPA2）
│   │   │              + TCR_IPS(52-bit PA)、HA/HD 等
│   │   ├── TCR2_EL1 = 0（或 HAFT）
│   │   ├── SCTLR_EL1 初始化（INIT_SCTLR_EL1_MMU_ON 最终值）
│   │   └── 返回 SCTLR 值供 __enable_mmu 使用
│   └── __primary_switch()
│       ├── __enable_mmu：写 SCTLR_EL1.M/C/I 等并 ISB
│       ├── __pi_early_map_kernel：建立内核映射/重定位
│       └── br __primary_switched
├── __primary_switched()（head.S:220）
│   ├── init_task（init_cpu_task）
│   ├── VBAR_EL1 = vectors
│   ├── __fdt_pointer = x21
│   ├── kimage_voffset = _text - x0（虚实偏移）
│   ├── set_cpu_boot_mode_flag(x20)
│   ├── finalise_el2()
│   └── bl start_kernel
└── 说明：EFI stub 进入时 x0=FDT、x1..x3=0；head.S 最终检查 boot_args[1..3] 为 0。

setup_arch()（arch/arm64/kernel/setup.c:281）
├── setup_initial_init_mm(_text, _etext, _edata, _end)
├── *cmdline_p = boot_command_line
├── kaslr_init()
├── early_fixmap_init() / early_ioremap_init()
├── setup_machine_fdt(__fdt_pointer)（setup.c:170）
│   ├── fixmap_remap_fdt(dt_phys, &size, PAGE_KERNEL)
│   ├── memblock_reserve(dt_phys, size)
│   ├── early_init_dt_scan(dt_virt, dt_phys) → 早期扫描 memory/chosen 等
│   ├── fixmap_remap_fdt(..., PAGE_KERNEL_RO)
│   └── 若 /model 存在：pr_info("Machine model: ...")
├── jump_label_init()
├── parse_early_param()（解析 console=ttyAMA0 等）
├── local_daif_restore(DAIF_PROCCTX_NOIRQ)
├── cpu_uninstall_idmap()
├── efi_init()
│   ├── 读取 EFI system table/config tables
│   ├── 记录 ACPI 2.0/SMBIOS3/MEMATTR/RNG/MEMRESERVE 指针
│   └── 建立 EFI 内存映射
├── arm64_memblock_init()
├── paging_init()
├── acpi_table_upgrade()
├── acpi_boot_table_init()
│   ├── 解析 RSDP/XSDT，加载 DSDT/FADT/MADT/PPTT/GTDT/MCFG/SPCR/DBG2/IORT
│   ├── 本机 ACPI 有效 → acpi_disabled = false
│   └── 因此不会调用 unflatten_device_tree()；/sys/firmware/devicetree/base 不存在
├── bootmem_init()
├── kasan_init()
├── request_standard_resources()
├── early_ioremap_reset()
├── if (acpi_disabled) psci_dt_init(); else psci_acpi_init()
│   └── 本机 psci_acpi_init()：FADT PSCI+HVC → set_conduit(HVC) → psci_probe()
├── arm64_rsi_init()
├── init_bootcpu_ops()
├── smp_init_cpus()
├── smp_build_mpidr_hash()
└── 检查 boot_args[1..3] 必须为 0

实际设备发现路径（ACPI）
├── GICv2：MADT APIC（GICD/GICC/MSI Frame）→ gic_acpi_init
├── Timer：GTDT → arch_timer_acpi_init；虚拟定时器 IRQ 27
├── PSCI：FADT ARM_BOOT_ARCH → psci_acpi_init（HVC）
├── UART：SPCR（earlycon）+ DSDT COM0 ARMH0011 → amba-pl011 → ttyAMA0
├── fw_cfg：DSDT FWCF QEMU0002 → qemu_fw_cfg
├── virtio-mmio：DSDT VR00..VR31 LNRO0005（空槽，不注册）
├── PCIe：MCFG + DSDT PCI0/RES0 → pci-host-generic + GPEX
├── GED：DSDT GED ACPI0013 → evged → ACPI:Ged
├── PWRB：DSDT PWRB PNP0C0C → acpi_button
├── RTC：DSDT 无 RTC → EFI runtime → rtc-efi
└── 说明：FDT 仍被早期解析，但设备模型由 ACPI 主导；两套数据不冲突。
```

### 7.5 GRUB standalone arm64-efi 与 AAVMF 引导

```text
AAVMF 固件（pflash0，edk2-stable202408-prebuilt.qemu.org）
├── 版本日志："UEFI firmware (version edk2-stable202408-prebuilt.qemu.org
│             built at 16:28:50 on Sep 12 2024)"
├── 非致命日志：ArmTrngLib 未初始化；Tcg2/TPM2 Not Found；
│               "Image type X64 can't be loaded on AARCH64 UEFI system."
├── 固件使用 fw_cfg 获取 ACPI/SMBIOS 表并安装到 EFI 配置表
├── BdsDxe 枚举 PCIe：
│   ├── "BdsDxe: loading Boot0001 \"UEFI Misc Device\" from PciRoot(0x0)/Pci(0x1,0x0)"
│   └── "BdsDxe: starting Boot0001 \"UEFI Misc Device\" from PciRoot(0x0)/Pci(0x1,0x0)"
└── 从 virtio-blk 磁盘 p1 FAT32 ESP 读取 \EFI\BOOT\BOOTAA64.EFI

GRUB 镜像
├── 文件：build/targets/aarch64/lfs-build/chapter11-diskboot/BOOTAA64.EFI
├── 大小：4,358,144 B
├── SHA256：00d106a641e1ca345edd0070326c27b5ba93d7d608253fb7e0ca061bf407de32
├── 格式：PE32+ AArch64 EFI application（GRUB 2.14 arm64-efi）
├── 模块：part_gpt part_msdos fat ext2 normal linux boot search search_fs_file
│         search_fs_uuid search_label echo serial terminal test configfile
└── 内嵌 grub.cfg（boot/grub/grub.cfg）
    ├── set timeout=0
    ├── set default=0
    ├── echo GRUB_START
    ├── search --no-floppy --file --set=root /boot/Image-7.1.8
    ├── echo GRUB_ROOT=$root
    ├── linux /boot/Image-7.1.8 root=/dev/vda2 rw console=ttyAMA0 loglevel=2
    │       panic=-1 init=/sbin/init
    ├── echo GRUB_LINUX_OK
    └── boot

实际 GRUB 行为/日志（L4 实测）
├── AAVMF 以 EFI 应用方式加载 BOOTAA64.EFI
├── GRUB 解析 GPT，定位 ext4 p2
├── search 找到 /boot/Image-7.1.8 → GRUB_ROOT=hd0,gpt2
├── linux 命令读取 PE32+ Image，准备 cmdline
├── GRUB_LINUX_OK
└── boot → 以 EFI LoadImage/StartImage 方式进入 Image 的 PE 入口
    └── PE AddressOfEntryPoint = 0x0216_79A0（__efistub_efi_pe_entry）
```

### 7.6 FDT 数据结构与 QEMU virt 实际设备树

```text
DTB 头（通过 `-machine virt,dumpdtb=$TMP_ROOT/aarch64-virt-fw.dtb` + pflash 导出）
├── magic           = 0xD00DFEED
├── totalsize       = 0x0010_0000（1 MiB）
├── off_dt_struct   = 0x0000_0040
├── off_dt_strings  = 0x0000_1A7C（6780）
├── off_mem_rsvmap  = 0x0000_0030
├── version         = 17
├── last_comp_version = 16
├── boot_cpuid_phys = 0
├── size_dt_strings = 0x0000_019B（411）
└── size_dt_struct  = 0x0000_1A3C（6716）

QEMU 放置与传递
├── arm_setup_firmware_boot(): info->dtb_start = info->loader_start = 0x4000_0000
├── virt_machine_done(): arm_load_dtb(0x4000_0000, ...)
├── AAVMF 读取 0x4000_0000 的 DTB，并作为 EFI config table DEVICE_TREE_GUID 传递
├── Linux EFI stub update_fdt() 写入 /chosen 后传给内核
└── Linux setup_machine_fdt(__fdt_pointer) 早期解析

实际 FDT 树（节选；所有值来自 dumpdtb 反编译）
/ {
├── interrupt-parent = <0x8002>;
├── dma-coherent;
├── model = "linux,dummy-virt";
├── #size-cells = <0x02>;
├── #address-cells = <0x02>;
├── compatible = "linux,dummy-virt";
├── psci {
│   ├── migrate = <0xc4000005>;
│   ├── cpu_on = <0xc4000003>;
│   ├── cpu_off = <0x84000002>;
│   ├── cpu_suspend = <0xc4000001>;
│   ├── method = "hvc";
│   └── compatible = "arm,psci-1.0", "arm,psci-0.2", "arm,psci";
│   };
├── memory@40000000 {
│   ├── reg = <0x00 0x40000000 0x00 0x20000000>;
│   └── device_type = "memory";
│   };
├── platform-bus@c000000 {
│   ├── interrupt-parent = <0x8002>;
│   ├── ranges = <0x00 0x00 0x0c000000 0x2000000>;
│   ├── #address-cells = <0x01>;
│   ├── #size-cells = <0x01>;
│   └── compatible = "qemu,platform", "simple-bus";
│   };
├── fw-cfg@9020000 {
│   ├── dma-coherent;
│   ├── reg = <0x00 0x09020000 0x00 0x18>;
│   └── compatible = "qemu,fw-cfg-mmio";
│   };
├── virtio_mmio@a000000 .. virtio_mmio@a003e00（32 个节点）
│   ├── 例：virtio_mmio@a000000
│   │   ├── dma-coherent;
│   │   ├── interrupts = <0x00 0x10 0x01>;
│   │   ├── reg = <0x00 0x0a000000 0x00 0x200>;
│   │   └── compatible = "virtio,mmio";
│   └── 地址/中断：0x0A00_0000 + i*0x200；SPI 16+i；flags 1（edge）
├── pcie@10000000 {
│   ├── interrupt-map-mask = <0x1800 0x00 0x00 0x07>;
│   ├── interrupt-map = ...（映射到 GIC SPI 3..6）
│   ├── #interrupt-cells = <0x01>;
│   ├── ranges
│   │   ├── I/O：0x01000000, child 0, parent 0x3eff0000, size 0x10000
│   │   ├── MMIO32：0x02000000, child 0x10000000, parent 0x10000000,
│   │   │           size 0x2eff0000
│   │   └── MMIO64：0x03000000, child 0x80_0000_0000, parent 0x80_0000_0000,
│   │               size 0x80_0000_0000
│   ├── reg = <0x40 0x10000000 0x00 0x10000000>;
│   ├── msi-map = <0x00 0x8003 0x00 0x10000>;
│   ├── dma-coherent;
│   ├── bus-range = <0x00 0xff>;
│   ├── linux,pci-domain = <0x00>;
│   ├── #size-cells = <0x02>;
│   ├── #address-cells = <0x03>;
│   ├── device_type = "pci";
│   └── compatible = "pci-host-ecam-generic";
│   };
├── pl031@9010000 {
│   ├── clock-names = "apb_pclk";
│   ├── clocks = <0x8000>;
│   ├── interrupts = <0x00 0x02 0x04>;
│   ├── reg = <0x00 0x09010000 0x00 0x1000>;
│   └── compatible = "arm,pl031", "arm,primecell";
│   };
├── pl011@9000000 {
│   ├── clock-names = "uartclk", "apb_pclk";
│   ├── clocks = <0x8000 0x8000>;
│   ├── interrupts = <0x00 0x01 0x04>;
│   ├── reg = <0x00 0x09000000 0x00 0x1000>;
│   └── compatible = "arm,pl011", "arm,primecell";
│   };
├── pmu {
│   ├── interrupts = <0x01 0x07 0x104>;
│   └── compatible = "arm,armv8-pmuv3";
│   };
├── intc@8000000 {
│   ├── phandle = <0x8002>;
│   ├── reg = <0x00 0x08000000 0x00 0x10000
│   │          0x00 0x08010000 0x00 0x10000>;
│   ├── compatible = "arm,cortex-a15-gic";
│   ├── ranges;
│   ├── #size-cells = <0x02>;
│   ├── #address-cells = <0x02>;
│   ├── interrupt-controller;
│   ├── #interrupt-cells = <0x03>;
│   └── v2m@8020000 {
│       ├── phandle = <0x8003>;
│       ├── reg = <0x00 0x08020000 0x00 0x1000>;
│       ├── msi-controller;
│       └── compatible = "arm,gic-v2m-frame";
│       };
│   };
├── flash@0 {
│   ├── bank-width = <0x04>;
│   ├── reg = <0x00 0x00000000 0x00 0x04000000
│   │          0x00 0x04000000 0x00 0x04000000>;
│   └── compatible = "cfi-flash";
│   };
├── cpus {
│   ├── #size-cells = <0x00>;
│   ├── #address-cells = <0x01>;
│   ├── cpu-map { socket0 { cluster0 { core0 { cpu = <0x8001>; }; }; }; };
│   └── cpu@0 {
│       ├── phandle = <0x8001>;
│       ├── reg = <0x00>;
│       ├── compatible = "arm,cortex-a57";
│       └── device_type = "cpu";
│       };
│   };
├── timer {
│   ├── interrupts = <0x01 0x0d 0x104 0x01 0x0e 0x104
│   │                 0x01 0x0b 0x104 0x01 0x0a 0x104>;
│   ├── always-on;
│   └── compatible = "arm,armv8-timer", "arm,armv7-timer";
│   };
├── apb-pclk {
│   ├── phandle = <0x8000>;
│   ├── clock-output-names = "clk24mhz";
│   ├── clock-frequency = <0x016e3600>（24 MHz）;
│   ├── #clock-cells = <0x00>;
│   └── compatible = "fixed-clock";
│   };
├── aliases {
│   └── serial0 = "/pl011@9000000";
│   };
└── chosen {
    ├── stdout-path = "/pl011@9000000";
    ├── rng-seed = <0xbf0625df 0x1db57a1e 0x5cdaf6ad 0x9d96b2ab
    │                0x1c8fe852 0xf9dc3a1f 0x76add16c 0x87c58c34>;
    └── kaslr-seed = <0xa2df689e 0x6c60c2b>（u64 0xa2df689e06c60c2b）;
    };
}

实际 FDT 未包含（与无 firmware 直接启动 DTB 的差异）
├── 无 /pl061@9030000、无 /gpio-keys（因走 create_acpi_ged，不走 create_gpio_devices）
├── 无 /gpio-keys 的 power-button 节点
└── 说明：/pl031 仍在 FDT 中，但 ACPI 路径下 Linux 不 unflatten DT，故不绑定 PL031。
```

### 7.7 ACPI 表结构（QEMU hw/arm/virt-acpi-build.c + Linux include/acpi/）

```text
ACPI 公共表头（36 字节）
├── 0x00 signature[4]     # "RSDP"/"XSDT"/"FACP"/"APIC"/"PPTT"/"GTDT"/"MCFG"/"SPCR"/"DBG2"/"IORT"
├── 0x04 length u32
├── 0x08 revision u8
├── 0x09 checksum u8
├── 0x0A oem_id[6]        # 实际 "BOCHS "
├── 0x10 oem_table_id[8]  # 实际 "BXPC    "
├── 0x18 oem_revision u32 # 实际 1
├── 0x1C creator_id[4]    # 实际 "BXPC"
└── 0x20 creator_revision u32 # 实际 1

实际 ACPI 表集合（dmesg 实测）
├── RSDP 0x5CB4_3018  len 0x24  rev 2  "BOCHS  BXPC"
├── XSDT 0x5CB4_3F18  len 0x64  rev 1
├── FACP 0x5CB4_3B18  len 0x114 rev 6
├── DSDT 0x5CB4_1018  len 0x144C rev 2
├── APIC 0x5CB4_3C98  len 0xAC  rev 4
├── PPTT 0x5CB4_3D98  len 0x4C  rev 2
├── GTDT 0x5CB4_3E18  len 0x68  rev 3
├── MCFG 0x5CB4_3098  len 0x3C  rev 1
├── SPCR 0x5CB4_3A18  len 0x50  rev 2
├── DBG2 0x5CB4_3A98  len 0x57  rev 0
└── IORT 0x5CB4_3798  len 0x80  rev 3
    └── 说明：RSDP/XSDT 之外共 9 个表；DSDT 由 FADT.X_DSDT 指向，不在 XSDT 中。

RSDP（rev 2，36 字节；0x5CB4_3018）
├── signature = "RSD PTR "
├── checksum
├── oem_id = "BOCHS "
├── oem_table_id = "BXPC"
├── revision = 2
├── rsdt_address = 0（不使用 RSDT）
├── length = 36
├── xsdt_address = 0x5CB4_3F18
├── extended_checksum
└── reserved[3] = 0

XSDT（0x5CB4_3F18，len 0x64 = 36 + 8*8）
├── Header
└── 8 个表项（按 QEMU 构建顺序，内容对应实际地址）
    ├── FACP 0x5CB4_3B18
    ├── APIC 0x5CB4_3C98
    ├── PPTT 0x5CB4_3D98
    ├── GTDT 0x5CB4_3E18
    ├── MCFG 0x5CB4_3098
    ├── SPCR 0x5CB4_3A18
    ├── DBG2 0x5CB4_3A98
    └── IORT 0x5CB4_3798

FADT（FACP，0x5CB4_3B18，len 0x114，rev 6，minor 3）
├── FIRMWARE_CTRL = 0（无 FACS）
├── DSDT = 0（32-bit 地址）
├── X_DSDT = 0x5CB4_1018（实际 DSDT）
├── Flags = 0x0010_0000（bit20 = ACPI_FADT_HW_REDUCED_ACPI）
├── ARM_BOOT_ARCH = 0x0003（bit0 PSCI_COMPLIANT, bit1 PSCI_USE_HVC）
├── ResetRegister/ResetValue = 0（未实现）
├── SleepControl/SleepStatus = 0（未实现 S5 控制）
├── PM1/PM2/PMTimer/GPE 寄存器 = 0（HW-reduced）
└── 说明：Linux 设 acpi_gbl_reduced_hardware=true；不安装固定事件/SCI；
    GED 负责平台事件；关机由 PSCI SYSTEM_OFF 完成。

DSDT（0x5CB4_1018，len 0x144C，rev 2）
├── \_SB.C000
│   ├── _HID = "ACPI0007"
│   ├── _UID = 0
│   └── CPU 设备（单核）
├── \_SB.COM0
│   ├── _HID = "ARMH0011"
│   ├── _UID = 0
│   └── _CRS：memory32 0x0900_0000/0x1000 + interrupt 33 Level High
├── \_SB.FWCF
│   ├── _HID = "QEMU0002"
│   ├── _STA = 0xB（present/functioning/decoding/not shown）
│   ├── _CCA = 1
│   └── _CRS：memory32 0x0902_0000/0x18
├── \_SB.VR00 .. VR31（32 个）
│   ├── _HID = "LNRO0005"
│   ├── _UID = 0..31
│   ├── _CCA = 1
│   └── _CRS：memory32 0x0A00_0000+i*0x200/0x200 + interrupt (48+i) Level High
├── \_SB.PCI0
│   ├── _HID = "PNP0A08", _CID = "PNP0A03"
│   ├── _SEG=0, _BBN=0, _UID=0, _STR="PCIe 0 Device", _CCA=1
│   ├── _CBA = 0x40_1000_0000
│   ├── _CRS：bus 0..255；MMIO32 0x10000000..0x3efeffff；
│   │         I/O 0..0xffff（translation 0x3eff0000）；MMIO64 0x8000000000..0xffffffffff
│   ├── _PRT：L000..L003 -> GSIV 35..38
│   ├── _OSC/_DSM（PCIe host bridge）
│   └── RES0
│       ├── _HID = "PNP0C02"
│       └── _CRS：ECAM 0x40_1000_0000..0x40_1FFF_FFFF
├── \_SB.GED
│   ├── _HID = "ACPI0013", _UID = "GED"
│   ├── _CRS：interrupt 41 Edge ActiveHigh
│   ├── EREG：SystemMemory 0x0908_0000，长度 4
│   ├── ESEL：32-bit field
│   └── _EVT：bit1 → Notify PWRB 0x80；bit5 → Notify GEDD 0x80
├── \_SB.PWRB
│   ├── _HID = "PNP0C0C", _UID = 0
├── \_SB.GEDD
│   ├── _HID = "PNP0C33", _UID = 0
└── 实际不存在
    ├── 无 RTC 设备（UEFI 拥有 RTC，QEMU 不生成）
    ├── 无 GPO0（PL061；因为走 GED）
    ├── 无 FLS0/FLS1（acpi_expose_flash=false）
    ├── 无 TPM0（未配置 TPM）
    └── 无 CXLM（无 CXL）

MADT / GTDT / MCFG / SPCR / DBG2 / IORT / PPTT
├── MADT（APIC，0x5CB43C98，len 0xAC，rev 4）
│   ├── GICD type 0x0C len 24：id=0, base=0x0800_0000, version=2
│   ├── GICC type 0x0B len 80：if=0, uid=0, flags=1, perf GSIV=23,
│   │   base=0x0801_0000, GICV=0x0804_0000, GICH=0x0803_0000,
│   │   vgic=0, gicr=0, mpidr=0, efficiency=0
│   └── GIC MSI Frame type 0x0D len 24：base=0x0802_0000, flags=1,
│       spi_count=64, spi_base=80
├── GTDT（0x5CB43E18，len 0x68，rev 3）
│   ├── CntControlBase=0xFFFF_FFFF_FFFF_FFFF
│   ├── Secure EL1 GSIV=29 flags=0
│   ├── NS EL1 GSIV=30 flags=4（Always-on）
│   ├── Virtual GSIV=27 flags=0
│   ├── NS EL2 GSIV=26 flags=0
│   ├── CntReadBase=0xFFFF_FFFF_FFFF_FFFF
│   ├── Platform Timer Count=0, Offset=0
│   └── Virtual EL2 Timer GSIV=0 flags=0
├── MCFG（0x5CB43098，len 0x3C，rev 1）
│   └── Base=0x40_1000_0000, Segment=0, StartBus=0, EndBus=0xFF
├── SPCR（0x5CB43A18，len 0x50，rev 2）
│   ├── interface=3（PL011）
│   ├── GAS：SystemMemory, width=32, size=3, addr=0x0900_0000
│   ├── interrupt_type=0x08（ARM GIC）
│   ├── interrupt=33
│   ├── baud=3（9600）, parity=0, stop=1, flow=2（RTS/CTS）
│   ├── terminal=0（VT100）, language=0
│   └── PCI IDs=0xFFFF
├── DBG2（0x5CB43A98，len 0x57，rev 0）
│   ├── OffsetDbgDeviceInfo=44, Number=1
│   ├── PortType=0x8000 Serial, Subtype=3 ARM PL011
│   ├── GAS：0x0900_0000 / 0x1000
│   └── Namespace="COM0\0"
├── IORT（0x5CB43798，len 0x80，rev 3）
│   ├── Node count=2, node offset=48
│   ├── Node 0：ITS Group type 0 len 24 rev 1 id 0,
│   │           ID mappings=0, ref=0, Number ITS=1, ITS ID=0
│   └── Node 1：Root Complex type 2 len 56 rev 3 id 1,
│               ID mappings=1, ref=0x24, memory properties=1（coherent）,
│               ATS attributes=0, PCI segment=0,
│               ID mapping 0..0xFFFF -> output ref 0x30（ITS Group）
└── PPTT（0x5CB43D98，len 0x4C，rev 2）
    ├── Node 0（root）：type 0 len 20 flags 0x1, parent 0, ACPI ID 0,
    │                   number private resources 0
    └── Node 1（leaf）：type 0 len 20 flags 0x0A（ACPI ID valid + leaf）,
                        parent 0x24, ACPI ID 0, number private resources 0
```

### 7.8 SMBIOS 数据结构（QEMU hw/smbios/ + Linux DMI）

```text
SMBIOS 3.0 入口（EFI config table SMBIOS3_TABLE_GUID）
├── EFI 配置表指针：0x5FED_0000（dmesg: SMBIOS 3.0=0x5fed0000）
├── QEMU 通过 fw_cfg 文件提供：
│   ├── etc/smbios/smbios-tables   # 结构表
│   └── etc/smbios/smbios-anchor   # SMBIOS 3.0 入口锚点
├── SMBIOS 3.0 入口结构（struct smbios_30_entry_point）
│   ├── anchor_string[5] = "_SM3_"
│   ├── checksum
│   ├── length = sizeof(struct smbios_30_entry_point)
│   ├── entry_point_revision = 1
│   ├── reserved
│   ├── smbios_major_version = 3
│   ├── smbios_minor_version = 0
│   ├── smbios_doc_rev = 0
│   ├── structure_table_max_size
│   ├── checksum
│   └── structure_table_address = u64
└── 实际 dmesg
    ├── "DMI: SMBIOS 3.0.0 present."
    ├── "DMI: QEMU QEMU Virtual Machine, BIOS edk2-stable202408-prebuilt.qemu.org 08/13/2024"
    └── "DMI: Memory slots populated: 1/1"

QEMU 构建的 SMBIOS 结构类型（hw/smbios/smbios.c: smbios_get_tables_ep）
├── Type 0  BIOS Information
├── Type 1  System Information
├── Type 2  Baseboard Information
├── Type 3  System Enclosure
├── Type 4  Processor Information（1 个 socket/CPU）
├── Type 8  Port Connector
├── Type 9  System Slots
├── Type 11 OEM Strings
├── Type 16 Physical Memory Array
├── Type 17 Memory Device（1 个 DIMM）
├── Type 19 Memory Array Mapped Address
├── Type 32 System Boot Information
├── Type 38 IPMI Device Information（仅当挂 IPMI 设备时生成；L4 无）
├── Type 41 Onboard Devices Extended Information（仅当配置时生成；L4 无）
└── Type 127 End-of-Table
    └── 实际 L4 存在：0,1,2,3,4,8,9,11,16,17,19,32,127；无 38/41。

SMBIOS 字符串（实际 DMI）
├── System manufacturer = "QEMU"
├── System product name   = "QEMU Virtual Machine"
├── BIOS vendor/version   = "edk2-stable202408-prebuilt.qemu.org"
├── BIOS date             = "08/13/2024"
└── Memory slots          = 1/1 populated
```

## 8. 块盘与文件系统数据结构

### 8.1 保护 MBR 与 GPT（block/partitions/efi.h + 实际 lfs-aarch64-disk.img）

```text
磁盘镜像
├── 路径：build/targets/aarch64/lfs-build/chapter11-diskboot/lfs-aarch64-disk.img
├── 大小：4,365,221,888 B = 8,525,824 × 512 B（4.07 GiB）
├── 逻辑扇区：512 B
└── 分区：p1 FAT32 ESP 64 MiB + p2 ext4 root 4 GiB

保护 MBR（LBA 0，offset 0x0）
├── 0x1BE 分区项 0：type = 0xEE（GPT Protective），start LBA=1，size=0xFFFFFFFF
└── 0x1FE 签名 = 0xAA55

GPT 头（LBA 1，offset 0x200；实际值）
├── signature = "EFI PART"
├── revision = 0x0001_0000（1.0）
├── header_size = 92
├── header_crc32 = 0x1D1F_A18F
├── reserved = 0
├── current_lba = 1
├── backup_lba = 8,525,823（磁盘最后一个 LBA）
├── first_usable_lba = 2,048
├── last_usable_lba = 8,525,790
├── disk_guid = 11111111-2222-3333-4444-555555555555
│   └── 原始字节：11 11 11 11 22 22 33 33 44 44 55 55 55 55 55 55
├── partition_entry_lba = 2
├── num_partition_entries = 128
├── sizeof_partition_entry = 128
└── partition_entry_array_crc32 = 0xC3C4_792E

GPT 分区项（从 LBA 2 起，128 × 128 B；实际值）
├── p1（EFI System）
│   ├── type_guid = C12A7328-F81F-11D2-BA4B-00A0C93EC93B
│   ├── unique_guid = 22222222-3333-4444-5555-666666666666
│   ├── first_lba = 2,048
│   ├── last_lba = 133,119
│   ├── attributes = 0
│   ├── name = "EFI System"（UTF-16LE）
│   └── 大小：131,072 sectors × 512 = 67,108,864 B（64 MiB）
└── p2（LFS root）
    ├── type_guid = 0FC63DAF-8483-4772-8E79-3D69D8477DE4（Linux filesystem）
    ├── unique_guid = 33333333-4444-5555-6666-777777777777
    ├── first_lba = 133,120
    ├── last_lba = 8,521,727
    ├── attributes = 0
    ├── name = "LFS root"（UTF-16LE）
    └── 大小：8,388,608 sectors × 512 = 4,294,967,296 B（4 GiB）

GPT 分区项结构（block/partitions/efi.h: gpt_partition_entry）
├── efi_guid_t partition_type_guid
├── efi_guid_t unique_partition_guid
├── __le64 starting_lba
├── __le64 ending_lba
├── __le64 attributes
└── __le16 partition_name[36]（72 字节 UTF-16LE）

布局关系
├── LBA 0：保护 MBR
├── LBA 1：主 GPT 头
├── LBA 2..33：128 个分区项（128*128=16384 B=32 sectors）
├── LBA 34..2047：对齐填充（p1 从 LBA 2048 开始，1 MiB 对齐）
├── LBA 2048..133119：p1 FAT32 ESP
├── LBA 133120..8521727：p2 ext4 root
├── LBA 8521728..8525790：末尾空闲/对齐
├── LBA 8525791..8525822：备份分区项数组
└── LBA 8525823：备份 GPT 头
```

### 8.2 FAT32 ESP 结构（Linux include/uapi/linux/msdos_fs.h + 实际 BPB）

```text
ESP 位置与大小
├── 分区 p1：LBA 2048 起，131,072 sectors（64 MiB）
├── 字节偏移：2048 * 512 = 0x0010_0000（1 MiB）
└── 文件系统：FAT32（mkfs.fat）

实际 BPB（FAT32 引导扇区，分区 offset 0）
├── 0x00 jump = EB 58 90
├── 0x03 OEM name = "mkfs.fat"
├── 0x0B bytes_per_sector = 512
├── 0x0D sectors_per_cluster = 1
├── 0x0E reserved_sector_count = 32
├── 0x10 num_fats = 2
├── 0x11 root_entry_count = 0（FAT32 使用根目录簇）
├── 0x13 total_sectors_16 = 0
├── 0x15 media = 0xF8
├── 0x16 fat_size_16 = 0
├── 0x18 sectors_per_track = 32
├── 0x1A num_heads = 8
├── 0x1C hidden_sectors = 0
├── 0x20 total_sectors_32 = 131,072
├── 0x24 fat_size_32 = 1,009（每个 FAT 的扇区数）
├── 0x28 ext_flags = 0
├── 0x2A fs_version = 0
├── 0x2C root_cluster = 2
├── 0x30 fs_info = 1（FSInfo 扇区）
├── 0x32 backup_boot_sector = 6
├── 0x34 reserved[12] = 0
├── 0x40 drive_number = 0x80
├── 0x41 reserved1 = 0
├── 0x42 boot_signature = 0x29
├── 0x43 volume_id = 0x6955B900
├── 0x47 volume_label = "LFSESP     "（11 字节）
├── 0x52 file_system_type = "FAT32   "（8 字节）
└── 0x1FE signature = 0xAA55

FSInfo（扇区 1，分区 offset 0x200）
├── 0x000 lead_signature = 0x41615252
├── 0x1E4 struct_signature = 0x61417272
├── 0x1E8 free_count = 120,507
├── 0x1EC next_free = 8,516
└── 0x1FC trail_signature = 0xAA550000

FAT32 几何（由 BPB 推导）
├── 保留区：32 sectors（16 KiB）
├── FAT1：32..1040（1009 sectors）
├── FAT2：1041..2049（1009 sectors）
├── 数据区：2050..131071（129,022 sectors）
├── 每簇 1 sector = 512 B
├── 数据簇数 ≈ 129,022（< 2^28，符合 FAT32）
├── 根目录簇：cluster 2（数据区第 0 个簇）
└── FAT 表项：32-bit，低 28 位为下一簇号，0x0FFFFFF8..0x0FFFFFFF 为 EOF

ESP 目录/文件（实际）
├── 根目录 cluster 2
│   └── EFI/（目录）
│       └── BOOT/（目录）
│           └── BOOTAA64.EFI（4,358,144 B）
└── BOOTAA64.EFI
    ├── 类型：PE32+ AArch64 EFI application（GRUB 2.14）
    ├── SHA256：00d106a641e1ca345edd0070326c27b5ba93d7d608253fb7e0ca061bf407de32
    ├── 路径：/EFI/BOOT/BOOTAA64.EFI
    └── AAVMF BdsDxe 从该路径加载

目录项（FAT 32 字节，8.3 名 + 属性 + 首簇 + 大小）
├── 0x00 name[11]（8.3，NUL/空格填充）
├── 0x0B attr（0x10=DIRECTORY, 0x20=ARCHIVE）
├── 0x0C reserved
├── 0x0D create_time_tenth
├── 0x0E create_time / create_date
├── 0x12 last_access_date
├── 0x14 first_cluster_high（FAT32）
├── 0x16 write_time / write_date
├── 0x1A first_cluster_low（FAT32）
└── 0x1C file_size（u32）
```

### 8.3 ext4 根文件系统（fs/ext4/ext4.h + 实际 superblock/inode）

```text
根分区位置与大小
├── 分区 p2：LBA 133,120 起，8,388,608 sectors（4 GiB）
├── 字节偏移：133120 * 512 = 0x0280_0000（40 MiB）
├── 镜像：build/targets/aarch64/lfs-build/chapter11-diskboot/rootfs-disk.img
└── 大小：4,294,967,296 B（4 GiB）

实际 ext4 superblock（分区 offset 1024，1 KiB）
├── s_inodes_count = 262,144
├── s_blocks_count_lo = 1,048,576
├── s_r_blocks_count_lo = 52,428
├── s_free_blocks_count_lo = 843,451
├── s_free_inodes_count = 251,742
├── s_first_data_block = 0
├── s_log_block_size = 2 → 1024 << 2 = 4,096 B
├── s_log_cluster_size = 2 → 4,096 B
├── s_blocks_per_group = 32,768
├── s_clusters_per_group = 32,768
├── s_inodes_per_group = 8,192
├── s_mtime / s_wtime = 0（镜像生成时）
├── s_mnt_count = 0
├── s_max_mnt_count = 0xFFFF（-1，不限制）
├── s_magic = 0xEF53
├── s_state = 1（clean）
├── s_errors = 1（continue）
├── s_minor_rev_level = 0
├── s_lastcheck = 0x6955B900（2026-01-01 08:00:00）
├── s_checkinterval = 0
├── s_creator_os = 0（Linux）
├── s_rev_level = 1（dynamic）
├── s_def_resuid = 0, s_def_resgid = 0
├── s_first_ino = 11
├── s_inode_size = 256
├── s_block_group_nr = 0
├── s_feature_compat = 0x0000_103C
├── s_feature_incompat = 0x0000_22C2
├── s_feature_ro_compat = 0x0000_046B
├── s_uuid = 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10
├── s_volume_name = "aarch64-lfs"
├── s_last_mounted = 空
├── s_algorithm_usage_bitmap = 0
├── s_prealloc_blocks = 0
├── s_prealloc_dir_blocks = 0
├── s_journal_uuid = 空/0
├── s_journal_inum = 8
├── s_journal_dev = 0
├── s_last_orphan = 0
├── s_hash_seed = 00a9a925-46f5-419a-8414-279e78ac3164
├── s_def_hash_version = 1（half_md4）
├── s_jnl_backup_type = 1（inode blocks）
├── s_desc_size = 64
├── s_default_mount_opts = 0
├── s_first_meta_bg = 0
├── s_mkfs_time = 0x6955B900
├── s_jnl_blocks[17] = 日志备份信息
├── s_blocks_count_hi = 0
├── s_r_blocks_count_hi = 0
├── s_free_blocks_count_hi = 0
├── s_min_extra_isize = 32
├── s_want_extra_isize = 32
├── s_flags = 0x0002（signed directory hash）
├── s_raid_stride = 0
├── s_mmp_update_interval = 0
├── s_mmp_block = 0
├── s_raid_stripe_width = 0
├── s_log_groups_per_flex = 4 → flex_bg size 16
├── s_checksum_type = 1（crc32c）
├── s_encryption_level = 0
├── s_orphan_file_inum = 12
└── s_checksum = 0x1C6F_C6F6
    ├── s_checksum_seed = 0xF209_FCDF（元数据校验种子）
    └── 实际日志："EXT4-fs (vda2): mounted filesystem 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10 r/w"

ext4 特性位（实际）
├── COMPAT (0x103C)
│   ├── 0x0004 HAS_JOURNAL
│   ├── 0x0008 EXT_ATTR
│   ├── 0x0010 RESIZE_INODE
│   ├── 0x0020 DIR_INDEX
│   └── 0x1000 ORPHAN_FILE
├── INCOMPAT (0x22C2)
│   ├── 0x0002 FILETYPE
│   ├── 0x0040 EXTENTS
│   ├── 0x0080 64BIT
│   ├── 0x0200 FLEX_BG
│   └── 0x2000 METADATA_CSUM_SEED
└── RO_COMPAT (0x046B)
    ├── 0x0001 SPARSE_SUPER
    ├── 0x0002 LARGE_FILE
    ├── 0x0008 HUGE_FILE
    ├── 0x0020 DIR_NLINK
    ├── 0x0040 EXTRA_ISIZE
    └── 0x0400 METADATA_CSUM

ext4 几何/组
├── 块大小：4,096 B
├── 总块数：1,048,576
├── 每组块数：32,768 → 32 个块组（1,048,576 / 32,768）
├── 每组 inode：8,192 → 32 组 * 8,192 = 262,144
├── 组描述符大小：64 B
├── 保留 GDT 块：511
├── inode 大小：256 B
├── inode 表每块组：512 块（8192*256/4096）
├── flex_bg 大小：16 组
├── 日志 inode：8
├── orphan 文件 inode：12
├── 日志大小：64 MiB（16,384 块）
├── 日志块数：16,384
├── 日志序列：1
└── 日志起始：0

关键 inode（debugfs 实测）
├── /boot/Image-7.1.8
│   ├── inode = 10,384
│   ├── type = regular
│   ├── mode = 0644
│   ├── flags = 0x80000（EXT4_EXTENTS_FL）
│   ├── generation = 0
│   ├── uid/gid = 0/0
│   ├── size = 43,375,104 B
│   ├── links = 1
│   ├── blockcount = 81,672（512 B 扇区计数）
│   ├── extra_isize = 32
│   ├── inode checksum = 0x248D_8D63
│   └── extent tree
│       ├── extent header magic 0xF30A（i_block 前 4 字节）
│       ├── ETB0（extent tree block）= 176,448
│       ├── 数据 extent 例：
│       │   ├── (0-88) → 168,218-168,306
│       │   ├── (90-4752) → 168,307-172,969
│       │   ├── (4768-8242) → 172,970-176,444
│       │   ├── (8253-8390) → 176,449-176,586
│       │   ├── (9434-10589) → 177,271-178,426
│       │   └── ...（完整列表见 debugfs stat）
│       └── 说明：文件为稀疏/分片 extent，ETB0 指向叶子块；文件大小 43,375,104 B
├── /etc/fstab
│   ├── /dev/vda2 / ext4 defaults 0 0
│   ├── proc /proc proc defaults 0 0
│   ├── sysfs /sys sysfs defaults 0 0
│   ├── devpts /dev/pts devpts gid=5,mode=620 0 0
│   ├── tmpfs /tmp tmpfs defaults 0 0
│   └── tmpfs /run tmpfs mode=0755 0 0
└── 根目录 inode 2；lost+found inode 11

ext4 关键结构（fs/ext4/ext4.h）
├── struct ext4_super_block
│   ├── s_inodes_count / s_blocks_count_lo / s_r_blocks_count_lo
│   ├── s_free_blocks_count_lo / s_free_inodes_count
│   ├── s_log_block_size / s_log_cluster_size
│   ├── s_blocks_per_group / s_clusters_per_group / s_inodes_per_group
│   ├── s_magic = 0xEF53
│   ├── s_state / s_errors / s_rev_level
│   ├── s_first_ino / s_inode_size
│   ├── s_feature_compat / incompat / ro_compat
│   ├── s_uuid[16] / s_volume_name[16]
│   ├── s_journal_inum / s_journal_dev / s_last_orphan
│   ├── s_hash_seed[4] / s_def_hash_version
│   ├── s_desc_size / s_blocks_count_hi
│   ├── s_orphan_file_inum
│   └── s_checksum / s_checksum_seed
├── struct ext4_group_desc
│   ├── bg_block_bitmap_lo / bg_inode_bitmap_lo / bg_inode_table_lo
│   ├── bg_free_blocks_count_lo / bg_free_inodes_count_lo / bg_used_dirs_count_lo
│   ├── bg_flags / bg_exclude_bitmap_lo / bg_block_bitmap_csum_lo
│   ├── bg_inode_bitmap_csum_lo / bg_itable_unused_lo / bg_checksum
│   └── 64-bit 扩展：*_hi 字段
├── struct ext4_inode
│   ├── i_mode / i_uid / i_size_lo / i_atime / i_ctime / i_mtime / i_dtime
│   ├── i_gid / i_links_count / i_blocks_lo / i_flags
│   ├── i_block[15]（extent tree 或块指针）
│   ├── i_generation / i_file_acl_lo / i_size_high
│   ├── i_extra_isize / i_checksum_hi
│   └── 扩展字段（256 B inode）
├── struct ext4_extent_header
│   ├── eh_magic = 0xF30A
│   ├── eh_entries / eh_max / eh_depth
│   └── eh_generation
├── struct ext4_extent_idx
│   ├── ei_block / ei_leaf_lo / ei_leaf_hi / ei_unused
├── struct ext4_extent
│   ├── ee_block / ee_len / ee_start_hi / ee_start_lo
└── struct ext4_dir_entry_2
    ├── inode / rec_len / name_len / file_type / name[]
```

## 9. Linux 启动时各设备编程/消费顺序（贯穿视图）

```text
阶段 0：QEMU 进程创建
├── qemu-system-aarch64 解析命令行：-machine virt -cpu max -m 512M -smp 1
├── 创建 CPU（-cpu max）：
│   ├── aarch64_a57_initfn + aarch64_max_tcg_initfn
│   ├── MIDR=0x000f0510、CNTFRQ=1GHz、ID_AA64* 扩展
│   └── 机器层关闭 EL3/EL2（secure=false, virt=false）
├── 创建 DRAM：0x4000_0000 / 512 MiB
├── 创建 pflash0/1：0x0/0x400_0000，各 64 MiB
├── 创建 GICv2（GICD 0x800_0000/GICC 0x801_0000）+ GICv2m（0x802_0000）
├── 创建 UART0/PL031/fw_cfg/GED/PCIe GPEX/virtio-mmio×32/platform-bus
├── 创建 32 个 virtio-mmio 空槽（0xA00_0000 + i*0x200）
├── 创建 fw_cfg（0x902_0000）并添加 NB_CPUS=1
├── 创建 platform-bus（0xC00_0000，64 IRQ）
├── 挂载 -device virtio-blk-pci / virtio-net-pci 到 GPEX root bus
├── 创建 FDT（/psci, /memory, /intc, /timer, /pmu, /pcie, /pl011, /pl031,
│            /fw-cfg, /virtio_mmio, /platform-bus, /flash, /chosen）
└── virt_machine_done():
    ├── arm_load_dtb(0x4000_0000) 写 FDT
    ├── virt_acpi_setup() 生成 ACPI blob 并挂到 fw_cfg（etc/acpi/*）
    ├── virt_build_smbios() 生成 SMBIOS 并挂到 fw_cfg（etc/smbios/*）
    └── CPU 复位 PC=0x0（pflash0 首指令 0x14000400 → FV @0x1000）

阶段 1：AAVMF（EL1，pflash0）
├── 从 0x0 执行 AAVMF code，跳 0x1000 FV
├── 初始化 UART0（PL011）、GICv2、arch timer、PSCI
├── 读取 0x4000_0000 的 FDT（DEVICE_TREE_GUID）
├── 通过 fw_cfg 读取：
│   ├── etc/acpi/tables、etc/acpi/rsdp、etc/table-loader → 安装 ACPI 表
│   └── etc/smbios/smbios-tables、smbios-anchor → 安装 SMBIOS 3.0 表
├── 枚举 PCIe GPEX（ECAM 0x40_1000_0000）：
│   ├── 00:00.0 1B36:0008
│   ├── 00:01.0 1AF4:1001（virtio-blk）
│   └── 00:02.0 1AF4:1000（virtio-net）
├── 分配 BAR：blk BAR1=0x1004_0000、net BAR1=0x1004_1000 等
├── 初始化 virtio-blk，读取 GPT/FAT32 ESP
├── 写 pflash1（vars FV @0x0，长度 0xC0000）
├── BdsDxe 选择 Boot0001 "UEFI Misc Device"（PciRoot(0x0)/Pci(0x1,0x0)）
└── 加载并启动 \EFI\BOOT\BOOTAA64.EFI（GRUB）

阶段 2：GRUB standalone arm64-efi
├── 解析内嵌 grub.cfg
├── search /boot/Image-7.1.8 → root=hd0,gpt2（ext4 p2）
├── 读取 /boot/Image-7.1.8（43,375,104 B）
├── 准备 cmdline：root=/dev/vda2 rw console=ttyAMA0 loglevel=2 panic=-1 init=/sbin/init
├── 以 EFI LoadImage/StartImage 进入 Image PE 入口 0x0216_79A0
└── 日志：GRUB_START / GRUB_ROOT=hd0,gpt2 / GRUB_LINUX_OK

阶段 3：Linux EFI stub（EL1）
├── efi_pe_entry：校验 EFI_SYSTEM_TABLE_SIGNATURE；取 LOADED_IMAGE_PROTOCOL
├── efi_handle_cmdline：从 load_options 取 cmdline
├── handle_kernel_image：KASLR 物理重定位（efi_kaslr_relocate_kernel）
├── check_platform_features：VA_BITS_MIN>=48 → efi_novamap=true
├── efi_stub_common：
│   ├── efi_load_initrd（无 initrd）
│   ├── efi_random_get_seed
│   ├── install_memreserve_table
│   └── efi_boot_kernel
│       ├── get_fdt()（DEVICE_TREE_GUID）
│       ├── update_fdt()：写 bootargs、linux,uefi-*、kaslr-seed
│       ├── efi_exit_boot_services()
│       ├── efi_novamap=true → 跳过 SetVirtualAddressMap
│       └── efi_enter_kernel(fdt_addr,0,0,0)
└── 进入 primary_entry：x0=FDT、x1..x3=0、EL1

阶段 4：Linux head.S（EL1）
├── record_mmu_state：记录进入时 MMU/C 状态
├── preserve_boot_args：x21=FDT，保存 x0..x3
├── __pi_create_init_idmap：建立 4K/5级恒等映射
├── init_kernel_el：EL1 路径，INIT_SCTLR_EL1_MMU_OFF，SPSR=0x3C5，ERET
├── __cpu_setup：
│   ├── CPACR_EL1=0；MDSCR_EL1=TDCC
│   ├── MAIR_EL1=0x000000040044FFFF
│   ├── TCR_EL1：T0SZ=16, T1SZ=12, TG0=0, TG1=2, IPS=6, DS=1, ...
│   ├── TCR2_EL1=0
│   └── SCTLR_EL1 = INIT_SCTLR_EL1_MMU_ON
├── __primary_switch：__enable_mmu → 打开 MMU/C/I
└── __primary_switched：
    ├── VBAR_EL1 = vectors
    ├── __fdt_pointer = x21
    ├── kimage_voffset = _text - x0
    ├── set_cpu_boot_mode_flag
    └── start_kernel

阶段 5：start_kernel / setup_arch（EL1）
├── setup_initial_init_mm / kaslr_init / early_fixmap_init
├── setup_machine_fdt(__fdt_pointer)：早期解析 FDT（memory/chosen）
├── parse_early_param：console=ttyAMA0
├── efi_init：EFI v2.7，读取 ACPI 2.0/SMBIOS3/MEMATTR/RNG/MEMRESERVE
├── arm64_memblock_init / paging_init（完整页表）
├── acpi_table_upgrade / acpi_boot_table_init：
│   ├── 解析 RSDP→XSDT→FACP/DSDT/APIC/PPTT/GTDT/MCFG/SPCR/DBG2/IORT
│   └── acpi_disabled=false（不 unflatten DT）
├── bootmem_init / kasan_init / request_standard_resources
├── psci_acpi_init：FADT ARM_BOOT_ARCH=0x3 → HVC → PSCIv1.1
├── init_bootcpu_ops / smp_init_cpus（1 CPU）
└── 检查 boot_args[1..3]==0

阶段 6：中断/定时器/串口
├── GICv2：
│   ├── 解析 MADT GICD/GICC/MSI Frame
│   ├── gic_dist_init：GICD_CTLR=0→1；优先级 0xA0；target CPU0
│   ├── gic_cpu_init：GICC_PMR=0xF0；GICC_CTLR=1
│   └── GICv2m：spi_start=80/nr_spis=64；MSI domain
├── arch_timer：
│   ├── 解析 GTDT：GSIV 29/30/27/26
│   ├── CNTFRQ=1GHz；选择虚拟定时器 CNTV_*
│   └── IRQ 27
├── PL011：
│   ├── SPCR earlycon → pl011,mmio32,0x9000000,9600
│   ├── DSDT COM0 ARMH0011 → amba-pl011
│   └── ttyAMA0；IRQ 33
├── PMU：IRQ 23
└── GED：ACPI0013 → IRQ 41（Edge）；PWRB PNP0C0C

阶段 7：PCIe / virtio / 块设备
├── ACPI MCFG：ECAM 0x40_1000_0000
├── DSDT PCI0/RES0：bus 0..255、MMIO32/IO/MMIO64 窗口
├── pci-host-generic / GPEX 枚举：
│   ├── 00:00.0 1B36:0008
│   ├── 00:01.0 1AF4:1001（virtio-blk）
│   └── 00:02.0 1AF4:1000（virtio-net）
├── 分配 BAR（最终）：
│   ├── blk BAR0=0x1000-0x107F, BAR1=0x1004_0000, BAR4=0x80_0000_0000
│   └── net BAR0=0x1080-0x109F, BAR1=0x1004_1000, BAR4=0x80_0000_4000, ROM=0x1000_0000
├── virtio-pci modern：
│   ├── 映射 BAR4 COMMON/ISR/DEVICE/NOTIFY
│   ├── 协商 features；设置 MSI-X
│   ├── 配置队列（blk 256；net RX/TX 256, ctrl 64）
│   └── DRIVER_OK
├── MSI-X 向量 → GICv2m：
│   ├── blk vector0/1 → SPI 80/81 → IRQ 50/51
│   └── net vector0/1/2 → SPI 82/83/84 → IRQ 52/53/54
├── virtio_blk：vda 8,525,824 sectors；分区 vda1/vda2
└── virtio_net：eth0 → enp0s2

阶段 8：根文件系统与用户态
├── ext4 挂载 /dev/vda2：
│   ├── superblock UUID 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10
│   ├── block size 4096；inode size 256；features...
│   └── 日志：EXT4-fs (vda2): mounted filesystem ... r/w
├── VFS 挂载 root（ext4）→ /sbin/init
├── rtc-efi 注册 rtc0（EFI GetTime/SetTime）
├── efivars / efi_pstore
├── systemd PID 1：
│   ├── serial-getty@ttyAMA0
│   ├── systemd-networkd（enp0s2，10.0.2.15/24）
│   ├── systemd-resolved
│   └── login: root / linx
└── 验证：CMDLINE/ROOT_SRC/ROOT_FSTYPE/SYSTEM_STATE/VDA2_PART/DISKBOOT_CHECK_DONE

阶段 9：关机（systemctl poweroff）
├── systemd 请求 poweroff
├── 内核 kernel_power_off
├── FADT HW_REDUCED 且无 S5 sleep_control → ACPI S5 不可用
├── PSCI pm_power_off = psci_sys_poweroff
├── HVC SYSTEM_OFF (0x84000008)
├── QEMU arm_handle_psci_call → qemu_system_shutdown_request
└── 日志：reboot: Power down；QEMU exit=0
```

## 10. 关键源码位置索引

```text
QEMU（src/targets/linx64/qemu-linx/）
├── hw/arm/virt.c
│   ├── base_memmap[] / extended_memmap[]（约 171-205 行）
│   ├── a15irqmap[]（约 242-252 行）
│   ├── create_randomness()（约 254 行）
│   ├── create_fdt()（约 282 行）
│   ├── fdt_add_timer_nodes() / fdt_add_cpu_nodes()
│   ├── fdt_add_gic_node()（约 587 行）
│   ├── create_v2m()（约 760 行）
│   ├── create_gic()（约 795 行）
│   ├── create_uart()（约 967 行）
│   ├── create_rtc()（约 1019 行）
│   ├── create_gpio_devices()（约 1125 行）
│   ├── create_virtio_devices()（约 1176 行）
│   ├── virt_flash_create1()/virt_flash_map()/virt_flash_fdt()（约 1245-1355 行）
│   ├── create_fw_cfg()（约 1407 行）
│   ├── create_pcie_irq_map()（约 1429 行）
│   ├── create_pcie()（约 1579 行）
│   ├── create_platform_bus()（约 1723 行）
│   ├── virt_build_smbios()（约 1797 行）
│   ├── virt_machine_done()（约 1830 行）
│   ├── finalize_gic_version()（约 2088 行）
│   ├── virt_machine_init()（约 2218/2450 行）
│   ├── virt_instance_init()（约 3482 行）
│   └── create_acpi_ged()（约 693 行）
├── hw/arm/virt-acpi-build.c
│   ├── acpi_dsdt_add_cpus()（约 72 行）
│   ├── acpi_dsdt_add_uart()（约 85 行）
│   ├── acpi_dsdt_add_pci()（约 144 行）
│   ├── acpi_dsdt_add_gpio()（约 182 行）
│   ├── build_iort()（约 449 行）
│   ├── spcr_setup()（约 649 行）
│   ├── build_gtdt()（约 747 行）
│   ├── build_dbg2()（约 805 行）
│   ├── build_madt()（约 876 行）
│   ├── build_fadt_rev6()（约 982 行）
│   ├── build_dsdt()（约 1013 行）
│   └── virt_acpi_build()（约 1140 行）
├── hw/arm/boot.c
│   ├── arm_load_dtb()（约 467 行）
│   ├── arm_setup_firmware_boot()（约 1115 行）
│   └── arm_load_kernel()（约 1173 行）
├── hw/intc/arm_gic.c
│   ├── gic_dist_readb()/gic_dist_writeb()（约 940-1500 行）
│   ├── gic_cpu_read()/gic_cpu_write()（约 1600-1810 行）
│   └── GICv2 寄存器/中断状态机
├── include/hw/intc/arm_gic_common.h（GICState，约 65 行）
├── hw/intc/arm_gicv2m.c（V2M_MSI_TYPER/SETSPI/IIDR）
├── hw/char/pl011.c + include/hw/char/pl011.h（PL011State/寄存器）
├── hw/rtc/pl031.c + include/hw/rtc/pl031.h（PL031State/寄存器）
├── hw/acpi/generic_event_device.c + include/hw/acpi/generic_event_device.h
├── hw/pci-host/gpex.c + include/hw/pci-host/gpex.h + hw/pci-host/gpex-acpi.c
├── hw/block/pflash_cfi01.c（PFlashCFI01/CFI 表/命令）
├── hw/nvram/fw_cfg.c + include/hw/nvram/fw_cfg.h
├── hw/nvram/fw_cfg-acpi.c / hw/virtio/virtio-acpi.c
├── hw/smbios/smbios.c（SMBIOS 3.0 构建）
├── target/arm/cpu64.c（aarch64_a57_initfn 约 638 行，aarch64_max_initfn 约 780 行）
├── target/arm/tcg/cpu64.c（aarch64_max_tcg_initfn 约 1163 行）
├── target/arm/cpu.h（CPUARMState 约 262 行，ArchCPU 约 915 行）
├── target/arm/tcg/psci.c（arm_handle_psci_call）
├── target/arm/kvm-consts.h（PSCI 函数 ID/版本/返回码）
├── include/hw/arm/virt.h（NUM_GICV2M_SPIS/NUM_VIRTIO_TRANSPORTS 等）
├── include/standard-headers/linux/virtio_pci.h / virtio_mmio.h
└── hw/virtio/virtio-pci.c（modern/legacy 传输层）

Linux 7.1.8（src/targets/aarch64/linux-7.1.8/）
├── arch/arm64/kernel/head.S（primary_entry/__primary_switched/init_kernel_el）
├── arch/arm64/kernel/efi-header.S（PE/COFF 头）
├── arch/arm64/kernel/setup.c（setup_arch/setup_machine_fdt）
├── arch/arm64/kernel/efi.c（EFI 运行时/异常处理）
├── arch/arm64/include/asm/image.h（ARM64 Image 头）
├── arch/arm64/include/asm/sysreg.h（SCTLR/TCR/MAIR 等）
├── arch/arm64/include/asm/pgtable-hwdef.h（页表/描述符）
├── arch/arm64/include/asm/memory.h（VA/PA 布局）
├── arch/arm64/include/asm/ptrace.h（INIT_PSTATE_EL1）
├── arch/arm64/mm/proc.S（__cpu_setup）
├── drivers/firmware/efi/libstub/
│   ├── efi-stub-entry.c（efi_pe_entry）
│   ├── efi-stub.c（efi_handle_cmdline/efi_stub_common/efi_get_virtmap）
│   ├── arm64-stub.c（handle_kernel_image/primary_entry_offset）
│   ├── arm64.c（check_platform_features/efi_enter_kernel）
│   ├── fdt.c（allocate_new_fdt_and_exit_boot/efi_boot_kernel）
│   └── efistub.h（efi_novamap 等）
├── drivers/firmware/efi/arm-runtime.c（efi_virtmap_init/arm_enable_runtime_services）
├── drivers/firmware/psci/psci.c（psci_acpi_init/psci_probe/psci_sys_poweroff）
├── drivers/irqchip/irq-gic.c（gic_dist_init/gic_cpu_init/gic_handle_irq）
├── drivers/irqchip/irq-gic-common.c（gic_configure_irq/gic_dist_config/gic_cpu_config）
├── drivers/irqchip/irq-gic-v2m.c（gicv2m_init_one/gicv2m_compose_msi_msg）
├── include/linux/irqchip/arm-gic.h（GIC 寄存器/位）
├── drivers/clocksource/arm_arch_timer.c（arch_timer）
├── drivers/tty/serial/amba-pl011.c（PL011 驱动）
├── drivers/acpi/arm64/amba.c（ARMH0011 ACPI 匹配）
├── drivers/rtc/rtc-efi.c（EFI RTC）
├── drivers/rtc/rtc-pl031.c（PL031 驱动，L4 未绑定）
├── drivers/acpi/evged.c（GED 驱动）
├── drivers/acpi/button.c（PWRB）
├── drivers/acpi/acpica/（RSDP/XSDT/FADT/MADT/GTDT/MCFG 等解析）
├── drivers/pci/controller/pci-host-generic.c（GPEX ECAM）
├── drivers/virtio/virtio_pci_modern.c / virtio_pci_legacy.c
├── drivers/block/virtio_blk.c
├── drivers/net/virtio_net.c
├── include/uapi/linux/virtio_pci.h / virtio_ring.h / virtio_blk.h / virtio_net.h
├── include/uapi/linux/pci_regs.h
├── include/linux/efi.h（EFI 结构/GUID）
├── include/linux/psci.h / include/uapi/linux/psci.h
├── include/acpi/actbl1.h / actbl2.h / actbl3.h
├── fs/ext4/ext4.h（superblock/group/inode/extent）
├── block/partitions/efi.h（GPT）
└── include/uapi/linux/msdos_fs.h（FAT BPB/目录项）

工作区脚本/产物/日志
├── scripts/lfs/stages/chapter11-diskboot-uefi.sh（aarch64 分支/QEMU 命令/GRUB 配置）
├── scripts/lfs/stages/chapter10-kernel.sh（Image 构建）
├── scripts/lfs/stages/chapter10-image.sh（ext4 根镜像）
├── build/targets/aarch64/L4.done（L4 证据/哈希/分区）
├── build/targets/aarch64/lfs/boot/Image-7.1.8（43,375,104 B）
├── build/targets/aarch64/lfs-build/chapter11-diskboot/
│   ├── lfs-aarch64-disk.img（4,365,221,888 B）
│   ├── rootfs-disk.img（4,294,967,296 B）
│   └── BOOTAA64.EFI（4,358,144 B，若保留）
├── vendor/firmware/edk2-aarch64-code.fd（64 MiB）
├── vendor/firmware/edk2-arm-vars.fd（64 MiB）
├── build/targets/aarch64/host/grub-efi/lib/grub/arm64-efi/（GRUB 2.14 模块）
├── logs/targets/aarch64/lfs/chapter11-diskboot-boot.log
├── logs/targets/aarch64/lfs/chapter11-diskboot-boot.clean.log
└── logs/targets/aarch64/lfs/chapter11-diskboot-firmware.log
```





