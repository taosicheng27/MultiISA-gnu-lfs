<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU (LFS-riscv64) OpenSBI + RISC-V EDK2 UEFI + GRUB 场景：相关设备可编程数据结构源码分析

> 版本：V1.1.0（2026-12-26）
> 场景：`qemu-system-riscv64 -machine virt` + QEMU 默认 OpenSBI v1.6（`fw_dynamic` @0x80000000，M-mode）+ RISC-V EDK2 UEFI pflash（@0x20000000，S-mode）+ GRUB standalone riscv64-efi + Linux 7.1.8 `Image` EFI stub + ext4 根盘（LFS 13.1-systemd）
> 主要源码：
> - QEMU（工作区 patched 树）：`src/targets/linx64/qemu-linx/hw/riscv/`、`hw/intc/`、`hw/misc/`、`hw/rtc/`、`hw/block/`、`hw/nvram/`、`hw/char/`、`hw/pci-host/`、`hw/virtio/`、`hw/acpi/`、`hw/core/`、`target/riscv/`、`include/hw/riscv/`、`include/standard-headers/linux/`
> - Linux 7.1.8（riscv64 目标）：`arch/riscv/`、`drivers/irqchip/`、`drivers/clocksource/`、`drivers/rtc/`、`drivers/tty/serial/8250/`、`drivers/virtio/`、`drivers/block/`、`drivers/net/`、`drivers/firmware/efi/libstub/`、`drivers/acpi/riscv/`、`include/acpi/`、`fs/ext4/`、`block/partitions/efi.h`、`include/uapi/linux/`
> - 固件/引导：工作区 `vendor/firmware/opensbi-riscv64-generic-fw_dynamic.bin`（纯源码构建 OpenSBI v1.6）、`vendor/firmware/edk2-riscv-code.fd`/`edk2-riscv-vars.fd`（纯源码构建 RISC-V EDK2）、`build/targets/riscv64/host/grub-efi/bin/grub-mkstandalone`（纯源码构建 GRUB 2.14，`riscv64-efi`）、`scripts/lfs/stages/chapter11-diskboot-uefi.sh`
>
> 说明：工作区未保留 OpenSBI/EDK2/GRUB 上游完整源码树，二者按“QEMU 加载逻辑 + 固件/GRUB 行为 + 启动日志 + 对外暴露的数据结构 + Linux 侧消费代码”整理；QEMU 与 Linux 侧结构均直接取自工作区源码。实际设备树字段来自 QEMU 10.0.13 `-machine virt,dumpdtb`（4,996 B），实际磁盘字段来自 L4 镜像 `lfs-riscv64-disk.img`，启动日志来自 `logs/targets/riscv64/lfs/chapter11-diskboot-boot.log`。所有字段、偏移、位域、默认值均标注来源符号或文件。

## 1. 场景、设备清单与地址/中断总览

### 1.1 启动命令与设备拓扑

```text
QEMU (LFS-riscv64) L4 启动命令（chapter11-diskboot-uefi.sh: riscv64 分支）
└── qemu-system-riscv64（宿主 Debian QEMU 10.0.13）
    ├── -machine virt                       # 默认 CPU = TYPE_RISCV_CPU_BASE(BASE64)
    │                                       # aia=none（PLIC），aclint=false（CLINT 兼容路径）
    ├── -m 512M -smp 1 -no-reboot
    ├── -display none -serial stdio -monitor none
    ├── -drive if=pflash,format=raw,readonly=on,file=fw-code.fd
    │   └── pflash0 = edk2-riscv-code.fd（解压 32 MiB，EDK2 UEFI code）
    ├── -drive if=pflash,format=raw,file=fw-vars.fd
    │   └── pflash1 = 清零 32 MiB（EDK2 vars）
    ├── -drive if=none,id=vd0,file=lfs-riscv64-disk.img,format=raw,snapshot=on
    ├── -device virtio-blk-pci,drive=vd0
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    └── 未传 -bios / -kernel / -append / -cpu
        └── QEMU 走默认固件路径：riscv_default_firmware_name()
            -> "opensbi-riscv64-generic-fw_dynamic.bin"（OpenSBI v1.6）
            -> 载入 DRAM 基址 0x80000000，M-mode 运行
            -> OpenSBI 再跳转 pflash0 基址 0x20000000（S-mode EDK2）
```

```text
virt 机器创建的外设（hw/riscv/virt.c: virt_machine_init / virt_machine_done）
├── CPU：1 × RV64（TYPE_RISCV_CPU_BASE64，max_satp_mode=SV57，默认 rv64imafdch）
├── MROM（mask ROM）0x1000 / 0xF000
│   ├── 0x1000：reset_vec（6 条指令，24 字节）
│   ├── 0x1018：start_addr = 0x80000000（OpenSBI）
│   ├── 0x1020：fdt_load_addr = 0x9FE00000
│   └── 0x1028：struct fw_dynamic_info64（48 字节）
├── DRAM 0x80000000 / 512 MiB（-m 512M）
│   ├── 0x80000000：OpenSBI 固件（Firmware Size 325 KB，RW 区/堆/scratch 见日志）
│   ├── 0x80040000：OpenSBI RW 区（Firmware RW Offset 0x40000）
│   └── 0x9FE00000：QEMU FDT（2 MiB 对齐，向下取整）
├── MMIO 外设
│   ├── SiFive test finisher  0x100000 / 0x1000（复位/关机/失败码）
│   ├── Goldfish RTC          0x101000 / 0x1000（设备实现 0x24 字节）
│   ├── CLINT（MSWI+MTIMER）  0x2000000 / 0x10000
│   ├── platform-bus          0x4000000 / 0x2000000（32 MiB，L4 未挂设备）
│   ├── PLIC                  0xC000000 / 0x600000（96 sources，2 contexts）
│   ├── UART0（16550A）       0x10000000 / 0x100
│   ├── virtio-mmio × 8       0x10001000 + i*0x1000 / 0x1000（legacy v1，空槽）
│   ├── fw_cfg                0x10100000（data）+ 0x10100008（ctl）+ 0x10100010（DMA）
│   ├── pflash0               0x20000000 / 32 MiB（只读，EDK2 code）
│   ├── pflash1               0x22000000 / 32 MiB（可写，EDK2 vars）
│   ├── PCIe PIO              0x3000000 / 0x10000
│   ├── PCIe ECAM             0x30000000 / 0x10000000（256 buses）
│   ├── PCIe MMIO32           0x40000000 / 0x40000000（1 GiB）
│   └── PCIe MMIO64           0x400000000 / 0x400000000（16 GiB）
├── PCIe 设备（由 -device 挂到 GPEX root bus 0）
│   ├── GPEX host bridge      00:00.0  VID/DID = 1B36:0008
│   ├── virtio-blk-pci        00:01.0  VID/DID = 1AF4:1001（transitional）
│   └── virtio-net-pci        00:02.0  VID/DID = 1AF4:1000（transitional）
├── 未创建/未启用（本场景）
│   ├── APLIC / IMSIC         aia=none，仅 PLIC
│   ├── IOMMU_SYS             iommu-sys=auto（非 ON）
│   ├── ACLINT SSWI 0x2F00000 have_aclint=false（本场景未实例化）
│   └── TPM                   未挂 TPM 设备
└── 固件/存储
    ├── OpenSBI v1.6          QEMU 默认 fw_dynamic，M-mode @0x80000000
    ├── pflash0               EDK2 RISC-V UEFI code（FV @0x20000000，长 8 MiB）
    ├── pflash1               清零 32 MiB，EDK2 运行期格式化为变量存储
    └── vd0                   GPT 磁盘（p1 FAT32 ESP 64 MiB + p2 ext4 root 4 GiB）
```

### 1.2 物理地址空间（QEMU memmap / 实际 FDT / EDK2 日志）

```text
地址区间                                     大小/属性        来源/使用者
─────────────────────────────────────────────────────────────────────────────────────
0x0000_0000 .. 0x0000_00FF                   0x100            VIRT_DEBUG（仅 memmap 表项，未映射）
0x0000_1000 .. 0x0000_FFFF                   0xF000           MROM：reset_vec + fw_dynamic_info64
0x0010_0000 .. 0x0010_0FFF                   0x1000           SiFive test finisher
0x0010_1000 .. 0x0010_1FFF                   0x1000           Goldfish RTC
0x0200_0000 .. 0x0200_FFFF                   0x10000          CLINT：MSWI @+0x0000，MTIMER @+0x4000
0x02F0_0000 .. 0x02F0_3FFF                   0x4000           VIRT_ACLINT_SSWI（本场景未实例化）
0x0300_0000 .. 0x0300_FFFF                   0x10000          PCIe PIO 窗口
0x0301_0000 .. 0x0301_0FFF                   0x1000           IOMMU_SYS（未启用）
0x0400_0000 .. 0x05FF_FFFF                   0x2000000        platform-bus（32 MiB）
0x0C00_0000 .. 0x0C5F_FFFF                   0x600000         PLIC（96 sources，2 contexts）
0x1000_0000 .. 0x1000_00FF                   0x100            UART0（ns16550a，regshift=0）
0x1000_1000 .. 0x1000_8FFF                   0x8000           virtio-mmio × 8（每槽 0x1000）
0x1010_0000 .. 0x1010_0017                   0x18             fw_cfg（data/ctl/DMA）
0x2000_0000 .. 0x21FF_FFFF                   0x2000000        pflash0（EDK2 code，只读）
0x2200_0000 .. 0x23FF_FFFF                   0x2000000        pflash1（EDK2 vars，可写）
0x2400_0000 ..                                IMSIC_M（未启用，aia=none）
0x2800_0000 ..                                IMSIC_S（未启用，aia=none）
0x3000_0000 .. 0x3FFF_FFFF                   0x10000000       PCIe ECAM（bus 0..255）
0x4000_0000 .. 0x7FFF_FFFF                   0x40000000       PCIe MMIO32 窗口
0x8000_0000 .. 0x9FFF_FFFF                   0x20000000       DRAM（512 MiB）
0x4_0000_0000 .. 0x4_FFFF_FFFF               0x400000000      PCIe MMIO64 窗口（16 GiB）
─────────────────────────────────────────────────────────────────────────────────────
关键运行期地址（日志实测）
├── OpenSBI Firmware Base        0x8000_0000（Size 325 KB，RW Offset 0x40000，RW Size 69 KB）
├── OpenSBI Heap Offset          0x48000（Heap Size 37 KB；Scratch Size 4096 B）
├── QEMU FDT                     0x9FE0_0000（OpenSBI Domain0 Next Arg1；EDK2 DeviceTreeAddress）
├── OpenSBI Domain0 Next Address 0x2000_0000（pflash0 / EDK2）
├── EDK2 DxeCore                 0x8315_A000（EntryPoint 0x8315_A240）
├── EDK2 HOBLIST                 0x9FA5_3018
├── EDK2 Dxe 内存池              0x8400_0000 / 0x1C00_0000（448 MiB）
├── EDK2 FV Hob                 0x2000_0000 .. 0x207F_FFFF（8 MiB）
├── GRUB EFI 映像                0x9DED_5000（size 0x3D3000，entry 0x9DED_6000）
└── Linux Image 映像             0x98A0_8000（size 0x1A9C000，entry 0x9965_1FDA）
```

### 1.3 中断路由矩阵（QEMU virt 拓扑）

```text
PLIC（hw/intc/sifive_plic.c；base 0xC000000，size 0x600000）
├── 源数量：num_sources = VIRT_IRQCHIP_NUM_SOURCES = 96（源 0 保留，实际 ndev=95）
├── 优先级：num_priorities = (1 << 3) - 1 = 7（3 bit，WARL）
├── 上下文（hart_config = "MS"，1 hart）
│   ├── context 0：hart0 M-mode（FDT interrupts-extended 第 1 项：<cpu-intc 11>）
│   └── context 1：hart0 S-mode（FDT interrupts-extended 第 2 项：<cpu-intc 9>）
│       ├── enable 区基址 = 0x2000 + 1*0x80 = 0x2080
│       └── context 基址 = 0x200000 + 1*0x1000 = 0x201000
│           ├── +0x00 threshold（Linux 置 0）
│           └── +0x04 claim/complete
└── 外部中断源分配（QEMU virt）
    ├── 1..8        virtio-mmio slot 0..7（本场景 8 个空槽，id=0）
    ├── 10          UART0（ns16550a）
    ├── 11          Goldfish RTC
    ├── 32..35      PCIe INTx（INTA..INTD，GPEX 4 根线）
    ├── 36..39      IOMMU_SYS（本场景未启用）
    └── 64..95      platform-bus（32 根，本场景未挂设备）

CPU 本地中断（S-mode：sie/sip；M-mode：mie/mip；Linux csr.h: IRQ_*）
├── 1  S_SOFT（SSIP/SSIE；SBI IPI / ACLINT SSWI 路径）
├── 3  M_SOFT（MSIP/MSIE；CLINT MSWI，OpenSBI 使用）
├── 5  S_TIMER（STIP/STIE；sstc stimecmp 或 SBI TIME）
├── 7  M_TIMER（MTIP/MTIE；CLINT MTIMER，OpenSBI 使用）
├── 9  S_EXT（SEIP/SEIE；PLIC context 1）
└── 11 M_EXT（MEIP/MEIE；PLIC context 0）

CLINT / ACLINT（本场景实际为 CLINT 兼容布局）
├── MSWI   0x0200_0000：每 hart 4 字节；hart0 在 +0x0
├── MTIMER 0x0200_4000：timecmp[0] @+0x0（8B），mtime @+0x7FF8（8B）
├── timebase = 10,000,000 Hz（FDT /cpus/timebase-frequency = 0x989680；RHCT 同值）
└── 中断：MSWI -> IRQ_M_SOFT(3)；MTIMER -> IRQ_M_TIMER(7)

PCIe INTx swizzle（gpex.c: gpex_swizzle_map_irq_fn / virt.c: create_pcie_irq_map）
├── 公式：irq = PCIE_IRQ + (slot + pin) % 4，PCIe_IRQ = 0x20 = 32
├── slot 1（virtio-blk）：INTA->33，INTB->34，INTC->35，INTD->32
└── slot 2（virtio-net）：INTA->34，INTB->35，INTC->32，INTD->33
```

### 1.4 启动链各阶段涉及的设备与数据结构

```text
阶段                     执行特权级   关键设备/寄存器/表                     主要数据结构
────────────────────────────────────────────────────────────────────────────────────────────
QEMU reset               M-mode       MROM 0x1000 reset_vec                  fw_dynamic_info64
OpenSBI v1.6             M-mode       PLIC/CLINT/UART/test/syscon            SBI ecall ABI
  └─ mret -> S-mode       S-mode       pflash0 0x20000000                     fw_dynamic_info64
EDK2 PEI/DXE             S-mode       FDT @0x9FE00000、fw_cfg、PCIe ECAM      FDT、HOB、EFI tables
  ├─ CpuDxeRiscV64       S-mode       satp(Sv57)、RISCV_EFI_BOOT_PROTOCOL    CSR、GUID 协议
  ├─ PciHostBridge/PciBus S-mode      ECAM/PIO/MMIO、virtio-blk-pci/net-pci   PCI config/BAR
  ├─ QemuFwCfgAcpiPlatform S-mode     fw_cfg、ACPI tables blob                DSDT/FADT/MADT/RHCT/SPCR/MCFG
  ├─ SmbiosPlatformDxe   S-mode       fw_cfg SMBIOS files                     SMBIOS 3.0
  └─ BdsDxe              S-mode       GPT ESP FAT32 -> BOOTRISCV64.EFI        GPT/FAT32/PE32+
GRUB standalone          S-mode       embedded grub.cfg、ext4 root            GRUB 模块/配置
  └─ linux 命令          S-mode       /boot/Image-7.1.8（PE32+）              RISC-V Image/PE/EFI stub
Linux EFI stub           S-mode       EFI system table、FDT、RTC/PLIC          EFI 结构/FDT 更新
  └─ efi_enter_kernel    S-mode       satp=0、a0=hartid、a1=FDT               _start_kernel
Linux head.S             S-mode       sie/sip/stvec/satp/scounteren           CSR/页表
setup_arch               S-mode       SBI、EFI、ACPI、PLIC、timer、UART        ACPI/FDT 消费
  ├─ PLIC driver         S-mode       PLIC 0xC000000/context1                 plic_priv/plic_handler
  ├─ timer-riscv         S-mode       time CSR/stimecmp/CLINT                 clock_event_device
  ├─ 8250 driver         S-mode       UART 0x10000000/PLIC 10                 uart_8250_port
  └─ virtio-pci/blk      S-mode       GPEX ECAM/MMIO、virtqueue                virtio_pci_common_cfg/vring
ext4 root + systemd      S-mode       virtio-blk vda2、ext4 superblock        ext4_super_block/ext4_inode
systemd poweroff         S-mode       SBI SRST -> OpenSBI -> syscon-poweroff  sifive_test 0x5555
```

## 2. CPU（RISC-V RV64GC / Sv57）可编程状态

### 2.1 实际 CPU 型号与 ISA 扩展（FDT / OpenSBI 日志）

```text
QEMU 默认 CPU（virt.c: mc->default_cpu_type = TYPE_RISCV_CPU_BASE）
├── TARGET_RISCV64 -> TYPE_RISCV_CPU_BASE64（target/riscv/cpu.c:3091）
│   ├── .cfg.max_satp_mode = VM_1_10_SV57
│   └── .misa_mxl_max = MXL_RV64
├── 实际 -machine virt（未传 -cpu）：OpenSBI 日志
│   ├── Boot HART Base ISA        : rv64imafdch
│   ├── Boot HART Priv Version    : v1.12
│   ├── Boot HART ISA Extensions  : sstc,zicntr,zihpm,zicboz,zicbom,sdtrig,svadu
│   ├── Boot HART PMP Count       : 16
│   ├── Boot HART PMP Granularity : 2 bits
│   ├── Boot HART PMP Address Bits: 54
│   ├── Boot HART MHPM Info       : 16 (0x0007fff8)
│   ├── Boot HART Debug Triggers  : 2 triggers
│   ├── Boot HART MIDELEG         : 0x0000000000001666
│   └── Boot HART MEDELEG         : 0x0000000000f4b509
└── FDT /cpus/cpu@0（实际 dumpdtb）
    ├── compatible = "riscv"
    ├── device_type = "cpu"
    ├── reg = <0x0>（hartid 0）
    ├── mmu-type = "riscv,sv57"
    ├── riscv,isa-base = "rv64i"
    ├── riscv,isa = "rv64imafdch_zic64b_zicbom_zicbop_zicboz_ziccamoa_ziccif_zicclsm_ziccrse_zicntr_zicsr_zifencei_zihintntl_zihintpause_zihpm_zmmul_za64rs_zaamo_zalrsc_zawrs_zfa_zca_zcd_zba_zbb_zbc_zbs_shcounterenw_shgatpa_shtvala_shvsatpa_shvstvala_shvstvecd_ssccptr_sscounterenw_sstc_sstvala_sstvecd_ssu64xl_svadu_svvptc"
    ├── riscv,isa-extensions = "i","m","a","f","d","c","h","zic64b","zicbom","zicbop","zicboz","ziccamoa","ziccif","zicclsm","ziccrse","zicntr","zicsr","zifencei","zihintntl","zihintpause","zihpm","zmmul","za64rs","zaamo","zalrsc","zawrs","zfa","zca","zcd","zba","zbb","zbc","zbs","shcounterenw","shgatpa","shtvala","shvsatpa","shvstvala","shvstvecd","ssccptr","sscounterenw","sstc","sstvala","sstvecd","ssu64xl","svadu","svvptc"
    ├── riscv,cbom-block-size = 0x40（64 B）
    ├── riscv,cboz-block-size = 0x40（64 B）
    └── riscv,cbop-block-size = 0x40（64 B）

QEMU CPU 配置结构（target/riscv/cpu_cfg.h: struct RISCVCPUConfig）
├── 字段由 cpu_cfg_fields.inc 展开：ext_i/m/a/f/d/c/h/v、ext_sstc、ext_zicbom、
│   ext_zicboz、ext_zicbop、ext_svadu、ext_svvptc、ext_zfa、ext_zba... 等 bool
├── max_satp_mode（本机 SV57）
├── misa_mxl_max（本机 MXL_RV64）
├── priv_ver / vext_ver
└── 由 riscv_isa_write_fdt()（target/riscv/cpu.c:2914）写入 riscv,isa / isa-base /
    isa-extensions；由 riscv_fdt_write_cbo_blocksizes() 写入 cbo* 属性
```

### 2.2 CSR 编号与位域（Linux arch/riscv/include/asm/csr.h + QEMU target/riscv/cpu_bits.h）

```text
S-mode CSR（Linux csr.h）
├── 0x100 sstatus        状态（SIE/SPIE/SPP/FS/VS/XS/SUM/MXR/UXL）
├── 0x104 sie            中断使能（SSIE bit1 / STIE bit5 / SEIE bit9）
├── 0x105 stvec          陷阱向量（BASE + MODE）
├── 0x106 scounteren     计数器使能（bit0 CY，bit1 TM，bit2 IR）
├── 0x10A senvcfg        执行环境配置
├── 0x10C sstateen0      stateen
├── 0x140 sscratch       临时寄存器
├── 0x141 sepc           异常 PC
├── 0x142 scause         异常/中断原因（最高位=1 表示中断）
├── 0x143 stval          陷阱附加信息
├── 0x144 sip            中断挂起（SSIP/STIP/SEIP）
├── 0x14D stimecmp       Sstc 定时器比较（本机 sstc 可用）
├── 0x15D stimecmph      RV32 高 32 位
├── 0x150 siselect       AIA 间接寄存器选择
├── 0x151 sireg          AIA 间接寄存器
├── 0x15C stopei         AIA 最高优先级外部中断 ID
├── 0x180 satp           地址转换与保护
└── 0xDB0 stopi          AIA 最高优先级中断 ID

M-mode CSR（QEMU cpu_bits.h + Linux csr.h）
├── 0x300 mstatus        状态（MIE/MPIE/MPP/FS/VS/MPRV/SUM/MXR/TVM/TW/TSR）
├── 0x301 misa            ISA 扩展位图（RV64：MXL=[63:62]=2，扩展位 A..Z）
├── 0x302 medeleg         异常委托（OpenSBI 日志 0x00f4b509）
├── 0x303 mideleg         中断委托（OpenSBI 日志 0x00001666）
├── 0x304 mie             M-mode 中断使能
├── 0x305 mtvec           M-mode 陷阱向量
├── 0x306 mcounteren      计数器使能
├── 0x30A menvcfg         M-mode 环境配置
├── 0x310 mstatush        RV32 高 32 位
├── 0x312 medelegh        RV32 高 32 位
├── 0x320 mcountinhibit   计数器抑制
├── 0x321 mcyclecfg       PMU 过滤
├── 0x322 minstretcfg     PMU 过滤
├── 0x323..0x33F mhpmevent3..31
├── 0x340 mscratch
├── 0x341 mepc
├── 0x342 mcause
├── 0x343 mtval
├── 0x344 mip
├── 0x350 miselect        AIA
├── 0x351 mireg           AIA
├── 0x35C mtopei          AIA
├── 0x3A0 pmpcfg0         PMP 配置（每 8 字节配置 8 个区域）
├── 0x3B0 pmpaddr0        PMP 地址（NAPOT/TOR）
├── 0x747 mseccfg         PMP 安全配置
├── 0x757 mseccfgh
├── 0xB00 mcycle          周期计数
├── 0xB02 minstret        指令计数
├── 0xB80 mcycleh / 0xB82 minstreth
├── 0xF11 mvendorid
├── 0xF12 marchid
├── 0xF13 mimpid
└── 0xF14 mhartid         （本机 0）

关键位域（QEMU target/riscv/cpu_bits.h）
├── mstatus / sstatus
│   ├── SIE=0x2, MIE=0x8, SPIE=0x20, MPIE=0x80
│   ├── SPP=0x100, MPP=0x1800
│   ├── FS=0x6000（bit13-14：0=Off,1=Initial,2=Clean,3=Dirty）
│   ├── VS=0x600（bit9-10，同上）
│   ├── XS=0x18000
│   ├── MPRV=0x20000, SUM=0x40000, MXR=0x80000
│   ├── TVM=0x100000, TW=0x200000, TSR=0x400000
│   └── UXL=[33:32]（RV64：1=32 位，2=64 位）
├── 中断位（mip/mie/sip/sie）
│   ├── SSIP=1<<1, VSSIP=1<<2, MSIP=1<<3
│   ├── STIP=1<<5, VSTIP=1<<6, MTIP=1<<7
│   ├── SEIP=1<<9, VSEIP=1<<10, MEIP=1<<11
│   ├── SGEIP=1<<12, LCOFIP=1<<13
│   └── Linux 定义：IE_SIE=1<<1, IE_TIE=1<<5, IE_EIE=1<<9
├── PMP cfg 字节（Linux csr.h: PMP_R/W/X/A/L）
│   ├── R=0x01, W=0x02, X=0x04
│   ├── A=0x18（TOR=0x08, NA4=0x10, NAPOT=0x18）
│   └── L=0x80（锁定）
└── 异常/中断 cause
    ├── 中断：SSI=1, VSSI=2, MSI=3, STI=5, VSTI=6, MTI=7, SEI=9, VSEI=10,
    │         MEI=11, SGEI=12, PMU_OVF=13
    └── 异常：INST_MISALIGNED=0, INST_ACCESS=1, ILLEGAL_INST=2, BREAKPOINT=3,
              LOAD_MISALIGNED=4, LOAD_ACCESS=5, STORE_MISALIGNED=6,
              STORE_ACCESS=7, ECALL_U=8, ECALL_HS=9, ECALL_VS=10,
              ECALL_M=11, INST_PAGE_FAULT=12, LOAD_PAGE_FAULT=13,
              STORE_PAGE_FAULT=15
```

### 2.3 satp 与页表（Sv39 / Sv48 / Sv57）

```text
satp（RV64；Linux csr.h: SATP_*）
├── [63:60] MODE：0=Bare，8=Sv39，9=Sv48，10=Sv57（本机 EDK2 日志 "SATP mode 10"）
├── [59:44] ASID（16 bit）
└── [43:0]  PPN（44 bit，物理页号，页大小 4 KiB）

Linux 常量（arch/riscv/include/asm/csr.h）
├── SATP_PPN        = 0x00000FFFFFFFFFFF
├── SATP_MODE_39    = 0x8000000000000000
├── SATP_MODE_48    = 0x9000000000000000
├── SATP_MODE_57    = 0xA000000000000000
├── SATP_ASID_MASK  = 0xFFFF（移位 44）
└── SATP_MODE_SHIFT = 60

页表几何（arch/riscv/include/asm/pgtable.h / pgtable-64.h）
├── PAGE_SHIFT = 12（4 KiB），PTRS_PER_PTE = 512
├── Sv39：3 级，VPN[2:0] 各 9 bit，PGDIR_SHIFT_L3 = 30，VA_BITS = 39
├── Sv48：4 级，PGDIR_SHIFT_L4 = 39，VA_BITS = 48
├── Sv57：5 级，PGDIR_SHIFT_L5 = 48，VA_BITS = 57（本机）
├── PUD_SHIFT = 30（1 GiB 大页）
└── PMD_SHIFT = 21（2 MiB 大页）

PTE 位（Linux pgtable-bits.h / QEMU cpu_bits.h）
├── bit0  V（Valid）
├── bit1  R（Read）
├── bit2  W（Write）
├── bit3  X（Execute）
├── bit4  U（User）
├── bit5  G（Global）
├── bit6  A（Accessed）
├── bit7  D（Dirty）
├── bit8-9 RSW（软件保留；Linux 用于 _PAGE_SOFT_DIRTY 等）
├── bit10..53 PPN（Linux _PAGE_PFN_SHIFT = 10；QEMU PTE_PPN_SHIFT = 10）
├── bit54..58 保留
├── bit59..60 Svrsrw60t59b（Linux 用于 soft-dirty / uffd-wp）
├── bit61..62 PBMT（Svpbmt，本机支持）
├── bit63 N（Svnapot，本机支持）
└── 组合：_PAGE_PRESENT=1, _PAGE_LEAF=(R|W|X)，_PAGE_TABLE=PRESENT

EDK2 / Linux 实际使用
├── EDK2 CpuDxeRiscV64: "RiscVConfigureMmu: SATP mode 10 successfully configured"
├── FDT cpu mmu-type = "riscv,sv57"
├── Linux setup_vm(dtb_pa) 建立早期页表；relocate_enable_mmu 切换 satp
└── efi_enter_kernel() 在跳转前写 CSR_SATP = 0（关闭 MMU，S-mode 直接物理地址）
```

### 2.4 PMP、PMU、调试触发器

```text
PMP（物理内存保护；QEMU CPUArchState.pmp_state）
├── 区域数：OpenSBI 日志 "PMP Count: 16"
├── 粒度：2 bits（PMP Granularity）
├── 地址位：54 bits（PMP Address Bits）
├── CSR：pmpcfg0..pmpcfg15（0x3A0..0x3AF，RV64 每 8 字节 8 个 cfg）
│       pmpaddr0..pmpaddr63（0x3B0..0x3EF）
├── cfg 字节：R/W/X/A/L（见 2.2）
└── 权限：OpenSBI Domain0 区域用 PMP 实现（M-mode 可访问，S/U 受限；见 3.2）

PMU（性能计数器；FDT /pmu + SBI PMU 扩展）
├── OpenSBI 日志：Platform PMU Device = ---；但标准 SBI 扩展包含 pmu
├── Boot HART MHPM Info: 16（0x0007fff8）
├── FDT /pmu
│   ├── compatible = "riscv,pmu"
│   └── riscv,event-to-mhpmcounters =
│       <0x01 0x01 0x7fff9 0x02 0x02 0x7fffc
│        0x10019 0x10019 0x7fff8 0x1001b 0x1001b 0x7fff8
│        0x10021 0x10021 0x7fff8>
└── Linux：SBI PMU 扩展（SBI_EXT_PMU=0x504D55）提供计数器；PMU 事件由
    drivers/perf/riscv_pmu_sbi.c 消费

调试触发器（QEMU CPUArchState）
├── OpenSBI 日志：Boot HART Debug Triggers: 2 triggers
├── CSR：tselect/tdata1/tdata2/tdata3、mcontext（Linux 侧）
└── QEMU：trigger_cur、tdata1[]、tdata2[]、tdata3[]、cpu_breakpoint[]/cpu_watchpoint[]
```

### 2.5 中断 CSR 与本地中断号

```text
S-mode 中断控制
├── sie（0x104）/ sip（0x144）
│   ├── bit1 SSIE/SSIP：软件中断（SBI IPI / SSWI）
│   ├── bit5 STIE/STIP：定时器中断（stimecmp 或 SBI TIME）
│   └── bit9 SEIE/SEIP：外部中断（PLIC context 1）
├── sstatus.SIE（bit1）：全局 S-mode 中断使能
├── stvec（0x105）：陷阱向量
│   ├── MODE[1:0]：0=Direct，1=Vectored，2/3=保留
│   └── BASE：4 字节对齐
├── scause（0x142）：最高位 1=中断，低位置为 cause 号
└── Linux 入口：handle_exception -> riscv_intc_irq（drivers/irqchip/irq-riscv-intc.c）
    └── cause = regs->cause & ~CAUSE_IRQ_FLAG；generic_handle_domain_irq(intc_domain, cause)

M-mode 中断控制（OpenSBI）
├── mideleg = 0x1666：委托 SSI(1)/VSSI(2)/STI(5)/VSTI(6)/SEI(9)/VSEI(10)/SGEI(12)
├── medeleg = 0xf4b509：委托大部分异常到 S-mode
├── mie/mip：M-mode 使用 MSI(3)/MTI(7)/MEI(11)
└── mtvec：OpenSBI M-mode 陷阱入口

FDT 中断相关实际值
├── PLIC interrupts-extended = <cpu-intc 11>, <cpu-intc 9>（context0 M, context1 S）
├── CLINT interrupts-extended = <cpu-intc 3>, <cpu-intc 7>（MSI, MTI）
├── UART0 interrupts = <10>（PLIC source 10）
├── RTC interrupts = <11>（PLIC source 11）
├── virtio_mmio@... interrupts = <1..8>
└── PCIe interrupt-map：INTx -> PLIC 32..35
```

### 2.6 QEMU CPURISCVState 关键字段（target/riscv/cpu.h: struct CPUArchState）

```text
CPUArchState（CPURISCVState）
├── 通用/向量/浮点
│   ├── gpr[32]（XLEN=64）、gprh[32]（RV128 高 64 位）
│   ├── pc、load_res、load_val
│   ├── fpr[32]、frm、fp_status
│   ├── vreg[32*VLEN/64]、vxrm、vxsat、vl、vstart、vtype、vill
│   └── jvt、ssp、elp（Zicfilp/Zicfiss）
├── 特权与扩展
│   ├── priv（当前特权级：U/S/M/H）
│   ├── priv_ver、vext_ver
│   ├── misa_mxl、misa_ext、misa_ext_mask、xl
│   ├── mhartid、resetvec
│   └── menvcfg、senvcfg
├── M/S 状态与中断
│   ├── mstatus、mip、mie、mideleg、medeleg
│   ├── sie、vsie、satp
│   ├── stvec、sepc、scause、stval、sscratch
│   ├── mtvec、mepc、mcause、mtval、mscratch
│   ├── external_seip、software_seip、miclaim
│   ├── miprio[64]、siprio[64]
│   └── scounteren、mcounteren、mcountinhibit
├── 定时器
│   ├── stimecmp、vstimecmp
│   ├── stimer、vstimer、vstime_irq
│   └── rdtime_fn / rdtime_fn_arg
├── PMP/PMU/调试
│   ├── pmp_state（pmp_table_t）、mseccfg
│   ├── pmu_ctrs[]、mhpmevent_val[]、mcyclecfg、minstretcfg
│   └── trigger_cur、tdata1[]..tdata3[]、mcontext、cpu_breakpoint[]/cpu_watchpoint[]
├── 虚拟化（H 扩展）
│   ├── hstatus、hedeleg、hideleg、hcounteren、htval、htinst、hgatp
│   ├── htimedelta、hvip、hvictl、hgeie、hgeip
│   └── vsstatus、vstvec、vsscratch、vsepc、vscause、vstval、vsatp
└── 启动辅助
    ├── kernel_addr、fdt_addr
    └── aia_ireg_rmw_fn[4]
```

## 3. OpenSBI（M-mode）与 SBI 接口

### 3.1 复位向量 / MROM 布局与 fw_dynamic_info64

```text
QEMU MROM（hw/riscv/virt.c: VIRT_MROM = {0x1000, 0xf000}；boot.c: riscv_setup_rom_reset_vec）
├── 0x1000 +0x00  auipc t0, %pcrel_hi(fw_dyn)     编码 0x00000297（t0 = 0x1000）
├── 0x1004 +0x04  addi  a2, t0, %pcrel_lo(1b)     编码 0x02828613（a2 = 0x1028）
├── 0x1008 +0x08  csrr  a0, mhartid               编码 0xf1402573（a0 = hartid 0）
├── 0x100C +0x0C  ld    a1, 32(t0)                编码 0x0202b583（a1 = [0x1020] = FDT）
├── 0x1010 +0x10  ld    t0, 24(t0)                编码 0x0182b283（t0 = [0x1018] = start_addr）
├── 0x1014 +0x14  jr    t0                        编码 0x00028067（跳转 OpenSBI）
├── 0x1018 +0x18  start_addr      = 0x0000000080000000（OpenSBI 基址）
├── 0x1020 +0x20  fdt_load_addr   = 0x000000009FE00000（QEMU FDT）
└── 0x1028 +0x28  struct fw_dynamic_info64（48 字节，little-endian）

struct fw_dynamic_info64（include/hw/riscv/boot_opensbi.h）
├── +0x00 int64_t magic      = FW_DYNAMIC_INFO_MAGIC_VALUE = 0x4942534f（"OSBI"）
├── +0x08 int64_t version    = FW_DYNAMIC_INFO_VERSION = 0x2
├── +0x10 int64_t next_addr  = kernel_entry = 0x20000000（pflash0 / EDK2）
├── +0x18 int64_t next_mode  = FW_DYNAMIC_INFO_NEXT_MODE_S = 0x1（S-mode）
├── +0x20 int64_t options    = 0
└── +0x28 int64_t boot_hart  = 0（首选 boot hart；-1 表示 lottery）
说明：
- 若传 -bios none 且无 pflash：start_addr 保持 0x80000000（DRAM 基址），不加载 OpenSBI；
- 本场景有 pflash0 且未传 -bios：virt_machine_done() 先加载默认 OpenSBI 到 0x80000000，
  再将 kernel_entry 设为 VIRT_FLASH.base = 0x20000000，写入 fw_dynamic_info64.next_addr；
- OpenSBI 从 MROM 收到 a0=hartid、a1=FDT、a2=fw_dynamic_info 后，完成 M-mode 初始化，
  读取 next_addr/next_mode，经 mret 进入 S-mode EDK2（a0=hartid，a1=FDT）。
```

### 3.2 OpenSBI 启动日志中的域/区域/权限

```text
OpenSBI v1.6 运行期信息（logs/targets/riscv64/lfs/chapter11-diskboot-boot.log）
├── Platform Name           : riscv-virtio,qemu
├── Platform Features       : medeleg
├── Platform HART Count     : 1
├── Platform IPI Device     : aclint-mswi
├── Platform Timer Device   : aclint-mtimer @ 10000000Hz
├── Platform Console Device : uart8250
├── Platform HSM Device     : ---
├── Platform PMU Device     : ---
├── Platform Reboot Device  : syscon-reboot
├── Platform Shutdown Device: syscon-poweroff
├── Platform Suspend Device : ---
├── Platform CPPC Device    : ---
├── Firmware Base           : 0x80000000
├── Firmware Size           : 325 KB
├── Firmware RW Offset      : 0x40000
├── Firmware RW Size        : 69 KB
├── Firmware Heap Offset    : 0x48000
├── Firmware Heap Size      : 37 KB (total), 2 KB (reserved), 13 KB (used), 21 KB (free)
├── Firmware Scratch Size   : 4096 B (total), 440 B (used), 3656 B (free)
├── Runtime SBI Version     : 2.0
├── Standard SBI Extensions : ipi,pmu,srst,hsm,rfnc,time,base,legacy,dbcn
└── Experimental SBI Extensions : sse,fwft,dbtr

Domain0（root）
├── Name        : root
├── Boot HART   : 0
├── HARTs       : 0*
├── Next Address: 0x0000000020000000（pflash0 EDK2）
├── Next Arg1   : 0x000000009fe00000（FDT）
├── Next Mode   : S-mode
├── SysReset    : yes
├── SysSuspend  : yes
├── Region00    : 0x0000000000100000-0x0000000000100fff
│                 M: (I,R,W)  S/U: (R,W)      # SiFive test
├── Region01    : 0x0000000010000000-0x0000000010000fff
│                 M: (I,R,W)  S/U: (R,W)      # UART0 页
├── Region02    : 0x0000000002000000-0x000000000200ffff
│                 M: (I,R,W)  S/U: ()         # CLINT
├── Region03    : 0x0000000080040000-0x000000008005ffff
│                 M: (R,W)    S/U: ()         # OpenSBI RW 区
├── Region04    : 0x0000000080000000-0x000000008003ffff
│                 M: (R,X)    S/U: ()         # OpenSBI 代码/只读区
├── Region05    : 0x000000000c400000-0x000000000c5fffff
│                 M: (I,R,W)  S/U: (R,W)      # PLIC 高半区
├── Region06    : 0x000000000c000000-0x000000000c3fffff
│                 M: (I,R,W)  S/U: (R,W)      # PLIC 低半区
└── Region07    : 0x0000000000000000-0xffffffffffffffff
                  M: ()       S/U: (R,W,X)    # 默认全空间
Boot HART 信息（见 2.1）
说明：
- OpenSBI 通过 PMP 实施 Domain0 区域权限；Region07 为默认 S/U 可读写执行，
  但前面的区域覆盖了固件、CLINT、UART、PLIC、test 等敏感 MMIO/内存；
- PLIC 被拆成 0xC000000-0xC3FFFFF 与 0xC400000-0xC5FFFFF 两个区域（均为 S/U RW）；
- MIDELEG=0x1666、MEDELEG=0xf4b509 将 S-mode 中断/异常委托给 S-mode。
```

### 3.3 SBI ecall ABI 与返回结构

```text
SBI 调用约定（Linux arch/riscv/kernel/sbi_ecall.c: __sbi_ecall）
├── 输入
│   ├── a0..a5：6 个参数（unsigned long）
│   ├── a6：function ID（FID）
│   ├── a7：extension ID（EID）
│   └── ecall 指令触发 M-mode 陷阱（S-mode ecall -> cause 9）
├── 输出
│   ├── a0：error code（long）
│   └── a1：value（long）
├── Linux 包装
│   ├── struct sbiret { long error; long value; }
│   ├── sbi_ecall(e, f, a0..a5) -> __sbi_ecall(a0..a5, f, e)
│   └── register uintptr_t a0..a7 asm("a0")..asm("a7"); asm volatile("ecall" ...)
└── 错误码（arch/riscv/include/asm/sbi.h）
    ├── 0     success
    ├── -1    SBI_ERR_FAILURE
    ├── -2    SBI_ERR_NOT_SUPPORTED
    ├── -3    SBI_ERR_INVALID_PARAM
    ├── -4    SBI_ERR_DENIED
    ├── -5    SBI_ERR_INVALID_ADDRESS
    ├── -6    SBI_ERR_ALREADY_AVAILABLE
    ├── -7    SBI_ERR_ALREADY_STARTED
    ├── -8    SBI_ERR_ALREADY_STOPPED
    ├── -9    SBI_ERR_NO_SHMEM
    ├── -10   SBI_ERR_INVALID_STATE
    ├── -11   SBI_ERR_BAD_RANGE
    ├── -12   SBI_ERR_TIMEOUT
    ├── -13   SBI_ERR_IO
    └── -14   SBI_ERR_DENIED_LOCKED
```

### 3.4 SBI 扩展 / FID 表与 Linux 探测

```text
标准扩展 ID（Linux arch/riscv/include/asm/sbi.h: enum sbi_ext_id）
├── 0x10        SBI_EXT_BASE
├── 0x54494D45  SBI_EXT_TIME          ("TIME")
├── 0x735049    SBI_EXT_IPI           ("sPI")
├── 0x52464E43  SBI_EXT_RFENCE        ("RFNC")
├── 0x48534D    SBI_EXT_HSM           ("HSM")
├── 0x53525354  SBI_EXT_SRST          ("SRST")
├── 0x53555350  SBI_EXT_SUSP          ("SUSP")
├── 0x504D55    SBI_EXT_PMU           ("PMU")
├── 0x4442434E  SBI_EXT_DBCN          ("DBCN")
├── 0x535441    SBI_EXT_STA
├── 0x4E41434C  SBI_EXT_NACL
├── 0x46574654  SBI_EXT_FWFT          ("FWFT")
├── 0x4D505859  SBI_EXT_MPXY
├── 0x44425452  SBI_EXT_DBTR          ("DBTR")
├── 0x08000000..0x08FFFFFF 实验扩展
└── 0x09000000..0x09FFFFFF 厂商扩展

FID（关键扩展）
├── BASE：0 GET_SPEC_VERSION, 1 GET_IMP_ID, 2 GET_IMP_VERSION,
│         3 PROBE_EXT, 4 GET_MVENDORID, 5 GET_MARCHID, 6 GET_MIMPID
├── TIME：0 SET_TIMER（a0=stime_value）
├── IPI ：0 SEND_IPI（a0=hart_mask, a1=hart_mask_base）
├── RFENCE：0 REMOTE_FENCE_I, 1 REMOTE_SFENCE_VMA,
│           2 REMOTE_SFENCE_VMA_ASID, 3..6 HFENCE_GVMA/VVMA 系列
├── HSM：0 HART_START, 1 HART_STOP, 2 HART_STATUS, 3 HART_SUSPEND
├── SRST：0 RESET（a0=type, a1=reason）
├── PMU：0 NUM_COUNTERS, 1 COUNTER_GET_INFO, 2 COUNTER_CFG_MATCH,
│        3 COUNTER_START, 4 COUNTER_STOP, 5 COUNTER_FW_READ,
│        6 COUNTER_FW_READ_HI, 7 SNAPSHOT_SET_SHMEM, 8 EVENT_GET_INFO
└── DBCN：0 CONSOLE_WRITE, 1 CONSOLE_READ, 2 CONSOLE_WRITE_BYTE

传统 v0.1 扩展（仅当 CONFIG_RISCV_SBI_V01；本机内核未启用）
├── 0x0 SET_TIMER, 0x1 PUTCHAR, 0x2 GETCHAR, 0x3 CLEAR_IPI, 0x4 SEND_IPI,
├── 0x5 REMOTE_FENCE_I, 0x6 REMOTE_SFENCE_VMA,
├── 0x7 REMOTE_SFENCE_VMA_ASID, 0x8 SHUTDOWN
└── 内核配置：# CONFIG_RISCV_SBI_V01 is not set

Linux sbi_init() 探测流程（arch/riscv/kernel/sbi.c:649）
├── sbi_get_spec_version() -> 本机 Runtime SBI Version 2.0
├── 打印 implementation ID/version（OpenSBI）
├── probe TIME    -> 使用 __sbi_set_timer_v02（SBI_EXT_TIME）
├── probe IPI     -> 使用 __sbi_send_ipi_v02（SBI_EXT_IPI）
├── probe RFENCE  -> 使用 __sbi_rfence_v02（SBI_EXT_RFENCE）
├── spec>=0.3 && probe SRST -> 注册 platform poweroff / restart handler
├── spec>=2.0 && probe DBCN -> sbi_debug_console_available = true
└── spec>=3.0 && probe FWFT -> sbi_fwft_supported = true（本机 spec 2.0，不启用）
```

### 3.5 复位/关机路径（SBI SRST / syscon-reboot / syscon-poweroff）

```text
OpenSBI 平台设备（日志）
├── Reboot Device   : syscon-reboot   -> FDT /reboot   value=0x7777, offset=0
├── Shutdown Device : syscon-poweroff -> FDT /poweroff value=0x5555, offset=0
└── Console Device  : uart8250（0x10000000）

SBI SRST（OpenSBI 标准扩展 srst）
├── Linux sbi_srst_power_off()：sbi_ecall(SBI_EXT_SRST, 0, type=0, reason=0, ...)
│   ├── type=0 SBI_SRST_RESET_TYPE_SHUTDOWN
│   ├── type=1 SBI_SRST_RESET_TYPE_COLD_REBOOT
│   └── type=2 SBI_SRST_RESET_TYPE_WARM_REBOOT
├── Linux sbi_srst_reboot()：mode==WARM/SOFT -> type=2，否则 type=1
└── 本机 systemd poweroff -> sbi_srst_power_off -> OpenSBI -> syscon-poweroff 写 0x5555
    -> QEMU sifive_test 收到 FINISHER_PASS(0x5555) -> qemu_system_shutdown_request()

FDT 复位/关机节点（实际 dumpdtb）
├── /soc/test@100000
│   ├── compatible = "sifive,test1", "sifive,test0", "syscon"
│   ├── reg = <0x0 0x100000 0x0 0x1000>
│   └── phandle = <0x04>
├── /reboot
│   ├── compatible = "syscon-reboot"
│   ├── regmap = <0x04>
│   ├── offset = <0x0>
│   └── value = <0x7777>
└── /poweroff
    ├── compatible = "syscon-poweroff"
    ├── regmap = <0x04>
    ├── offset = <0x0>
    └── value = <0x5555>
```

## 4. 中断控制器与定时器

### 4.1 PLIC（QEMU hw/intc/sifive_plic.{c,h} + Linux drivers/irqchip/irq-sifive-plic.c）

```text
QEMU 创建参数（virt.c: virt_create_plic）
├── base            = 0xC000000
├── hart_config     = "MS"（1 hart：context0=M，context1=S）
├── num_harts       = 1
├── hartid_base     = 0
├── num_sources     = VIRT_IRQCHIP_NUM_SOURCES = 96
├── num_priorities  = (1 << VIRT_IRQCHIP_NUM_PRIO_BITS) - 1 = 7
├── priority_base   = 0x00
├── pending_base    = 0x1000
├── enable_base     = 0x2000
├── enable_stride   = 0x80
├── context_base    = 0x200000
├── context_stride  = 0x1000
└── aperture_size   = VIRT_PLIC_SIZE(VIRT_CPUS_MAX * 2)
                     = 0x200000 + (512*2)*0x1000 = 0x600000

MMIO 寄存器映射（sifive_plic_read/write，4 字节访问，little-endian）
├── 0x000000 + irq*4            priority[irq]（irq=1..95；irq=0 保留）
│   ├── 值 0..7（WARL，3 bit）
│   └── 0=禁用该源；Linux 用 1
├── 0x001000                    pending 位图（96 bit，3 个 u32 字）
│   ├── 只读；源中断触发时置位
│   └── claim 时清除 pending
├── 0x002000 + addrid*0x80 + word*4   enable 位图
│   ├── addrid = 上下文号（0=M hart0，1=S hart0）
│   ├── word = irq / 32（0..2）
│   ├── bit = irq % 32
│   └── 本机 S-mode：0x2080（word0）、0x2084（word1）、0x2088（word2）
├── 0x200000 + addrid*0x1000
│   ├── +0x00 threshold（优先级阈值；Linux 置 0 允许全部）
│   └── +0x04 claim/complete
│       ├── 读：返回当前最高优先级已使能中断号（并清 pending、置 claimed）
│       └── 写：写入中断号完成（清 claimed）
└── 本机 S-mode context 1：threshold=0x201000，claim=0x201004

QEMU 状态结构（include/hw/intc/sifive_plic.h: SiFivePLICState）
├── MemoryRegion mmio
├── num_addrs、num_harts、bitfield_words、num_enables
├── PLICAddr *addr_config（addrid/hartid/mode）
├── uint32_t *source_priority[num_sources]
├── uint32_t *target_priority[num_addrs]
├── uint32_t *pending[bitfield_words]、*claimed[bitfield_words]
├── uint32_t *enable[num_enables]
├── 配置：hart_config、hartid_base、num_sources、num_priorities、
│         priority_base、pending_base、enable_base、enable_stride、
│         context_base、context_stride、aperture_size
└── qemu_irq *m_external_irqs[num_harts]、*s_external_irqs[num_harts]

本机 bitfield_words = (96 + 31) >> 5 = 3；num_enables = 3 * 2 = 6

FDT 实际节点（/soc/plic@c000000）
├── compatible = "sifive,plic-1.0.0", "riscv,plic0"
├── reg = <0x0 0xc000000 0x0 0x600000>
├── interrupts-extended = <0x02 0x0b 0x02 0x09>
│   ├── 0x02 = cpu@0/interrupt-controller phandle
│   ├── 0x0b = IRQ_M_EXT（11）-> context 0（M）
│   └── 0x09 = IRQ_S_EXT（9） -> context 1（S）
├── riscv,ndev = <0x5f>（95）
├── interrupt-controller
├── #interrupt-cells = <0x1>
├── #address-cells = <0x0>
└── phandle = <0x03>

ACPI MADT PLIC 子表（QEMU virt-acpi-build.c: build_madt）
├── type = 0x1B（27 = ACPI_MADT_TYPE_PLIC）
├── length = 36
├── version = 1
├── id = 0（socket）
├── hw_id[8] = 0
├── num_irqs = VIRT_IRQCHIP_NUM_SOURCES - 1 = 95
├── max_prio = 0
├── flags = 0
├── size = 0x600000
├── base_addr = 0xC000000
└── gsi_base = 0
DSDT：IC00（_HID="RSCV0001", _UID=0, _GSB=0, _CRS memory32 0xC000000/0x600000）

Linux PLIC 驱动（drivers/irqchip/irq-sifive-plic.c）
├── 常量
│   ├── MAX_DEVICES=1024, MAX_CONTEXTS=15872
│   ├── PRIORITY_BASE=0, PRIORITY_PER_ID=4
│   ├── PENDING_BASE=0x1000
│   ├── CONTEXT_ENABLE_BASE=0x2000, CONTEXT_ENABLE_SIZE=0x80
│   ├── CONTEXT_BASE=0x200000, CONTEXT_SIZE=0x1000
│   ├── CONTEXT_THRESHOLD=0x00, CONTEXT_CLAIM=0x04
│   ├── PLIC_DISABLE_THRESHOLD=7, PLIC_ENABLE_THRESHOLD=0
│   └── PLIC_QUIRK_EDGE_INTERRUPT / CP100_CLAIM_REGISTER_ERRATUM
├── struct plic_priv
│   ├── fwnode、lmask、irqdomain、regs、plic_quirks
│   ├── total_irqs（nr_irqs + 1，含保留 hwirq 0）
│   ├── irq_groups、prio_save、gsi_base、acpi_plic_id
│   └── （驱动内部）
├── struct plic_handler（per-CPU）
│   ├── present、hart_base、enable_lock、enable_base
│   ├── enable_save、priv
│   └── hart_base = regs + 0x200000 + context_id*0x1000
│       enable_base = regs + 0x2000 + context_id*0x80
├── DT 路径：of_property_read_u32("riscv,ndev") -> nr_irqs=95；
│             of_irq_count(plic node) -> nr_contexts=2；
│             plic_parse_context_parent 取 interrupts-extended 中 hwirq==9 的 context
├── ACPI 路径：riscv_acpi_get_gsi_info 取 num_irqs=95, id=0；
│              RINTC ext_intc_id=1 -> context_id=1；context 0(M) 被跳过
├── 初始化：对 hwirq=1..95 写 priority=1，清 enable；threshold=0
├── 使能：设置对应 enable 位（word=hwirq/32, bit=hwirq%32），priority=1
├── 处理：读 claim(0x201004) -> generic_handle_domain_irq -> 写 claim 完成
└── 本机：context 1 -> enable 0x2080，context 0x201000，claim 0x201004
```

### 4.2 CLINT / MSWI / MTIMER（QEMU hw/intc/riscv_aclint.{c,h}）

```text
本场景创建路径（virt.c: virt_machine_init，have_aclint=false 的 else 分支）
├── riscv_aclint_swi_create(0x02000000, hartid_base=0, num_harts=1, sswi=false)
│   └── MSWI 区域 0x02000000 / 0x4000（每 hart 4 字节；hart0 在 +0x0）
├── riscv_aclint_mtimer_create(0x02004000, size=0x8000,
│       hartid_base=0, num_harts=1, timecmp_base=0x0, time_base=0x7FF8,
│       timebase_freq=10000000, provide_rdtime=true)
│   └── MTIMER 区域 0x02004000 / 0x8000
├── timecmp[0] = 0x02004000 + 0x0 = 0x02004000（8 字节）
├── mtime       = 0x02004000 + 0x7FF8 = 0x0200BFF8（8 字节）
└── 整体 FDT 用 CLINT 兼容节点描述（见下）

寄存器映射
├── MSWI（RISCVAclintSwiState，sswi=false）
│   ├── 0x000 + hart*4  msip：读返回 mip.MSIP；写 bit0=1 置位，写 0 清除
│   ├── 写 1 -> qemu_irq_raise(soft_irqs[hart]) -> CPU IRQ_M_SOFT(3)
│   └── 访问 4 字节 little-endian
├── MTIMER（RISCVAclintMTimerState）
│   ├── 0x000 + hart*8  timecmp[hart]（RV64 8 字节；RV32 低/高 4 字节）
│   ├── 0x7FF8         mtime（读/写 64 位；写 mtime 会调整 time_delta 并重算 timer）
│   ├── 写入 timecmp <= 当前 mtime 时立即触发 timer_irqs[hart] -> IRQ_M_TIMER(7)
│   ├── 时间基准：qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL) * 10MHz / 1e9 + time_delta
│   └── 访问 4/8 字节 little-endian
└── QEMU 状态结构
    ├── RISCVAclintSwiState { MemoryRegion mmio; hartid_base; num_harts;
    │                         sswi; qemu_irq *soft_irqs; }
    └── RISCVAclintMTimerState { time_delta; uint64_t *timecmp;
                                  QEMUTimer **timers; MemoryRegion mmio;
                                  hartid_base; num_harts; timecmp_base;
                                  time_base; aperture_size; timebase_freq;
                                  qemu_irq *timer_irqs; }

FDT 实际节点（/soc/clint@2000000）
├── compatible = "sifive,clint0", "riscv,clint0"
├── reg = <0x0 0x2000000 0x0 0x10000>
├── interrupts-extended = <0x02 0x03 0x02 0x07>
│   ├── 0x03 = IRQ_M_SOFT（3）
│   └── 0x07 = IRQ_M_TIMER（7）
└── 说明：QEMU 以 MSWI(0x2000000/0x4000)+MTIMER(0x2004000/0x8000) 组合成
    0x2000000..0x200FFFF；FDT 用传统 clint 节点描述，OpenSBI 识别为
    aclint-mswi / aclint-mtimer @10MHz。

Linux 定时器（drivers/clocksource/timer-riscv.c）
├── 时钟源：riscv_clocksource（rating 400，读 time CSR 0xC01 / get_cycles64）
├── 时钟事件：riscv_clock_event（oneshot）
│   ├── 若 sstc 可用（本机 OpenSBI 报告 sstc）-> 写 CSR_STIMECMP(0x14D)
│   ├── 否则 -> sbi_set_timer() -> SBI_EXT_TIME ecall
│   └── rating 450（sstc 分支）
├── 中断号：irq_create_mapping(intc_domain, RV_IRQ_TIMER=5)
├── timebase：arch/riscv/kernel/time.c
│   ├── DT：/cpus/timebase-frequency（本机 0x989680 = 10,000,000）
│   └── ACPI：RHCT.time_base_freq（本机 10,000,000）
└── 本机 sstc 使能日志（info 级）："Timer interrupt in S-mode is available via sstc extension"
```

### 4.3 ACLINT SSWI（可选配置；本场景未实例化）

```text
QEMU memmap（include/hw/riscv/virt.h）
├── VIRT_ACLINT_SSWI = { 0x2F00000, 0x4000 }
└── RISCV_ACLINT_SWI_SIZE = 0x4000

当 -machine virt,aclint=on（TCG）时（virt.c:1584 分支）
├── MSWI   0x2000000 / 0x4000（sswi=false，M-mode 软件中断）
├── MTIMER 0x2004000 / 0x8000
├── SSWI   0x2F00000 / 0x4000（sswi=true）
└── FDT 改为 /soc/mswi@2000000、/soc/mtimer@2004000、/soc/sswi@2f00000
    ├── mswi  compatible="riscv,aclint-mswi"，interrupts-extended <intc 3>
    ├── mtimer compatible="riscv,aclint-mtimer"，reg 分 time/mtimecmp 两段
    └── sswi compatible="riscv,aclint-sswi"，interrupts-extended <intc 1>

SSWI 寄存器（RISCVAclintSwiState，sswi=true）
├── 0x000 + hart*4  SETSIP：写 1 置位目标 hart 的 SSIP（IRQ_S_SOFT=1）
├── 读恒返回 0（ACLINT SSWI 规范）
└── Linux 驱动：drivers/irqchip/irq-aclint-sswi.c

本场景实际：have_aclint 默认 false（virt.c: instance_init 未置 true，
属性默认 false），因此未创建 0x2F00000，FDT 为 clint@2000000。
```

### 4.4 CPU 本地 INTC 与 Linux irqchip 映射

```text
FDT CPU 中断控制器（/cpus/cpu@0/interrupt-controller）
├── compatible = "riscv,cpu-intc"
├── interrupt-controller
├── #interrupt-cells = <0x1>
└── phandle = <0x02>

Linux RISC-V INTC 驱动（drivers/irqchip/irq-riscv-intc.c）
├── 本地 hwirq 编号（arch/riscv/include/asm/csr.h）
│   ├── RV_IRQ_SOFT  = IRQ_S_SOFT  = 1
│   ├── RV_IRQ_TIMER = IRQ_S_TIMER = 5
│   ├── RV_IRQ_EXT   = IRQ_S_EXT   = 9
│   └── RV_IRQ_PMU   = IRQ_PMU_OVF = 13
├── 使能/屏蔽：csr_set/csr_clear(CSR_SIE, BIT(hwirq))
├── 处理：riscv_intc_irq() -> generic_handle_domain_irq(intc_domain, cause)
├── 子控制器：PLIC 以 RV_IRQ_EXT(9) 为父中断；timer 以 RV_IRQ_TIMER(5)；
│              IPI 以 RV_IRQ_SOFT(1)
└── ACPI 路径：MADT RINTC 子表（type 24）
    ├── version = 1
    ├── flags = 1（Enabled）
    ├── hart_id = 0
    ├── uid = 0
    ├── ext_intc_id = ACPI_BUILD_INTC_ID(socket=0, 2*local+1=1) = 0x00000001
    │   ├── [15:0] context_id = 1（对应 PLIC context 1 / S-mode）
    │   └── [31:24] aplic_plic_id = 0
    ├── imsic_addr = 0（aia=none）
    └── imsic_size = 0
DSDT：C000（_HID="ACPI0007", _UID=0, _MAT=RINTC 子表）
```

### 4.5 PLIC 编程序列（Linux 实际启动）

```text
1. plic_probe()（DT 或 ACPI）
   ├── 映射 PLIC 0xC000000 / 0x600000
   ├── nr_irqs = 95（DT riscv,ndev / ACPI MADT num_irqs）
   ├── nr_contexts = 2（DT interrupts-extended 计数 / ACPI RINTC 计数）
   └── 为每个 context 解析父中断：
       ├── context0 -> hwirq=11(M_EXT)，跳过（非 S-mode）
       └── context1 -> hwirq=9(S_EXT)，绑定到 hart0，设置
           ├── handler->hart_base   = regs + 0x201000
           └── handler->enable_base = regs + 0x2080
2. 初始化所有设备中断
   ├── priority[1..95] = 1
   ├── enable 位清零
   └── threshold = 0
3. 注册 irq_domain（linear，nr_irqs+1，含保留 0）
4. 外设驱动 request_irq：
   ├── plic_irq_unmask()：写 priority[hwirq]=1
   └── plic_irq_enable()：写 enable_base[hwirq/32] |= 1<<(hwirq%32)
5. 中断到来：
   ├── PLIC 拉高 SEIP -> CPU 进入 S-mode external interrupt（cause 9）
   ├── riscv_intc_irq -> PLIC chained handler
   ├── 读 claim（0x201004）得到 hwirq
   ├── generic_handle_domain_irq -> 设备 handler
   └── 写 complete（0x201004）= hwirq
6. 屏蔽/关闭：priority=0 或清 enable 位；threshold=7 用于禁用上下文
```

## 5. 固件存储与配置设备

### 5.1 pflash CFI01（QEMU hw/block/pflash_cfi01.c + hw/riscv/virt.c: virt_flash_create/map）

```text
设备参数（virt.c: virt_flash_create1）
├── type：TYPE_PFLASH_CFI01 "cfi.pflash01"
├── sector-length = VIRT_FLASH_SECTOR_SIZE = 256 KiB
├── width = 4（bank 宽度 4 字节）
├── device-width = 2（单设备 2 字节）
├── big-endian = false（little-endian）
├── id0 = 0x89, id1 = 0x18, id2 = 0x00, id3 = 0x00
├── num-blocks = size / sector-length = 32 MiB / 256 KiB = 128
├── flash0：base 0x20000000，size 32 MiB，drive read-only（code）
├── flash1：base 0x22000000，size 32 MiB，writable（vars）
└── 映射方式：memory_region_init_rom_device（MMIO 直接读 array / 写命令）

PFlashCFI01 状态结构（hw/block/pflash_cfi01.c）
├── blk, nb_blocs, sector_len, bank_width, device_width, max_device_width
├── features（PFLASH_BE=0, PFLASH_SECURE=1）
├── wcycle（命令周期计数：0=read array；>0 处于命令序列）
├── ro（只读）、cmd、status（状态寄存器）
├── ident0..3（设备 ID）
├── cfi_table[0x52]（CFI 查询表）
├── counter、writeblock_size
├── mem（MemoryRegion）、storage、blk_bytes/blk_offset
└── name、old_multiple_chip_handling（默认 false）

CFI 查询表关键字节（pflash_cfi01_fill_cfi_table）
├── 0x10..0x12 = 'Q','R','Y'
├── 0x13..0x14 = 0x01, 0x00     # Intel 命令集
├── 0x15..0x16 = 0x31, 0x00     # 主扩展表地址
├── 0x1B=0x45, 0x1C=0x55        # Vcc 范围
├── 0x20..0x26 = 超时字段
├── 0x27 = ctz32(device_len)    # 每设备容量：num_devices=4/2=2；
│                                 blocks_per_device=128；
│                                 sector_len_per_device=256KiB/2=128KiB；
│                                 device_len=16MiB -> ctz=24 (0x18)
├── 0x28..0x29 = 0x02, 0x00     # 8/16 位接口
├── 0x2A = 0x0B（bank_width!=1）-> writeblock_size = 1<<11 * 2 = 4096
├── 0x2C = 0x01                 # 擦除块区域数
├── 0x2D..0x2E = 127 (0x7F,0x00) # blocks_per_device - 1
├── 0x2F..0x30 = 0x00,0x02      # sector_len_per_device >> 8 / >> 16
└── 0x31..0x35 = 'P','R','I','1','0'

命令集（pflash_write 状态机，Intel 命令；cmd=value 低 8 位）
├── 0x00  → 回 read array（模型复位值）
├── 0x10/0x40  单字节编程（第二周期写数据）
├── 0x20/0x28  块擦除（第二周期 0xD0 确认；擦除整个 sector 为 0xFF）
├── 0x50  清 status 位（回 read array）
├── 0x60  块加锁/解锁（0xD0/0x01 确认）
├── 0x70  读状态寄存器
├── 0x90  读设备 ID（ident0..3）
├── 0x98  CFI 查询（返回 cfi_table）
├── 0xE8  写缓冲区
├── 0xF0  探测 AMD flash（回 read array）
└── 0xFF  读数组（read array）
状态寄存器位（status）
├── 0x80  Ready（编程/擦除完成）
├── 0x20  Block erase error
└── 0x10  Programming error

本机 pflash0 内容（fw-code.fd 实测）
├── 大小 33,554,432 B（32 MiB）
├── FV 起始 0x20000000，FV 长度 0x00800000（8 MiB，EDK2 日志 FV Hob 0x20000000-0x207FFFFF）
├── 0x20..0x27：FV Length = 0x0000000000800000
├── 0x28..0x2B：Signature "_FVH"
├── 0x2C..0x2F：Attributes = 0x0007FEFF
├── 0x30..0x31：HeaderLength = 0x0048
└── 0x32..0x33：Checksum
pflash1：清零 32 MiB；EDK2 VariableRuntimeDxe/FaultTolerantWriteDxe 运行期格式化
  （变量存储 FV/FTW 工作块；启动日志 Variable Driver Auto Update PlatformLang）

FDT 实际节点（/flash@20000000）
├── compatible = "cfi-flash"
├── reg = <0x0 0x20000000 0x0 0x2000000 0x0 0x22000000 0x0 0x2000000>
│   ├── bank0：0x20000000 / 32 MiB
│   └── bank1：0x22000000 / 32 MiB
└── bank-width = <0x4>

使用方
├── EDK2 VirtNorFlashDxe（DXE）访问 pflash0/pflash1
├── EDK2 VariableRuntimeDxe / FaultTolerantWriteDxe 写 pflash1
└── Linux 内核：Intel CFI 驱动（drivers/mtd/chips/cfi_cmdset_0001.c）
    └── 本机 FDT 有 flash 节点，但 ACPI 路径下不用于根盘
```

### 5.2 fw_cfg（QEMU hw/nvram/fw_cfg.c + include/standard-headers/linux/qemu_fw_cfg.h）

```text
MMIO 布局（virt.c: create_fw_cfg）
├── fw_cfg_init_mem_wide(ctl_addr = base+8 = 0x10100008,
│                         data_addr = base = 0x10100000,
│                         data_width = 8,
│                         dma_addr = base+16 = 0x10100010,
│                         dma_as = &address_space_memory)
├── 0x10100000 .. 0x10100007  DATA 端口（8 字节宽；MemoryRegion BIG_ENDIAN）
│   └── 可按 1/2/4/8 字节读/写（wide data ops 最大 8 字节）
├── 0x10100008 .. 0x10100009  CTL 端口（2 字节写，BIG_ENDIAN）：写 selector
└── 0x10100010 .. 0x10100017  DMA 端口（8 字节，BIG_ENDIAN）：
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
├── count (uint32_t, BE)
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
├── 文件
│   ├── etc/boot-fail-wait          # 4 字节（默认 0xFFFFFFFF）
│   ├── etc/smbios/smbios-tables    # SMBIOS 结构表
│   ├── etc/smbios/smbios-anchor    # SMBIOS 3.0 入口锚点
│   ├── etc/acpi/tables             # 所有 ACPI 表 blob（BIOS linker 命令操作对象）
│   ├── etc/acpi/rsdp               # RSDP blob
│   └── etc/table-loader            # BIOS linker 命令流（alloc/pointer/checksum）
├── EDK2 启动日志：
│   ├── Found FwCfg @ 0x10100008/0x10100000   # ctl/data
│   ├── Found FwCfg DMA @ 0x10100010
│   ├── DetectSmbiosVersion: SMBIOS 3.x DocRev from QEMU: 0x00
│   ├── DetectSmbiosVersion: SMBIOS version from QEMU: 0x0300
│   └── InstallQemuFwCfgTables: installed 6 tables
└── Linux 驱动：drivers/firmware/qemu_fw_cfg.c
    ├── 通过 ACPI 节点 "QEMU0002" 或 DT "qemu,fw-cfg-mmio" 发现
    ├── sysfs 导出 /sys/firmware/qemu_fw_cfg/by_name/...
    └── 本机 FDT 节点 /fw-cfg@10100000（reg size 0x18, dma-coherent）
```

### 5.3 platform-bus（可选设备容器）

```text
平台总线（virt.c: create_platform_bus；include/hw/core/platform-bus.h）
├── MMIO 基址：0x0400_0000，大小 0x0200_0000（32 MiB）
├── IRQ：VIRT_PLATFORM_BUS_IRQ=64..95（32 根）
├── num_irqs = VIRT_PLATFORM_BUS_NUM_IRQS = 32
├── mmio_size = 0x2000000
├── L4 场景：未挂 TPM/其他 sysbus 设备，仅保留区域
└── FDT 实际节点
    ├── /platform-bus@4000000
    ├── compatible = "qemu,platform", "simple-bus"
    ├── ranges = <0x0 0x0 0x4000000 0x2000000>
    ├── #address-cells = <0x1>
    ├── #size-cells = <0x1>
    └── interrupt-parent = <0x03>（PLIC）
```

### 5.4 virtio-mmio 占位设备（legacy v1 + modern v2 寄存器）

```text
QEMU 创建（virt.c: virt_machine_init）
├── 8 个 "virtio-mmio"（VIRTIO_COUNT=8）
├── base = 0x10001000 + i*0x1000（i=0..7）
├── IRQ = VIRTIO_IRQ + i = 1 + i（PLIC sources 1..8）
├── 默认属性（hw/virtio/virtio-mmio.c: virtio_mmio_properties）
│   └── force-legacy = true -> 版本寄存器返回 1（legacy）
│       （工作区 patched 树另有 format_transport_address=true、ioeventfd=true）
└── 本场景未挂任何 -device virtio-mmio-* 后端 -> device_id = 0（空槽）
    ├── 读 MAGIC(0x000)  = 0x74726976（"virt"）
    ├── 读 VERSION(0x004) = 1（legacy）
    ├── 读 DEVICE_ID(0x008) = 0
    ├── 读 VENDOR_ID(0x00C) = 0x554D4551（"QEMU"）
    └── EDK2 VirtioFdtDxe 日志 8 次："VirtioMmioInit virtio 0.9.5, id 0"
        （0.9.5 为 EDK2 驱动内部版本串；设备寄存器 version=1）
Linux virtio_mmio 驱动（drivers/virtio/virtio_mmio.c:594）
├── 检查 MAGIC == 'v'|'i'<<8|'r'<<16|'t'<<24
├── 检查 VERSION 1..2
├── 读 DEVICE_ID == 0 -> 视为占位设备，返回 -ENODEV，不注册 virtio 设备
└── 因此本机 8 个 MMIO 槽不会产生 vd* 设备；根盘来自 virtio-pci

virtio-mmio 寄存器映射（include/standard-headers/linux/virtio_mmio.h）
├── 0x000 MAGIC_VALUE（RO）
├── 0x004 VERSION（RO：1=legacy，2=modern）
├── 0x008 DEVICE_ID（RO）
├── 0x00C VENDOR_ID（RO）
├── 0x010 DEVICE_FEATURES（RO）
├── 0x014 DEVICE_FEATURES_SEL（WO）
├── 0x020 DRIVER_FEATURES（WO）
├── 0x024 DRIVER_FEATURES_SEL（WO）
├── 0x028 GUEST_PAGE_SIZE（WO，仅 legacy）
├── 0x030 QUEUE_SEL（WO）
├── 0x034 QUEUE_NUM_MAX（RO）
├── 0x038 QUEUE_NUM（WO）
├── 0x03C QUEUE_ALIGN（WO，仅 legacy）
├── 0x040 QUEUE_PFN（RW，仅 legacy）
├── 0x044 QUEUE_READY（RW，modern）
├── 0x050 QUEUE_NOTIFY（WO）
├── 0x060 INTERRUPT_STATUS（RO；bit0=VRING，bit1=CONFIG）
├── 0x064 INTERRUPT_ACK（WO）
├── 0x070 STATUS（RW；ACK=1, DRIVER=2, DRIVER_OK=4, FEATURES_OK=8）
├── 0x080/0x084 QUEUE_DESC_LOW/HIGH
├── 0x090/0x094 QUEUE_AVAIL_LOW/HIGH
├── 0x0A0/0x0A4 QUEUE_USED_LOW/HIGH
├── 0x0FC CONFIG_GENERATION
└── 0x100.. CONFIG（设备特定配置空间）
FDT 实际节点
├── /soc/virtio_mmio@10001000 .. @10008000（8 个）
├── compatible = "virtio,mmio"
├── reg = <0x0 (0x10001000 + i*0x1000) 0x0 0x1000>
├── interrupt-parent = <0x03>
└── interrupts = <1..8>
```

## 6. 串口、RTC、测试/复位设备

### 6.1 16550A UART（QEMU hw/char/serial*.c + Linux include/uapi/linux/serial_reg.h）

```text
QEMU 创建（virt.c: virt_machine_init）
├── serial_mm_init(system_memory, 0x10000000, regshift=0,
│                  irq=PLIC source 10, baudbase=399193,
│                  chardev=serial_hd(0), endianness=DEVICE_LITTLE_ENDIAN)
├── 区域大小：0x100（VIRT_UART0 = {0x10000000, 0x100}）
├── 寄存器间距：1 << regshift = 1 字节
└── 设备模型：SerialState（16550A，FIFO 16 字节）
    ├── divider、rbr、thr、tsr、ier、iir、lcr、mcr、lsr、msr、scr、fcr
    ├── thr_ipending、last_break_enable、baudbase
    ├── recv_fifo/xmit_fifo（Fifo8）、recv_fifo_itl
    ├── fifo_timeout_timer、modem_status_poll、irq
    └── char_transmit_time、poll_msl

寄存器映射（Linux serial_reg.h；DLAB=LCR bit7）
├── 0x0 RBR（读，DLAB=0）/ THR（写，DLAB=0）
│       / DLL（DLAB=1，除数低 8 位）
├── 0x1 IER（DLAB=0；bit0 RDI, bit1 THRI, bit2 RLSI, bit3 MSI）
│       / DLM（DLAB=1，除数高 8 位）
├── 0x2 IIR（读；bit0 NO_INT, bit3:1 ID, bit7:6 FIFO 状态）
│       / FCR（写；bit0 FIFO 使能, bit1 清 RX, bit2 清 TX, bit7:6 RX 触发）
├── 0x3 LCR（bit7 DLAB, bit6 SBC, bit5 SPAR, bit4 EPAR, bit3 PARITY,
│            bit2 STOP, bit1:0 WLEN：0=5,1=6,2=7,3=8）
├── 0x4 MCR（bit0 DTR, bit1 RTS, bit2 OUT1, bit3 OUT2, bit4 LOOP）
├── 0x5 LSR（bit0 DR, bit1 OE, bit2 PE, bit3 FE, bit4 BI,
│            bit5 THRE, bit6 TEMT, bit7 FIFOE）
├── 0x6 MSR（bit0 DCTS, bit1 DDSR, bit2 TERI, bit3 DDCD,
│            bit4 CTS, bit5 DSR, bit6 RI, bit7 DCD）
└── 0x7 SCR（暂存寄存器）

时钟与中断
├── QEMU 参数 baudbase = 399193（字符发送时序基准）
├── FDT clock-frequency = 3686400（Linux 8250 用它计算除数）
├── PLIC source 10；Linux 8250 通过 DT/ACPI 获取 IRQ 10
├── FDT /soc/serial@10000000
│   ├── compatible = "ns16550a"
│   ├── reg = <0x0 0x10000000 0x0 0x100>
│   ├── clock-frequency = 3686400
│   ├── interrupts = <10>
│   └── stdout-path = "/soc/serial@10000000"（/chosen）
│   └── /aliases/serial0 = "/soc/serial@10000000"
└── ACPI
    ├── DSDT COM0（_HID="RSCV0003", _UID=0, _CRS memory32 0x10000000/0x100,
    │             IRQ 10；_DSD clock-frequency=3686400）
    └── SPCR rev 4
        ├── interface_type = 0x12（16550 compatible）
        ├── base_addr = GAS(System Memory, width 32, offset 0, size 1, addr 0x10000000)
        ├── interrupt_type = 0x10（bit4 RISC-V PLIC/APLIC）
        ├── pc_interrupt = 0
        ├── interrupt = 10（GSI）
        ├── baud_rate = 7（115200）
        ├── parity = 0, stop_bits = 1, flow_control = 0
        ├── terminal_type = 3（ANSI）, language = 0
        ├── pci_device_id = 0xffff, pci_vendor_id = 0xffff
        └── namespace_string = "."（length 1, offset 88）

Linux 消费
├── drivers/tty/serial/8250/8250_platform.c: acpi_match "RSCV0003"
├── of_platform_serial_table: compatible "ns16550a" -> PORT_16550A
├── drivers/tty/serial/8250/8250_core.c: 8250 驱动
├── 内核命令行 console=ttyS0 -> ttyS0
└── 本机 systemd 日志：Found device /dev/ttyS0 -> Started Serial Getty on ttyS0
```

### 6.2 Goldfish RTC（QEMU hw/rtc/goldfish_rtc.c + Linux drivers/rtc/rtc-goldfish.c）

```text
QEMU 创建（virt.c: sysbus_create_simple("goldfish_rtc", 0x101000, irq=11)）
├── MMIO 区域大小：0x24（goldfish_rtc_realize）
├── big_endian = false（默认）
├── IRQ = RTC_IRQ = 11（PLIC source 11）
├── 时间单位：纳秒（tick_offset + qemu_clock_get_ns(rtc_clock)）
└── 状态结构（include/hw/rtc/goldfish_rtc.h: GoldfishRTCState）
    ├── MemoryRegion iomem
    ├── QEMUTimer *timer
    ├── qemu_irq irq
    ├── uint64_t tick_offset
    ├── uint64_t tick_offset_vmstate
    ├── uint64_t alarm_next
    ├── uint32_t alarm_running
    ├── uint32_t irq_pending
    ├── uint32_t irq_enabled
    ├── uint32_t time_high
    └── bool big_endian

寄存器映射（QEMU 与 Linux 一致）
├── 0x00 TIME_LOW    读：返回当前 64 位时间低 32 位，并锁存高 32 位到 time_high
│                    写：设置时间低 32 位（调整 tick_offset）
├── 0x04 TIME_HIGH   读：返回上次 TIME_LOW 读锁存的高 32 位
│                    写：设置时间高 32 位
├── 0x08 ALARM_LOW   读写：alarm_next 低 32 位；写低 32 位会激活 alarm
├── 0x0C ALARM_HIGH  读写：alarm_next 高 32 位
├── 0x10 IRQ_ENABLED 读写：bit0 使能 alarm 中断
├── 0x14 CLEAR_ALARM 写：取消当前 alarm（timer_del）
├── 0x18 ALARM_STATUS 读：alarm_running（1=运行中）
└── 0x1C CLEAR_INTERRUPT 写：清 irq_pending

FDT 实际节点（/soc/rtc@101000）
├── compatible = "google,goldfish-rtc"
├── reg = <0x0 0x101000 0x0 0x1000>
├── interrupt-parent = <0x03>
└── interrupts = <11>

Linux 驱动（drivers/rtc/rtc-goldfish.c）
├── struct goldfish_rtc { void __iomem *base; int irq; struct rtc_device *rtc; }
├── read_time：读 TIME_LOW -> TIME_HIGH，组合为 ns，do_div(NSEC_PER_SEC)
├── set_time：写 TIME_HIGH -> TIME_LOW
├── read_alarm/set_alarm：读写 ALARM_LOW/HIGH，IRQ_ENABLED=1
├── 中断处理：写 CLEAR_INTERRUPT，rtc_update_irq()
└── 配置：CONFIG_RTC_DRV_GOLDFISH=y

注意（ACPI 路径）
├── QEMU virt-acpi-build.c: build_dsdt 注释明确：
│   "When booting the VM with UEFI, UEFI takes ownership of the RTC hardware...
│    we won't generate the RTC ACPI device at all when using UEFI."
├── 因此 ACPI DSDT 中没有 Goldfish RTC 设备
├── EDK2 RealTimeClock.efi 通过 FDT/DT 使用 Goldfish RTC（日志 LibGetTime...）
└── Linux 走 ACPI 时不会从 ACPI 枚举该 RTC；DT/直接启动路径由 rtc-goldfish 驱动
    （本机内核 CONFIG_RTC_DRV_GOLDFISH=y，且 FDT 有 rtc 节点）
```

### 6.3 SiFive test / syscon-reboot / syscon-poweroff

```text
QEMU 设备（hw/misc/sifive_test.c + include/hw/misc/sifive_test.h）
├── 基址 0x100000，MMIO 区域 0x1000
├── 只实现 offset 0 写；读返回 0
├── 访问大小：min 2, max 4；DEVICE_NATIVE_ENDIAN
├── 写值编码
│   ├── status = val & 0xffff
│   ├── code   = (val >> 16) & 0xffff
│   └── status：
│       ├── FINISHER_FAIL  = 0x3333 -> SHUTDOWN_CAUSE_GUEST_PANIC(code)
│       ├── FINISHER_PASS  = 0x5555 -> SHUTDOWN_CAUSE_GUEST_SHUTDOWN(code)
│       ├── FINISHER_RESET = 0x7777 -> qemu_system_reset_request()
│       └── 其它 -> LOG_GUEST_ERROR
└── 结构：SiFiveTestState { SysBusDevice parent_obj; MemoryRegion mmio; }

FDT 节点
├── /soc/test@100000（compatible "sifive,test1","sifive,test0","syscon"）
├── /reboot（compatible "syscon-reboot", regmap=<test phandle>, offset=0, value=0x7777）
└── /poweroff（compatible "syscon-poweroff", regmap=<test phandle>, offset=0, value=0x5555）

Linux 驱动
├── drivers/power/reset/syscon-reboot.c
│   ├── 读 regmap/offset/value 属性
│   └── 写 value 到 regmap 触发复位
├── drivers/power/reset/syscon-poweroff.c
│   └── 写 value 触发关机
└── 本机 systemd poweroff 路径：
    systemd -> reboot(RB_POWER_OFF) -> kernel_power_off()
    -> ACPI 路径下未枚举 DT 的 syscon-poweroff 设备，使用 SBI SRST
       （OpenSBI 注册 platform poweroff，priority=-256）
    -> OpenSBI 写 syscon-poweroff 0x5555 -> QEMU sifive_test 退出
    （DT/直接启动路径下 syscon-poweroff priority=0 会直接写 0x5555）
```

## 7. PCIe GPEX 与 virtio 设备

### 7.1 GPEX PCIe host bridge（QEMU hw/pci-host/gpex.{c,h} + hw/riscv/virt.c: gpex_pcie_init）

```text
QEMU 配置（virt.c: gpex_pcie_init）
├── type：TYPE_GPEX_HOST "gpex-pcihost"
├── ecam_base = 0x30000000，ecam_size = 0x10000000（256 MiB，256 buses）
├── below_4g_mmio_base = 0x40000000，size = 0x40000000（1 GiB）
├── above_4g_mmio_base = 0x400000000，size = 0x400000000（16 GiB）
├── pio_base = 0x3000000，pio_size = 0x10000（64 KiB）
├── num_irqs = PCI_NUM_PINS = 4
├── INTx 连接：gpex_set_irq_num(GPEX_HOST, i, PCIE_IRQ + i)
│   └── i=0..3 -> PLIC source 32..35
├── 根设备：gpex_root，addr = PCI_DEVFN(0,0) = 00:00.0
│   ├── vendor_id = PCI_VENDOR_ID_REDHAT = 0x1B36
│   └── device_id = 0x0008（EDK2 日志 1B36:0008）
├── 状态结构（include/hw/pci-host/gpex.h）
│   ├── GPEXConfig { ecam, mmio32, mmio64, pio, irq, bus, pci_native_hotplug }
│   ├── GPEXHost { PCIExpressHost parent_obj; GPEXRootState gpex_root;
│   │               MemoryRegion io_ioport/io_mmio/io_*_window;
│   │               GPEXIrq *irq; uint8_t num_irqs;
│   │               bool allow_unmapped_accesses; GPEXConfig gpex_cfg; }
│   └── GPEXIrq { int irq_num; ... }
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

EDK2 PciHostBridge 日志
├── ProcessPciHost: Config[0x30000000+0x10000000) Bus[0x0..0xFF]
│                  Io[0x0+0x10000)@0x3000000
│                  Mem32[0x40000000+0x40000000)@0x0
│                  Mem64[0x400000000+0x400000000)@0x0
└── RootBridge: PciRoot(0x0)，root bus 0，255 subordinate buses

FDT 实际节点（/soc/pci@30000000）
├── compatible = "pci-host-ecam-generic"
├── device_type = "pci"
├── #address-cells = <3>，#interrupt-cells = <1>，#size-cells = <2>
├── linux,pci-domain = <0>
├── bus-range = <0 0xff>
├── dma-coherent
├── reg = <0x0 0x30000000 0x0 0x10000000>
├── ranges =
│   ├── I/O：flags 0x1000000, child 0x0, parent 0x3000000, size 0x10000
│   ├── MMIO32：flags 0x2000000, child 0x40000000, parent 0x40000000, size 0x40000000
│   └── MMIO64：flags 0x3000000, child 0x400000000, parent 0x400000000, size 0x400000000
└── interrupt-map / interrupt-map-mask：按 slot/pin swizzle 到 PLIC 32..35

ACPI DSDT（PCI0 / RES0）
├── PCI0：_HID="PNP0A08", _CID="PNP0A03", _SEG=0, _BBN=0, _UID=0,
│         _STR="PCIe 0 Device", _CCA=1
│   ├── _CBA：返回 ECAM base 0x30000000
│   ├── _CRS：bus 0..255、MMIO32/MMIO64/PIO 窗口
│   └── _PRT：L000..L003 四个 GSI link，对应 IRQ 32..35
└── RES0：_HID="PNP0C02"，_CRS ECAM 0x30000000/0x10000000
ACPI MCFG rev 1
├── base_address = 0x30000000
├── pci_segment = 0
├── start_bus = 0
├── end_bus = PCIE_MMCFG_BUS(0x10000000 - 1) = 0xFF
└── reserved = 0
```

### 7.2 实际 PCI 设备与 BAR 资源（EDK2 日志）

```text
PCI 设备发现（PciBusDxe 日志）
├── [00|00|00]  VID=0x1B36 DID=0x0008  GPEX host bridge（root device）
├── [00|01|00]  VID=0x1AF4 DID=0x1001  virtio-blk-pci（transitional）
│   ├── BAR[0]：Io32，Alignment 0x7F，Length 0x80，Offset 0x10
│   ├── BAR[1]：Mem32，Alignment 0xFFF，Length 0x1000，Offset 0x14
│   └── BAR[4]：PMem64，Alignment 0x3FFF，Length 0x4000，Offset 0x20
└── [00|02|00]  VID=0x1AF4 DID=0x1000  virtio-net-pci（transitional）
    ├── BAR[0]：Io32，Alignment 0x1F，Length 0x20，Offset 0x10
    ├── BAR[1]：Mem32，Alignment 0xFFF，Length 0x1000，Offset 0x14
    └── BAR[4]：PMem64，Alignment 0x3FFF，Length 0x4000，Offset 0x20

资源分配（PciBus 日志）
├── I/O 窗口：0x0000..0x0FFF
│   ├── virtio-blk BAR0：0x0，Length 0x80
│   └── virtio-net BAR0：0x80，Length 0x20
├── Mem32 窗口：0x40000000..0x400FFFFF（1 MiB）
│   ├── GPEX OpRom：0x40000000，Length 0x40000
│   ├── virtio-net BAR4：0x40040000，Length 0x4000（Type PMem64）
│   ├── virtio-net BAR1：0x40044000，Length 0x1000
│   └── virtio-blk BAR1：0x40045000，Length 0x1000
└── Mem64 窗口：0x400000000..0x4000FFFFF（1 MiB）
    └── virtio-blk BAR4：0x400000000，Length 0x4000（Type PMem64）

virtio-blk 实际容量（EDK2 VirtioBlkInit 日志）
├── LbaSize = 0x200（512 B）
├── NumBlocks = 0x821800（8,525,824 sectors）
│   └── 8,525,824 * 512 = 4,365,221,888 B（4.07 GiB，与磁盘大小一致）
├── FirstAligned = 0x0（LBA）
├── PhysBlkSize = 0x1（LBA）
└── OptimalTransferLengthGranularity = 0x0（LBA）

virtio-net 默认配置（QEMU 默认，未传 mac）
├── MAC = 52:54:00:12:34:56（net.c: qemu_macaddr_default_if_unset）
├── status = VIRTIO_NET_S_LINK_UP（bit0）
├── max_virtqueue_pairs = 1（默认）
├── host_mtu = 0（未配置，config.mtu=0）
└── 队列：RX queue 0、TX queue 1、control queue 2（若协商 VIRTIO_NET_F_CTRL_VQ）
```

### 7.3 PCI 配置空间与 MSI-X 数据结构（Linux include/uapi/linux/pci_regs.h）

```text
PCI 标准配置头（Type 0，前 64 字节）
├── 0x00 u16 vendor_id
├── 0x02 u16 device_id
├── 0x04 u16 command（bit0 IO, bit1 MEMORY, bit2 MASTER, bit10 INTX_DISABLE）
├── 0x06 u16 status（bit4 CAP_LIST, bit3 INTERRUPT, ...）
├── 0x08 u8 revision_id, 0x09 class_prog, 0x0A u16 class_device
├── 0x0C u8 cache_line_size, 0x0D u8 latency_timer
├── 0x0E u8 header_type（0=normal, 1=bridge）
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
└── PCI 配置空间大小：传统 256 B，PCIe 4 KiB（0x1000）

Capability 结构
├── 每个 capability：+0x00 u8 cap_id, +0x01 u8 next, +0x02 起数据
├── cap_id：0x05 MSI，0x09 VENDOR-SPECIFIC，0x11 MSI-X
├── MSI capability（0x05）
│   ├── +0x02 u16 message_control
│   │   ├── bit0 ENABLE
│   │   ├── bit3:1 QMASK（最大队列）
│   │   ├── bit6:4 QSIZE（配置队列）
│   │   ├── bit7 64BIT
│   │   └── bit8 MASKBIT
│   ├── +0x04 u32 address_lo
│   ├── +0x08 u32 address_hi（若 64BIT）
│   ├── +0x0C u16 data（64 位设备）
│   ├── +0x10 u32 mask（若 MASKBIT）
│   └── +0x14 u32 pending
├── MSI-X capability（0x11）
│   ├── +0x02 u16 message_control
│   │   ├── bit10:0 QSIZE（表项数 - 1）
│   │   ├── bit14 MASKALL
│   │   └── bit15 ENABLE
│   ├── +0x04 u32 table
│   │   ├── bit2:0 BIR（BAR 索引）
│   │   └── bit31:3 TABLE_OFFSET
│   └── +0x08 u32 pba
│       ├── bit2:0 BIR
│       └── bit31:3 PBA_OFFSET
└── MSI-X table entry（16 字节）
    ├── +0x0 u32 msg_addr_lo
    ├── +0x4 u32 msg_addr_hi
    ├── +0x8 u32 msg_data
    └── +0xC u32 vector_ctrl（bit0 MASK）

本场景说明
├── GPEX 仅连接 4 根 INTx 到 PLIC 32..35
├── 平台 aia=none，无 IMSIC/APLIC MSI 控制器；FDT/ACPI 无 msi-parent
├── virtio-pci 设备可提供 MSI-X capability，但 Linux 需要 MSI 中断域；
│   无 MSI 域时回退到 INTx（PLIC 32..35，经 PCI swizzle）
└── EDK2 PciBus 日志只列出 BAR，不打印 MSI-X；实际中断路由见 FDT interrupt-map /
    ACPI _PRT
```

### 7.4 virtio-pci 传输层（QEMU hw/virtio/virtio-pci.c + Linux include/uapi/linux/virtio_pci.h）

```text
设备 ID（include/standard-headers/linux/virtio_ids.h）
├── 1 = VIRTIO_ID_NET
├── 2 = VIRTIO_ID_BLOCK
└── transitional PCI ID：0x1000 + virtio_id（0x1000=net，0x1001=blk）；
    modern-only ID：0x1040 + virtio_id（0x1041=net，0x1042=blk）
本机：00:01.0 1AF4:1001（virtio-blk transitional）
      00:02.0 1AF4:1000（virtio-net transitional）

现代传输（virtio 1.0+）PCI vendor-specific capabilities
├── cfg_type = 1 VIRTIO_PCI_CAP_COMMON_CFG（common config）
├── cfg_type = 2 VIRTIO_PCI_CAP_NOTIFY_CFG（notify；含 notify_off_multiplier）
├── cfg_type = 3 VIRTIO_PCI_CAP_ISR_CFG（ISR）
├── cfg_type = 4 VIRTIO_PCI_CAP_DEVICE_CFG（device-specific config）
├── cfg_type = 5 VIRTIO_PCI_CAP_PCI_CFG（PCI config access）
├── cfg_type = 8 VIRTIO_PCI_CAP_SHARED_MEMORY_CFG
└── cfg_type = 9 VIRTIO_PCI_CAP_VENDOR_CFG

struct virtio_pci_cap（16 字节）
├── +0x00 u8 cap_vndr（=PCI_CAP_ID_VNDR=0x09）
├── +0x01 u8 cap_next
├── +0x02 u8 cap_len
├── +0x03 u8 cfg_type
├── +0x04 u8 bar
├── +0x05 u8 id
├── +0x06 u8 padding[2]
├── +0x08 u32 offset
└── +0x0C u32 length
struct virtio_pci_notify_cap { struct virtio_pci_cap cap; u32 notify_off_multiplier; }
struct virtio_pci_cfg_cap { struct virtio_pci_cap cap; u8 pci_cfg_data[4]; }

struct virtio_pci_common_cfg（modern；偏移见 virtio_pci.h）
├── +0x00 u32 device_feature_select
├── +0x04 u32 device_feature
├── +0x08 u32 guest_feature_select
├── +0x0C u32 guest_feature
├── +0x10 u16 msix_config
├── +0x12 u16 num_queues
├── +0x14 u8 device_status
├── +0x15 u8 config_generation
├── +0x16 u16 queue_select
├── +0x18 u16 queue_size
├── +0x1A u16 queue_msix_vector
├── +0x1C u16 queue_enable
├── +0x1E u16 queue_notify_off
├── +0x20 u32 queue_desc_lo
├── +0x24 u32 queue_desc_hi
├── +0x28 u32 queue_avail_lo
├── +0x2C u32 queue_avail_hi
├── +0x30 u32 queue_used_lo
├── +0x34 u32 queue_used_hi
├── +0x38 u16 queue_notify_data（modern common 扩展）
├── +0x3A u16 queue_reset
├── +0x3C u16 admin_queue_index
└── +0x3E u16 admin_queue_num
宏偏移：VIRTIO_PCI_COMMON_DFSELECT=0, DF=4, GFSELECT=8, GF=12,
        MSIX=16, NUMQ=18, STATUS=20, CFGGENERATION=21, Q_SELECT=22,
        Q_SIZE=24, Q_MSIX=26, Q_ENABLE=28, Q_NOFF=30,
        Q_DESCLO=32, Q_DESCHI=36, Q_AVAILLO=40, Q_AVAILHI=44,
        Q_USEDLO=48, Q_USEDHI=52, Q_NDATA=56, Q_RESET=58,
        ADM_Q_IDX=60, ADM_Q_NUM=62

传统传输（legacy；BAR0 I/O 空间）
├── 0x00 u32 VIRTIO_PCI_HOST_FEATURES
├── 0x04 u32 VIRTIO_PCI_GUEST_FEATURES
├── 0x08 u32 VIRTIO_PCI_QUEUE_PFN
├── 0x0C u16 VIRTIO_PCI_QUEUE_NUM
├── 0x0E u16 VIRTIO_PCI_QUEUE_SEL
├── 0x10 u16 VIRTIO_PCI_QUEUE_NOTIFY
├── 0x12 u8  VIRTIO_PCI_STATUS
├── 0x13 u8  VIRTIO_PCI_ISR（读清）
├── 0x14 u16 VIRTIO_MSI_CONFIG_VECTOR（MSI-X）
├── 0x16 u16 VIRTIO_MSI_QUEUE_VECTOR
├── 0x14/0x18 起 config（取决于 MSI-X）
└── QUEUE_PFN 地址单位：4 KiB（VIRTIO_PCI_QUEUE_ADDR_SHIFT=12）

设备状态位（virtio_config.h）
├── ACKNOWLEDGE = 1
├── DRIVER = 2
├── DRIVER_OK = 4
├── FEATURES_OK = 8
├── NEEDS_RESET = 0x40
└── FAILED = 0x80

特性位（关键）
├── VIRTIO_F_NOTIFY_ON_EMPTY = 24
├── VIRTIO_F_ANY_LAYOUT = 27
├── VIRTIO_F_VERSION_1 = 32
├── VIRTIO_F_ACCESS_PLATFORM = 33
├── VIRTIO_F_RING_PACKED = 34
└── VIRTIO_F_RING_RESET = 40

本机使用方
├── EDK2：VirtioPciDeviceDxe、Virtio10、VirtioBlkDxe、VirtioNetDxe
└── Linux：drivers/virtio/virtio_pci_modern.c / virtio_pci_legacy.c
```

### 7.5 virtqueue（分裂环）数据结构（Linux include/uapi/linux/virtio_ring.h）

```text
描述符表（struct vring_desc，16 字节，16 字节对齐）
├── +0x00 __virtio64 addr（guest 物理地址）
├── +0x08 __virtio32 len（长度）
├── +0x0C __virtio16 flags
│   ├── VRING_DESC_F_NEXT = 1（链式下一项）
│   ├── VRING_DESC_F_WRITE = 2（设备写）
│   └── VRING_DESC_F_INDIRECT = 4（间接描述符表）
└── +0x0E __virtio16 next（下一描述符索引）
    └── packed ring 标志：VRING_PACKED_DESC_F_AVAIL=7, F_USED=15

可用环（struct vring_avail）
├── +0x00 __virtio16 flags（VRING_AVAIL_F_NO_INTERRUPT=1）
├── +0x02 __virtio16 idx（自由递增索引）
└── +0x04 __virtio16 ring[num]（描述符链头）
    └── ring[num] 之后为 used_event（若 VIRTIO_RING_F_EVENT_IDX=29）

已用环（struct vring_used）
├── +0x00 __virtio16 flags（VRING_USED_F_NO_NOTIFY=1）
├── +0x02 __virtio16 idx
└── +0x04 struct vring_used_elem ring[num]
    ├── +0x00 __virtio32 id（描述符链头索引）
    └── +0x04 __virtio32 len（设备写入字节数）
    └── ring[num] 之后为 avail_event

连续内存布局（legacy；vring_init）
├── desc[num]：num * 16 B
├── avail：4 + num*2 + 2（used_event）字节
├── padding 到 align（通常 4096）
├── used：4 + num*8 + 2（avail_event）字节
└── vring_size(num, align) 计算总大小
队列大小：QEMU VIRTQUEUE_MAX_SIZE（通常 1024；具体见 QUEUE_NUM_MAX）
```

### 7.6 virtio-blk 设备（Linux include/uapi/linux/virtio_blk.h + drivers/block/virtio_blk.c）

```text
配置结构 struct virtio_blk_config（packed）
├── +0x00 __virtio64 capacity（512 字节扇区数；本机 0x821800）
├── +0x08 __virtio32 size_max（VIRTIO_BLK_F_SIZE_MAX）
├── +0x0C __virtio32 seg_max（VIRTIO_BLK_F_SEG_MAX）
├── +0x10 struct virtio_blk_geometry { u16 cylinders; u8 heads; u8 sectors; }
├── +0x14 __virtio32 blk_size（VIRTIO_BLK_F_BLK_SIZE；本机 512）
├── +0x18 u8 physical_block_exp
├── +0x19 u8 alignment_offset
├── +0x1A __virtio16 min_io_size
├── +0x1C __virtio32 opt_io_size
├── +0x20 u8 wce, u8 unused
├── +0x22 __virtio16 num_queues（VIRTIO_BLK_F_MQ）
├── +0x24.. discard 参数（VIRTIO_BLK_F_DISCARD）
├── +0x30.. write_zeroes 参数（VIRTIO_BLK_F_WRITE_ZEROES）
├── +0x3C.. secure_erase 参数（VIRTIO_BLK_F_SECURE_ERASE）
└── +0x48.. zoned 参数（VIRTIO_BLK_F_ZONED）

请求结构（Linux drivers/block/virtio_blk.c: struct virtblk_req）
├── struct virtio_blk_outhdr out_hdr
│   ├── +0x00 __virtio32 type（VIRTIO_BLK_T_IN=0 读, OUT=1 写,
│   │                         FLUSH=4, GET_ID=8, DISCARD=11,
│   │                         WRITE_ZEROES=13, SECURE_ERASE=14,
│   │                         ZONE_APPEND=15, ZONE_REPORT=16）
│   ├── +0x04 __virtio32 ioprio
│   └── +0x08 __virtio64 sector（512 字节偏移）
├── in_hdr
│   ├── u8 status（VIRTIO_BLK_S_OK=0, IOERR=1, UNSUPP=2）
│   └── zone_append: { __virtio64 sector; u8 status; }
└── sg_table / scatterlist 数据缓冲

特性位（部分）
├── VIRTIO_BLK_F_SIZE_MAX=1, SEG_MAX=2, GEOMETRY=4, RO=5, BLK_SIZE=6,
│   TOPOLOGY=10, MQ=12, DISCARD=13, WRITE_ZEROES=14, SECURE_ERASE=16,
│   ZONED=17
└── legacy：BARRIER=0, SCSI=7, FLUSH=9, CONFIG_WCE=11

本机实际
├── 设备 00:01.0 1AF4:1001
├── capacity = 0x821800（8,525,824 扇区）
├── LbaSize = 512 B
├── 根盘 /dev/vda -> p2 /dev/vda2
└── Linux：CONFIG_VIRTIO_BLK=y，virtio_pci -> virtio_blk
```

### 7.7 virtio-net 设备（Linux include/uapi/linux/virtio_net.h + drivers/net/virtio_net.c）

```text
配置结构 struct virtio_net_config（packed）
├── +0x00 u8 mac[6]（VIRTIO_NET_F_MAC）
├── +0x06 __virtio16 status（VIRTIO_NET_F_STATUS；bit0 LINK_UP, bit1 ANNOUNCE）
├── +0x08 __virtio16 max_virtqueue_pairs（VIRTIO_NET_F_MQ）
├── +0x0A __virtio16 mtu（VIRTIO_NET_F_MTU）
├── +0x0C __le32 speed（VIRTIO_NET_F_SPEED_DUPLEX）
├── +0x10 u8 duplex
├── +0x11 u8 rss_max_key_size
├── +0x12 __virtio16 rss_max_indirection_table_length
└── +0x14 __le32 supported_hash_types

报文头 struct virtio_net_hdr_v1（12 字节）
├── +0x00 u8 flags（NEEDS_CSUM=1, DATA_VALID=2, RSC_INFO=4,
│                   UDP_TUNNEL_CSUM=8）
├── +0x01 u8 gso_type（NONE=0, TCPV4=1, UDP=3, TCPV6=4, UDP_L4=5,
│                      UDP_TUNNEL_IPV4=0x20, UDP_TUNNEL_IPV6=0x40, ECN=0x80）
├── +0x02 __virtio16 hdr_len
├── +0x04 __virtio16 gso_size
├── +0x06 union { csum_start/csum_offset; start/offset; rsc{segments,dup_acks}; }
├── +0x0A __virtio16 num_buffers（MRG_RXBUF）
└── hash 扩展：virtio_net_hdr_v1_hash 追加 hash_value_lo/hi、hash_report、padding

特性位（关键）
├── CSUM=0, GUEST_CSUM=1, CTRL_GUEST_OFFLOADS=2, MTU=3, MAC=5,
│   GSO=6（legacy）, GUEST_TSO4=7, GUEST_TSO6=8, GUEST_ECN=9,
│   GUEST_UFO=10, HOST_TSO4=11, HOST_TSO6=12, HOST_ECN=13, HOST_UFO=14,
│   MRG_RXBUF=15, STATUS=16, CTRL_VQ=17, CTRL_RX=18, CTRL_VLAN=19,
│   CTRL_RX_EXTRA=20, GUEST_ANNOUNCE=21, MQ=22, CTRL_MAC_ADDR=23
└── 队列：RX queue 0（virtqueue），TX queue 1，control queue 2（若 CTRL_VQ）

本机实际
├── 设备 00:02.0 1AF4:1000
├── MAC = 52:54:00:12:34:56（QEMU 默认）
├── status = LINK_UP
├── max_virtqueue_pairs = 1
└── Linux：CONFIG_VIRTIO_NET=y，virtio_pci -> virtio_net
```

## 8. 引导协议与固件表结构

### 8.1 RISC-V Image 头（arch/riscv/include/asm/image.h + 实际 Image-7.1.8）

```text
struct riscv_image_header（64 字节；实际 build/targets/riscv64/lfs/boot/Image-7.1.8）
├── +0x00 u32 code0        = 0x106f5a4d（低两字节 "MZ"；c.li s4,-13）
├── +0x04 u32 code1        = 0x00010f60（j _start_kernel）
├── +0x08 u64 text_offset  = 0x0000000000200000（2 MiB）
├── +0x10 u64 image_size   = 0x0000000001a9c000（27,901,952 B，含 BSS）
├── +0x18 u64 flags        = 0x0（bit0=0 -> little-endian）
├── +0x20 u32 version      = 0x00000002（0.2）
├── +0x24 u32 res1         = 0
├── +0x28 u64 res2         = 0
├── +0x30 u64 magic        = "RISCV\0\0\0"（u64 LE = 0x0000005643534952）
├── +0x38 u32 magic2       = "RSC\x05"（u32 LE = 0x05435352）
└── +0x3C u32 res3         = 0x00000040（PE COFF 头偏移）
说明：
- 文件大小 27,460,608 B；image_size 0x1A9C000 包含 BSS，大于文件；
- .data 段虚拟大小 0xC9C000，原始大小 0xC30400，差 0x6BC00 为 BSS；
- 头宏：RISCV_IMAGE_MAGIC="RISCV\0\0\0"，RISCV_IMAGE_MAGIC2="RSC\x05"，
  RISCV_HEADER_VERSION=0x0002，RISCV_IMAGE_FLAG_LE=0。
```

### 8.2 PE/COFF 与 EFI stub（arch/riscv/kernel/efi-header.S + libstub/riscv*.c）

```text
实际 PE/COFF 头（Image-7.1.8，PE 偏移 0x40）
├── PE 签名            = "PE\0\0"（0x00004550）
├── COFF Header（20 字节，0x44 起）
│   ├── Machine              = 0x5064（IMAGE_FILE_MACHINE_RISCV64）
│   ├── NumberOfSections     = 2
│   ├── TimeDateStamp        = 0
│   ├── PointerToSymbolTable = 0
│   ├── NumberOfSymbols      = 0
│   ├── SizeOfOptionalHeader = 0x00A0（160）
│   └── Characteristics      = 0x0206（DEBUG_STRIPPED|EXECUTABLE|LINE_NUMS_STRIPPED）
├── Optional Header（PE32+，0x58 起，0xA0 字节）
│   ├── Magic                    = 0x020B（PE32+）
│   ├── Major/MinorLinkerVersion = 0x02 / 0x14
│   ├── SizeOfCode               = 0x00DFF000
│   ├── SizeOfInitializedData    = 0x00C9C000
│   ├── SizeOfUninitializedData  = 0
│   ├── AddressOfEntryPoint      = 0x00C49FDA（__efistub_efi_pe_entry - _start）
│   ├── BaseOfCode               = 0x00001000
│   ├── ImageBase                = 0
│   ├── SectionAlignment         = 0x1000（PECOFF_SECTION_ALIGNMENT）
│   ├── FileAlignment            = 0x200（PECOFF_FILE_ALIGNMENT）
│   ├── Major/MinorImageVersion  = 3 / 0（LINUX_EFISTUB_MAJOR/MINOR）
│   ├── SizeOfImage              = 0x01A9C000
│   ├── SizeOfHeaders            = 0x00001000
│   ├── Subsystem                = 10（IMAGE_SUBSYSTEM_EFI_APPLICATION）
│   ├── DllCharacteristics       = 0x0100（NX_COMPAT）
│   ├── NumberOfRvaAndSizes      = 6
│   └── DataDirectories[6]       = 全 0（Export/Import/Resource/Exception/Cert/BaseReloc）
└── Section Table（0xF8 起，每项 40 字节）
    ├── .text：VirtualSize 0x00DFF000，VirtualAddress 0x00001000，
    │          SizeOfRawData 0x00DFF000，PointerToRawData 0x00001000，
    │          Characteristics 0x60000020（CNT_CODE|MEM_READ|MEM_EXECUTE）
    └── .data：VirtualSize 0x00C9C000，VirtualAddress 0x00E00000，
               SizeOfRawData 0x00C30400，PointerToRawData 0x00E00000，
               Characteristics 0xC0000040（CNT_INITIALIZED_DATA|MEM_READ|MEM_WRITE）

EDK2 加载日志（PE 加载）
├── GRUB 加载内核映像：Loading driver at 0x00098A08000 EntryPoint=0x00099651FDA
│   ├── ImageBase = 0x98A08000
│   ├── EntryPoint = 0x98A08000 + 0xC49FDA = 0x99651FDA
│   ├── SizeOfImage = 0x1A9C000
│   └── .text @0x98A09000（0xDFF000），.data @0x99808000（0xC9C000）
└── 后续 EFI stub 可调用 efi_kaslr_relocate_kernel() 重定位

EFI stub 执行流程（Linux drivers/firmware/efi/libstub/）
├── efi_pe_entry(handle, systab)（efi-stub-entry.c:35）
│   ├── 保存 efi_system_table = systab
│   ├── 检查 systab->hdr.signature == EFI_SYSTEM_TABLE_SIGNATURE（0x5453595320494249）
│   ├── handle_protocol(handle, LOADED_IMAGE_PROTOCOL_GUID, &image)
│   │   └── GUID = 5b1b31a1-9562-11d2-8e3f-00a0c969723b
│   ├── efi_handle_cmdline(image, &cmdline_ptr)
│   │   └── 从 image->load_options / load_options_size 取命令行
│   ├── handle_kernel_image(&image_addr, &image_size, ...)（riscv-stub.c:26）
│   │   ├── kernel_size = _edata - _start
│   │   ├── kernel_codesize = __init_text_end - _start
│   │   ├── kernel_memsize = kernel_size + (_end - _edata)
│   │   ├── efi_kaslr_relocate_kernel(image_addr, reserve_addr, ...)
│   │   │   └── 本机 CONFIG_RANDOMIZE_BASE 未启用：不随机化；若当前加载地址
│   │   │       满足对齐/范围则原地使用，否则分配对齐页并 memcpy 重定位
│   │   └── stext_offset() = _start_kernel - _start（riscv-stub.c:14）
│   ├── efi_stub_common(handle, image, image_addr, cmdline_ptr)
│   │   ├── check_platform_features()（riscv.c:59）
│   │   │   ├── get_boot_hartid_from_efi()：locate RISCV_EFI_BOOT_PROTOCOL_GUID
│   │   │   │   ├── GUID = ccd15fec-6f73-4eec-8395-3e69e4b940bf
│   │   │   │   └── get_boot_hartid(&hartid)
│   │   │   └── 失败则 get_boot_hartid_from_fdt()：读 FDT /chosen/boot-hartid
│   │   ├── efi_load_initrd / efi_random_get_seed / install_memreserve_table
│   │   └── efi_boot_kernel(handle, image, image_addr, cmdline_ptr)
│   │       ├── allocate_new_fdt_and_exit_boot()
│   │       │   ├── get_fdt()：从 EFI config table DEVICE_TREE_GUID
│   │       │   │   └── GUID = b1b621d5-f19c-41a5-830b-d9152c69aae0
│   │       │   ├── update_fdt()：写入 /chosen
│   │       │   │   ├── bootargs（cmdline）
│   │       │   │   ├── linux,uefi-system-table
│   │       │   │   ├── linux,uefi-mmap-start
│   │       │   │   ├── linux,uefi-mmap-size
│   │       │   │   ├── linux,uefi-mmap-desc-size
│   │       │   │   ├── linux,uefi-mmap-desc-ver
│   │       │   │   └── kaslr-seed（若 CONFIG_RANDOMIZE_BASE）
│   │       │   ├── efi_exit_boot_services()
│   │       │   └── SetVirtualAddressMap（若支持）
│   │       └── efi_enter_kernel(kernel_addr, fdt_addr, fdt_size)（riscv.c:84）
│   │           ├── kernel_entry = entrypoint + stext_offset()
│   │           ├── csr_write(CSR_SATP, 0)   # 关闭 MMU
│   │           ├── a0 = hartid
│   │           ├── a1 = fdt
│   │           └── jump_kernel(hartid, fdt)
│   └── efi_free(image_size, image_addr)
└── 到达 _start_kernel 时：S-mode、MMU off、a0=hartid 0、a1=FDT 新地址
```

### 8.3 RISC-V EFI Boot Protocol 与 EFI 核心结构

```text
RISCV_EFI_BOOT_PROTOCOL_GUID（include/linux/efi.h:426）
├── 0xccd15fec-0x6f73-0x4eec-0x8395-0x3e69e4b940bf
└── EDK2 CpuDxeRiscV64 日志：
    InstallProtocolInterface: CCD15FEC-6F73-4EEC-8395-3E69E4B940BF 9FE16D88

struct riscv_efi_boot_protocol（efistub.h:998）
├── u64 revision
└── efi_status_t (*get_boot_hartid)(struct riscv_efi_boot_protocol *,
                                    unsigned long *boot_hartid)

EFI 核心结构（include/linux/efi.h）
├── efi_table_hdr_t（24 字节）
│   ├── +0x00 u64 signature
│   ├── +0x08 u32 revision
│   ├── +0x0C u32 headersize
│   ├── +0x10 u32 crc32
│   └── +0x14 u32 reserved
├── efi_system_table_t（64 位布局，0x78 字节）
│   ├── +0x00 efi_table_hdr_t hdr（24 字节）
│   ├── +0x18 u64 fw_vendor（CHAR16* 物理地址）
│   ├── +0x20 u32 fw_revision
│   ├── +0x24 u32 padding
│   ├── +0x28 u64 con_in_handle
│   ├── +0x30 con_in（simple_text_input_protocol*）
│   ├── +0x38 u64 con_out_handle
│   ├── +0x40 con_out（simple_text_output_protocol*）
│   ├── +0x48 stderr_handle
│   ├── +0x50 stderr
│   ├── +0x58 runtime（efi_runtime_services_t*）
│   ├── +0x60 boottime（efi_boot_services_t*）
│   ├── +0x68 u64 nr_tables
│   └── +0x70 tables（efi_config_table_t*）
├── efi_loaded_image_t（efistub.h:612）
│   ├── +0x00 u32 revision
│   ├── +0x08 efi_handle_t parent_handle
│   ├── +0x10 efi_system_table_t *system_table
│   ├── +0x18 efi_handle_t device_handle
│   ├── +0x20 void *file_path（device path）
│   ├── +0x28 void *reserved
│   ├── +0x30 u32 load_options_size
│   ├── +0x38 void *load_options（命令行）
│   ├── +0x40 void *image_base
│   ├── +0x48 u64 image_size
│   ├── +0x50 u32 image_code_type
│   ├── +0x54 u32 image_data_type
│   └── +0x58 unload 函数指针
├── efi_config_table_t
│   ├── efi_guid_t guid（16 字节）
│   └── void *table
├── efi_memory_desc_t（40 字节）
│   ├── +0x00 u32 type
│   ├── +0x04 u32 pad
│   ├── +0x08 u64 phys_addr
│   ├── +0x10 u64 virt_addr
│   ├── +0x18 u64 num_pages
│   └── +0x20 u64 attribute
├── 内存类型：RESERVED=0, LOADER_CODE=1, LOADER_DATA=2, BOOT_SERVICES_CODE=3,
│             BOOT_SERVICES_DATA=4, RUNTIME_SERVICES_CODE=5,
│             RUNTIME_SERVICES_DATA=6, CONVENTIONAL_MEMORY=7,
│             UNUSABLE_MEMORY=8, ACPI_RECLAIM_MEMORY=9, ACPI_MEMORY_NVS=10,
│             MEMORY_MAPPED_IO=11, MEMORY_MAPPED_IO_PORT_SPACE=12,
│             PAL_CODE=13, PERSISTENT_MEMORY=14, UNACCEPTED_MEMORY=15
├── 属性：UC=bit0, WC=bit1, WT=bit2, WB=bit3, UCE=bit4, WP=bit12,
│         RP=bit13, XP=bit14, NV=bit15, MORE_RELIABLE=bit16,
│         RO=bit17, SP=bit18, CPU_CRYPTO=bit19, HOT_PLUGGABLE=bit20,
│         RUNTIME=bit63
└── 其他关键 GUID
    ├── DEVICE_TREE_GUID = b1b621d5-f19c-41a5-830b-d9152c69aae0
    ├── ACPI_20_TABLE_GUID = 8868e871-e4f1-11d3-bc22-0080c73c8881
    ├── SMBIOS_TABLE_GUID = eb9d2d31-2d88-11d3-9a16-0090273fc14d
    ├── SMBIOS3_TABLE_GUID = f2fd1544-9794-4a2c-992e-e5bbcf20e394
    └── LOADED_IMAGE_PROTOCOL_GUID = 5b1b31a1-9562-11d2-8e3f-00a0c969723b
```

### 8.4 Linux head.S / setup_arch / SBI/EFI/ACPI 初始化

```text
arch/riscv/kernel/head.S
├── _start（Image 头之后）
│   ├── CONFIG_EFI：c.li s4,-13（解码为 "MZ"）；j _start_kernel
│   └── 头字段（见 8.1）；PE 头（见 8.2）
├── relocate_enable_mmu
│   ├── 计算 kernel_map 偏移，修正 ra
│   ├── stvec = 虚拟地址 1f
│   ├── satp = (a0 >> PAGE_SHIFT) | satp_mode
│   ├── 写 trampoline_pg_dir 到 satp，sfence.vma
│   ├── 1: 重载 gp
│   └── 写 kernel 页表到 satp，sfence.vma
├── _start_kernel
│   ├── csrw sie, zero；csrw sip, zero（屏蔽中断）
│   ├── S-mode：li t0, 0x2；csrw scounteren, t0（允许读 time CSR）
│   ├── load_global_pointer
│   ├── li t0, SR_FS_VS；csrc sstatus, t0（关闭 FPU/Vector）
│   ├── 清 BSS（__bss_start..__bss_stop）
│   ├── boot_cpu_hartid = a0
│   ├── tp = init_task；sp = init_thread_union + THREAD_SIZE - PT_SIZE_ON_STACK
│   ├── a0 = a1（FDT 物理地址）；a3 = .Lsecondary_park；stvec = a3
│   ├── call setup_vm（建立早期页表，解析 FDT）
│   ├── call relocate_enable_mmu
│   ├── call .Lsetup_trap_vector（stvec = handle_exception；sscratch = 0）
│   ├── 恢复 tp/sp
│   ├── （可选）SBI FWFT shadow stack
│   ├── call soc_early_init
│   └── tail start_kernel
└── secondary_start_sbi（SMP；本机 1 hart 不走）

arch/riscv/kernel/setup.c: setup_arch
├── parse_dtb()：early_init_dt_scan(dtb_early_va, dtb_early_pa)
│   ├── 扫描 /chosen、/cpus、/memory 等
│   ├── 取 /chosen/bootargs -> boot_command_line
│   └── 打印 "Machine model: riscv-virtio,qemu"
├── setup_initial_init_mm(_stext, _etext, _edata, _end)
├── early_ioremap_setup()
├── sbi_init()（见 3.4）
├── jump_label_init()
├── parse_early_param()
├── efi_init()（解析 EFI 系统表/配置表/内存图）
├── paging_init()
├── acpi_boot_table_init()（arch/riscv/kernel/acpi.c:126）
│   ├── 若 EFI acpi20 有效且未 acpi=off -> enable_acpi()
│   ├── acpi_table_init() + acpi_fadt_sanity_check()
│   │   ├── 要求 FADT revision >= 6.6
│   │   └── 要求 ACPI_FADT_HW_REDUCED（bit20）
│   └── acpi_parse_spcr(earlycon_acpi_spcr_enable, true)
├── if (acpi_disabled) unflatten_device_tree()；else 使用 ACPI
├── misc_mem_init()
├── init_resources()
├── setup_smp()
├── if (!acpi_disabled) { acpi_init_rintc_map(); acpi_map_cpus_to_nodes(); }
├── riscv_init_cbo_blocksizes()
├── riscv_fill_hwcap()
│   ├── ACPI：读 RHCT ISA 节点（drivers/acpi/riscv/rhct.c）
│   └── DT：读 riscv,isa-extensions / riscv,isa
├── apply_boot_alternatives()
└── init_rt_signal_env()

arch/riscv/kernel/time.c: time_init
├── DT：/cpus/timebase-frequency = 10,000,000
├── ACPI：RHCT.time_base_freq = 10,000,000
├── lpj_fine = riscv_timebase / HZ
├── timer_probe() -> timer-riscv（见 4.2）
└── tick_setup_hrtimer_broadcast()
```

### 8.5 GRUB standalone riscv64-efi 配置与加载

```text
GRUB 生成（chapter11-diskboot-uefi.sh）
├── grub-mkstandalone（GRUB 2.14，riscv64-efi）
├── 输出：BOOTRISCV64.EFI（4,009,984 B，0x3D3000）
├── 模块：part_gpt part_msdos fat ext2 normal linux boot search
│         search_fs_file search_fs_uuid search_label echo serial
│         terminal test configfile
├── 嵌入配置：boot/grub/grub.cfg=$GRUB_CFG
└── ESP 路径：/EFI/BOOT/BOOTRISCV64.EFI

嵌入的 grub.cfg（脚本生成）
├── set timeout=0
├── set default=0
├── echo GRUB_START
├── search --no-floppy --file --set=root /boot/Image-7.1.8
├── echo GRUB_ROOT=$root
├── linux /boot/Image-7.1.8 root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
├── echo GRUB_LINUX_OK
└── boot

实际加载日志（EDK2 BdsDxe）
├── FSOpen: Open '\EFI\BOOT\BOOTRISCV64.EFI' Success
├── [Bds] Expand PciRoot(0x0)/Pci(0x1,0x0)
│         -> .../HD(1,GPT,22222222-3333-4444-5555-666666666666,0x800,0x20000)/\EFI\BOOT\BOOTRISCV64.EFI
├── Loading driver at 0x0009DED5000 EntryPoint=0x0009DED6000（GRUB）
├── GRUB_START
├── GRUB_ROOT=hd0,gpt2
├── GRUB_LINUX_OK
├── Loading driver at 0x00098A08000 EntryPoint=0x00099651FDA（Linux Image PE）
└── 内核命令行实际 /proc/cmdline：
    BOOT_IMAGE=/boot/Image-7.1.8 root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
```

### 8.6 FDT 数据结构与 QEMU virt 实际设备树

```text
FDT 头（通过 `-machine virt,dumpdtb=$TMP_ROOT/riscv-virt.dtb` 导出，4996 B）
├── +0x00 u32 magic            = 0xD00DFEED
├── +0x04 u32 totalsize        = 0x1384（4996）
├── +0x08 u32 off_dt_struct    = 0x38
├── +0x0C u32 off_dt_strings   = 0x1190
├── +0x10 u32 off_mem_rsvmap   = 0x28
├── +0x14 u32 version          = 17
├── +0x18 u32 last_comp_version= 16
├── +0x1C u32 boot_cpuid_phys  = 0
├── +0x20 u32 size_dt_strings  = 0x1F4（500）
└── +0x24 u32 size_dt_struct   = 0x1158（4440）

实际设备树（dtc -I dtb -O dts，QEMU 10.0.13 -machine virt -m 512M -smp 1）
/ {
    #address-cells = <0x02>; #size-cells = <0x02>;
    compatible = "riscv-virtio";
    model = "riscv-virtio,qemu";

    poweroff { compatible="syscon-poweroff"; regmap=<0x04>; offset=<0x0>; value=<0x5555>; };
    reboot   { compatible="syscon-reboot";   regmap=<0x04>; offset=<0x0>; value=<0x7777>; };

    platform-bus@4000000 {
        compatible = "qemu,platform", "simple-bus";
        ranges = <0x0 0x0 0x4000000 0x2000000>;
        #address-cells = <0x1>; #size-cells = <0x1>;
        interrupt-parent = <0x03>;
    };

    memory@80000000 {
        device_type = "memory";
        reg = <0x0 0x80000000 0x0 0x20000000>;   # 512 MiB
    };

    cpus {
        #address-cells = <0x1>; #size-cells = <0x0>;
        timebase-frequency = <0x989680>;          # 10,000,000 Hz
        cpu@0 {
            phandle = <0x01>;
            device_type = "cpu";
            reg = <0x0>;
            status = "okay";
            compatible = "riscv";
            mmu-type = "riscv,sv57";
            riscv,isa = "rv64imafdch_zic64b_..._svvptc";
            riscv,isa-base = "rv64i";
            riscv,isa-extensions = "i","m","a","f","d","c","h",...;
            riscv,cbom-block-size = <0x40>;
            riscv,cboz-block-size = <0x40>;
            riscv,cbop-block-size = <0x40>;
            interrupt-controller {
                #interrupt-cells = <0x1>;
                interrupt-controller;
                compatible = "riscv,cpu-intc";
                phandle = <0x02>;
            };
        };
        cpu-map { cluster0 { core0 { cpu = <0x01>; }; }; };
    };

    pmu {
        compatible = "riscv,pmu";
        riscv,event-to-mhpmcounters =
            <0x01 0x01 0x7fff9 0x02 0x02 0x7fffc
             0x10019 0x10019 0x7fff8 0x1001b 0x1001b 0x7fff8
             0x10021 0x10021 0x7fff8>;
    };

    fw-cfg@10100000 {
        compatible = "qemu,fw-cfg-mmio";
        reg = <0x0 0x10100000 0x0 0x18>;
        dma-coherent;
    };

    flash@20000000 {
        compatible = "cfi-flash";
        reg = <0x0 0x20000000 0x0 0x2000000
               0x0 0x22000000 0x0 0x2000000>;
        bank-width = <0x4>;
    };

    aliases { serial0 = "/soc/serial@10000000"; };
    chosen  { stdout-path = "/soc/serial@10000000"; rng-seed = <...>; };

    soc {
        #address-cells = <0x02>; #size-cells = <0x02>;
        compatible = "simple-bus"; ranges;

        rtc@101000 {
            compatible = "google,goldfish-rtc";
            reg = <0x0 0x101000 0x0 0x1000>;
            interrupt-parent = <0x03>; interrupts = <0x0b>;
        };
        serial@10000000 {
            compatible = "ns16550a";
            reg = <0x0 0x10000000 0x0 0x100>;
            clock-frequency = <0x384000>;       # 3,686,400
            interrupt-parent = <0x03>; interrupts = <0x0a>;
        };
        test@100000 {
            compatible = "sifive,test1", "sifive,test0", "syscon";
            reg = <0x0 0x100000 0x0 0x1000>;
            phandle = <0x04>;
        };
        virtio_mmio@10001000 .. @10008000（8 个） {
            compatible = "virtio,mmio";
            reg = <0x0 (0x10001000 + i*0x1000) 0x0 0x1000>;
            interrupt-parent = <0x03>; interrupts = <1..8>;
        };
        plic@c000000 {
            compatible = "sifive,plic-1.0.0", "riscv,plic0";
            reg = <0x0 0xc000000 0x0 0x600000>;
            interrupts-extended = <0x02 0x0b 0x02 0x09>;
            riscv,ndev = <0x5f>;
            interrupt-controller; #interrupt-cells = <0x1>; #address-cells = <0x0>;
            phandle = <0x03>;
        };
        clint@2000000 {
            compatible = "sifive,clint0", "riscv,clint0";
            reg = <0x0 0x2000000 0x0 0x10000>;
            interrupts-extended = <0x02 0x03 0x02 0x07>;
        };
        pci@30000000 {
            compatible = "pci-host-ecam-generic";
            device_type = "pci";
            #address-cells = <0x3>; #interrupt-cells = <0x1>; #size-cells = <0x2>;
            linux,pci-domain = <0x0>;
            bus-range = <0x0 0xff>;
            dma-coherent;
            reg = <0x0 0x30000000 0x0 0x10000000>;
            ranges = <0x1000000 0x0 0x0 0x0 0x3000000 0x0 0x10000
                      0x2000000 0x0 0x40000000 0x0 0x40000000 0x0 0x40000000
                      0x3000000 0x4 0x0 0x4 0x0 0x4 0x0>;
            interrupt-map-mask = <0x1800 0x0 0x0 0x7>;
            interrupt-map = <... 0x03 0x20 ... 0x03 0x21 ... 0x03 0x22 ... 0x03 0x23>;
        };
    };
};
说明：
- 以上为 QEMU 生成并传给 OpenSBI/EDK2 的原始 FDT；Linux EFI stub 会更新
  /chosen（bootargs、UEFI 属性；本机未启用 CONFIG_RANDOMIZE_BASE，不写 kaslr-seed），
  并在新地址分配更新后的 FDT；
- QEMU FDT 中无 /chosen/boot-hartid；本机 Linux stub 通过 EFI boot protocol 取 hartid。
```

### 8.7 ACPI 表结构（QEMU hw/riscv/virt-acpi-build.c + Linux include/acpi/）

```text
EDK2 安装日志
├── OnRootBridgesConnected: root bridges have been connected, installing ACPI tables
├── InstallQemuFwCfgTables: installed 6 tables
└── 表集合：DSDT、FADT、MADT(APIC)、RHCT、SPCR、MCFG（共 6 表；
    XSDT 指向 FADT/MADT/RHCT/SPCR/MCFG 5 表，DSDT 由 FADT.xdsdt 指向；
    RSDP rev2 指向 XSDT）

DSDT（rev 2，AML）
├── \_SB.C000（CPU0）
│   ├── _HID = "ACPI0007"
│   ├── _UID = 0（hartid）
│   └── _MAT = RINTC 子表（36 字节，见下）
├── \_SB.FWCF（fw_cfg）
│   ├── _HID = "QEMU0002"
│   ├── _STA = 0xB（present/functioning/decoding）
│   ├── _CCA = 1
│   └── _CRS = memory32 0x10100000 / 0x18
├── \_SB.IC00（PLIC）
│   ├── _HID = "RSCV0001"
│   ├── _UID = 0
│   ├── _GSB = 0（GSI base）
│   └── _CRS = memory32 0xC000000 / 0x600000
├── \_SB.COM0（UART0）
│   ├── _HID = "RSCV0003"
│   ├── _UID = 0
│   ├── _CRS = memory32 0x10000000 / 0x100 + IRQ 10
│   └── _DSD：clock-frequency = 3686400
├── \_SB.VR00..VR07（virtio-mmio × 8）
│   ├── _HID = "LNRO0005"
│   ├── _UID = 0..7
│   ├── _CCA = 1
│   └── _CRS = memory32 0x10001000+i*0x1000 / 0x1000 + IRQ 1+i
├── \_SB.PCI0（GPEX host bridge）
│   ├── _HID = "PNP0A08"，_CID = "PNP0A03"
│   ├── _SEG = 0，_BBN = 0，_UID = 0，_CCA = 1
│   ├── _STR = "PCIe 0 Device"
│   ├── _CBA = 0x30000000（ECAM base）
│   ├── _CRS = bus 0..255 + MMIO32/MMIO64/PIO 窗口
│   ├── _PRT = 4 个 GSI link（L000..L003 -> IRQ 32..35）
│   └── RES0（_HID="PNP0C02"，_CRS ECAM 0x30000000/0x10000000）
└── 注意：DSDT 不含 RTC 设备（UEFI 拥有 RTC，QEMU 不生成 AML RTC）

FADT（rev 6，minor 6）
├── flags = 1 << 20 = 0x00100000（ACPI_FADT_F_HW_REDUCED_ACPI）
├── xdsdt 指向 DSDT
└── Linux acpi_fadt_sanity_check 要求 rev>=6.6 且 HW_REDUCED

MADT / APIC（rev 7）
├── Local Interrupt Controller Address = 0
├── MADT Flags = 0
├── RINTC 子表（type 24，length 36）
│   ├── version = 1
│   ├── reserved = 0
│   ├── flags = 1（Enabled）
│   ├── hart_id = 0
│   ├── uid = 0
│   ├── ext_intc_id = 0x00000001（socket 0, index 2*0+1=1）
│   │   └── Linux 解析：context_id=1, aplic_plic_id=0
│   ├── imsic_addr = 0
│   └── imsic_size = 0
└── PLIC 子表（type 27，length 36）
    ├── version = 1
    ├── id = 0
    ├── hw_id[8] = 0
    ├── num_irqs = 95
    ├── max_prio = 0
    ├── flags = 0
    ├── size = 0x600000
    ├── base_addr = 0xC000000
    └── gsi_base = 0

RHCT（rev 1；RISC-V Hart Capabilities Table）
├── header
├── flags = 0（bit0 TIMER_CANNOT_WAKEUP_CPU 未置）
├── time_base_freq = 10,000,000（0x989680）
├── node_count = 4
├── node_offset = 56（0x38）
├── Node[0] ISA String（type 0）
│   ├── length = aligned(8 + strlen(isa)+1)
│   ├── revision = 1
│   ├── isa_length = strlen(isa)+1
│   └── isa = 与 FDT riscv,isa 相同的完整字符串
│       "rv64imafdch_zic64b_zicbom_zicbop_zicboz_ziccamoa_ziccif_zicclsm_ziccrse_zicntr_zicsr_zifencei_zihintntl_zihintpause_zihpm_zmmul_za64rs_zaamo_zalrsc_zawrs_zfa_zca_zcd_zba_zbb_zbc_zbs_shcounterenw_shgatpa_shtvala_shvsatpa_shvstvala_shvstvecd_ssccptr_sscounterenw_sstc_sstvala_sstvecd_ssu64xl_svadu_svvptc"
├── Node[1] CMO（type 1，length 10）
│   ├── revision = 1
│   ├── cbom_size = ctz(64) = 6（64 B）
│   ├── cbop_size = 0
│   └── cboz_size = ctz(64) = 6（64 B）
├── Node[2] MMU（type 2，length 8）
│   ├── revision = 1
│   └── mmu_type = 2（Sv57）
└── Node[3] HART_INFO（type 0xFFFF，length 24）
    ├── revision = 1
    ├── num_offsets = 3（ISA/CMO/MMU）
    ├── uid = 0
    └── offsets[3] = { ISA 节点偏移, CMO 节点偏移, MMU 节点偏移 }
Linux 消费：
- time_init() 取 time_base_freq；
- riscv_fill_hwcap_from_isa_string() 取 ISA 节点；
- riscv_init_cbo_blocksizes() 取 CMO 节点；
- timer-riscv 以 RHCT 签名注册 ACPI timer。

SPCR（rev 4）
├── interface_type = 0x12（16550 compatible）
├── base_addr = GAS(System Memory, width=32, offset=0, size=1, addr=0x10000000)
├── interrupt_type = 0x10（bit4 RISC-V PLIC/APLIC）
├── pc_interrupt = 0
├── interrupt = 10（GSI）
├── baud_rate = 7（115200）
├── parity = 0，stop_bits = 1，flow_control = 0
├── terminal_type = 3（ANSI），language = 0
├── pci_device_id = 0xFFFF，pci_vendor_id = 0xFFFF
├── pci_bus/device/function/flags/segment = 0
├── uart_clk_freq = 0，precise_baudrate = 0
├── namespace_string_length = 1，offset = 88
└── namespace_string = "."

MCFG（rev 1）
├── reserved[8] = 0
└── allocation[0]
    ├── address = 0x30000000
    ├── pci_segment = 0
    ├── start_bus_number = 0
    ├── end_bus_number = 0xFF
    └── reserved = 0

XSDT（rev 1）与 RSDP（rev 2）
├── XSDT 条目：FADT、MADT、RHCT、SPCR、MCFG（5 个 64 位物理地址）
├── DSDT 不在 XSDT 中，由 FADT.xdsdt 指向（合计 6 表）
├── RSDP：signature "RSD PTR "，revision=2，OEMID，XSDT 地址（RSDT=0）
└── EDK2 通过 fw_cfg etc/acpi/tables + etc/table-loader 完成指针重定位与校验和
```

### 8.8 SMBIOS 数据结构（日志与 Linux DMI）

```text
QEMU 生成（hw/riscv/virt.c: virt_build_smbios + hw/smbios/smbios.c）
├── smbios_get_tables(ms, SMBIOS_ENTRY_POINT_TYPE_64, mem_array, 1, ...)
├── smbios_set_defaults("QEMU", "QEMU Virtual Machine", "virt")
├── 处理器家族：rv64 -> 0x201
├── 物理内存数组：{ address=0x80000000, length=0x20000000 }
└── 生成的类型：0,1,2,3,4,8,9,11,16,17,19,32,38,41,127
    └── 通过 fw_cfg 文件暴露：
        ├── etc/smbios/smbios-tables
        └── etc/smbios/smbios-anchor（SMBIOS 3.0 64-bit entry point）

EDK2 SmbiosPlatformDxe 日志（实际添加到 64 位表）
├── DetectSmbiosVersion: SMBIOS version from QEMU: 0x0300
├── SmbiosAdd: type 1  size 0x3B（System Information）
├── SmbiosAdd: type 3  size 0x21（System Enclosure/Chassis）
├── SmbiosAdd: type 4  size 0x41（Processor Information）
├── SmbiosAdd: type 16 size 0x19（Physical Memory Array）
├── SmbiosAdd: type 17 size 0x35（Memory Device）
├── SmbiosAdd: type 19 size 0x21（Memory Array Mapped Address）
├── SmbiosAdd: type 32 size 0x0D（System Boot Information）
├── FirmwareVendor: "EDK II"（6 chars）
├── FirmwareVersionString: "edk2-stable202408-prebuilt.qemu.org"（35 chars）
├── FirmwareReleaseDateString: "08/13/2024"（10 chars）
└── SmbiosAdd: type 0  size 0x51（BIOS Information）

SMBIOS 入口点
├── 64 位入口：anchor "_SM3_"（SMBIOS 3.0）
├── 32 位入口：anchor "_SM_"（兼容）
├── 结构头（SMBIOS 3.0）：type u8, length u8, handle u16
└── Linux 消费：drivers/firmware/dmi_scan.c -> /sys/class/dmi/id/*
```

## 9. 块盘与文件系统数据结构

### 9.1 保护 MBR 与 GPT（block/partitions/efi.h + 实际镜像值）

```text
实际磁盘 lfs-riscv64-disk.img（4,365,221,888 B = 8,525,824 sectors × 512）
├── LBA0：legacy_mbr（512 字节）
│   ├── boot_code[440]
│   ├── unique_mbr_signature u32
│   ├── unknown u16
│   ├── partition_record[4]（gpt_mbr_record，每个 16 字节）
│   │   └── [0]：os_type=0xEE（EFI_PMBR_OSTYPE_EFI_GPT），starting_lba=1，
│   │             size_in_lba=8,525,823
│   └── signature u16 = 0xAA55
├── LBA1：gpt_header（92 字节，__packed）
│   ├── +0x00 signature u64 = 0x5452415020494645（"EFI PART"）
│   ├── +0x08 revision u32 = 0x00010000
│   ├── +0x0C header_size u32 = 92
│   ├── +0x10 header_crc32 u32 = 0x1D1FA18F
│   ├── +0x14 reserved1 u32 = 0
│   ├── +0x18 my_lba u64 = 1
│   ├── +0x20 alternate_lba u64 = 8,525,823
│   ├── +0x28 first_usable_lba u64 = 2048
│   ├── +0x30 last_usable_lba u64 = 8,525,790
│   ├── +0x38 disk_guid = 11111111-2222-3333-4444-555555555555
│   ├── +0x48 partition_entry_lba u64 = 2
│   ├── +0x50 num_partition_entries u32 = 128
│   ├── +0x54 sizeof_partition_entry u32 = 128
│   └── +0x58 partition_entry_array_crc32 u32 = 0xC3C4792E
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
└── 备份 GPT 在最后 LBA 8,525,823（alternate_lba）；最后 usable 8,525,790
```

### 9.2 FAT32 ESP 结构（Linux include/uapi/linux/msdos_fs.h + 实际 BPB 值）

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
├── +0x1C hidden u32 = 0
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
│   ├── free_clusters u32 = 121187
│   ├── next_cluster u32 = 7836
│   └── reserved2[4]；trailing signature = 0xAA550000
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
ESP 内容（实际 mdir）：
├── /EFI/BOOT/BOOTRISCV64.EFI（4,009,984 B）
└── 无独立 grub.cfg 文件（配置嵌入 BOOTRISCV64.EFI 的 memdisk）
```

### 9.3 ext4 根文件系统结构（fs/ext4/ext4.h + 实际镜像值）

```text
ext4 超级块 struct ext4_super_block（位于分区起始 +1024；1024 字节）
├── +0x000 s_inodes_count u32 = 262144
├── +0x004 s_blocks_count_lo u32 = 1048576
├── +0x008 s_r_blocks_count_lo u32 = 52428
├── +0x00C s_free_blocks_count_lo u32 = 789809
├── +0x010 s_free_inodes_count u32 = 251750
├── +0x014 s_first_data_block u32 = 0
├── +0x018 s_log_block_size u32 = 2（block = 1024 << 2 = 4096）
├── +0x01C s_log_cluster_size u32 = 2
├── +0x020 s_blocks_per_group u32 = 32768
├── +0x024 s_clusters_per_group u32 = 32768
├── +0x028 s_inodes_per_group u32 = 8192
├── +0x034 s_mnt_count u16, s_max_mnt_count u16
├── +0x038 s_magic u16 = 0xEF53
├── +0x03A s_state u16 = 1（clean）
├── +0x03C s_errors u16 = 1（continue）
├── +0x03E s_minor_rev_level u16 = 0
├── +0x04C s_rev_level u32 = 1（dynamic）
├── +0x054 s_first_ino u32 = 11
├── +0x058 s_inode_size u16 = 256
├── +0x05A s_block_group_nr u16 = 0
├── +0x05C s_feature_compat u32 = 0x103C
├── +0x060 s_feature_incompat u32 = 0x22C2
├── +0x064 s_feature_ro_compat u32 = 0x046B
├── +0x068 s_uuid[16] = 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10
├── +0x078 s_volume_name[16] = "riscv64-lfs"
├── +0x088 s_last_mounted[64]
├── +0x0FE s_desc_size u16 = 64（64bit 特性）
├── +0x150 s_blocks_count_hi u32 = 0
└── +0x15C s_mmp_block u64 ...
实际特性（dumpe2fs）：has_journal, ext_attr, resize_inode, dir_index,
  orphan_file, filetype, extent, 64bit, flex_bg, metadata_csum_seed,
  sparse_super, large_file, huge_file, dir_nlink, extra_isize, metadata_csum
实际：Block size=4096, Inode size=256, Blocks=1,048,576, Inodes=262,144,
  Reserved blocks=52,428, Free blocks=789,809, Free inodes=251,750,
  Journal size=64 MiB（16,384 blocks）, Orphan file inode=12,
  Checksum type=crc32c, Checksum seed=0xF209FCDF
（rootfs-disk.img 中 /boot/Image-7.1.8 inode=10376，size=27,460,608）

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
实际 inode 10376（/boot/Image-7.1.8）使用 extent 树：
  EXTENTS: (ETB0):230942, (0-2074):227301-229375,
  (2075-3039):229889-230853, (3072-3156):230854-230938, ...
  （文件大小 27,460,608 B，mode 0644，uid/gid 0）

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

## 10. Linux 启动时各设备编程/消费顺序（贯穿视图）

```text
阶段 0：QEMU 复位（M-mode）
├── CPU 从 MROM 0x1000 取 reset_vec
├── a0 = mhartid(0)，a1 = FDT(0x9FE00000)，a2 = fw_dynamic_info(0x1028)
└── jr 0x80000000 -> OpenSBI

阶段 1：OpenSBI（M-mode）
├── 解析 FDT（/cpus、/memory、/soc/plic、/soc/clint、/soc/serial、/soc/test 等）
├── 配置 PMP 区域（Domain0 Region00..07）
├── 配置 MIDELEG=0x1666 / MEDELEG=0xf4b509
├── 初始化 CLINT MSWI/MTIMER（10 MHz）、PLIC（M/S contexts）、UART、syscon
├── 读取 fw_dynamic_info64：next_addr=0x20000000，next_mode=S
└── mret -> S-mode EDK2（a0=0，a1=0x9FE00000）

阶段 2：EDK2 PEI（S-mode）
├── SecStartup(BootHartId=0, DeviceTreeAddress=0x9FE00000)
├── MemoryPeimInitialization：System RAM 0x80000000-0x9FFFFFFF
├── 保留 OpenSBI 区域：0x80000000/0x40000、0x80040000/0x20000
├── PlatformPeimInitialization：Build FDT HOB @0x9FE00000
└── 加载 DxeCore @0x8315A000（Entry 0x8315A240）

阶段 3：EDK2 DXE
├── FdtClientDxe 读取 FDT（设备节点、中断、PCI ranges）
├── CpuDxeRiscV64：mBootHartId=0；配置 SATP mode 10（Sv57）；
│   安装 RISCV_EFI_BOOT_PROTOCOL（CCD15FEC-...）
├── VirtioFdtDxe：扫描 8 个 virtio-mmio，均为 version=1/id=0（空槽）
├── PciHostBridgeDxe：ProcessPciHost（ECAM/PIO/MMIO32/MMIO64）
├── PciBusDxe：枚举 00:00.0 GPEX、00:01.0 virtio-blk、00:02.0 virtio-net；
│   分配 BAR（见 7.2）
├── QemuFwCfgAcpiPlatform：经 fw_cfg 读取 etc/acpi/tables + etc/table-loader，
│   安装 DSDT/FADT/MADT/RHCT/SPCR/MCFG（6 表）
├── SmbiosPlatformDxe：经 fw_cfg 读取 SMBIOS，添加 type 1/3/4/16/17/19/32/0
├── VirtioBlkDxe：初始化 virtio-blk-pci，LbaSize=512，NumBlocks=0x821800
├── 解析 GPT：p1 ESP（FAT32）、p2 ext4 root
└── BdsDxe：加载 \EFI\BOOT\BOOTRISCV64.EFI（GRUB）

阶段 4：GRUB standalone（S-mode EFI）
├── 内嵌 grub.cfg：search /boot/Image-7.1.8 -> root=hd0,gpt2
├── linux 命令：加载 PE32+ Image 到 0x98A08000，Entry 0x99651FDA
├── 传递命令行（LoadOptions）：
│   root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
└── boot -> StartImage -> efi_pe_entry

阶段 5：Linux EFI stub（S-mode）
├── efi_pe_entry：取 LoadedImageProtocol、命令行
├── handle_kernel_image：计算大小、efi_kaslr_relocate_kernel
├── check_platform_features：RISCV_EFI_BOOT_PROTOCOL 取 hartid=0
├── efi_boot_kernel：
│   ├── get_fdt()（EFI config table DEVICE_TREE_GUID）
│   ├── update_fdt() 写入 /chosen bootargs/UEFI 属性（本机无 kaslr-seed）
│   ├── ExitBootServices()
│   └── efi_enter_kernel：SATP=0；a0=0；a1=新 FDT；跳 _start_kernel

阶段 6：Linux head.S / setup_arch（S-mode）
├── _start_kernel：清 sie/sip、SCOUNTEREN=0x2、清 BSS、boot_cpu_hartid=0
├── setup_vm(FDT)：建立早期页表（Sv57）
├── relocate_enable_mmu：切换 satp 到内核页表
├── start_kernel -> setup_arch：
│   ├── parse_dtb()：早期扫描 FDT（memory/cmdline）
│   ├── sbi_init()：SBI v2.0；探测 TIME/IPI/RFENCE/SRST/DBCN
│   ├── efi_init()：EFI 内存图/配置表
│   ├── acpi_boot_table_init()：安装 ACPI（6 表）；FADT 6.6 HW_REDUCED
│   ├── acpi_init_rintc_map()：RINTC hart0 uid0 ext_intc_id=1
│   └── riscv_fill_hwcap()：RHCT ISA 字符串
├── time_init()：RHCT time_base_freq=10MHz；timer-riscv 使用 sstc
├── irqchip 初始化：
│   ├── riscv-intc（cpu-intc / RINTC）
│   ├── plic（RSCV0001 / PLIC 0xC000000）：context1 S-mode
│   └── 8250 UART（RSCV0003 / ns16550a）：0x10000000，IRQ 10
└── PCI：MCFG -> ECAM 0x30000000；枚举 virtio-blk/net；INTx 32..35

阶段 7：块设备与根文件系统
├── virtio-pci 驱动：映射 BAR4（modern common/notify/ISR/device cfg）
├── virtio-blk：capacity=0x821800，blk_size=512
├── vda：GPT 解析 -> vda1 ESP、vda2 ext4 root
├── ext4 挂载 /dev/vda2（UUID 5b1e7a3c...，label riscv64-lfs）
├── /etc/fstab：/dev/vda2 / ext4 defaults 0 0
├── 读取 /boot/Image-7.1.8（inode 10376，extent 树）
└── exec /sbin/init -> systemd

阶段 8：systemd 运行与关机
├── systemd 启动 serial-getty@ttyS0 -> 登录 root
├── 验证：/proc/cmdline、findmnt /dev/vda2 ext4、systemctl is-system-running=running
└── systemctl poweroff：
    ├── kernel_power_off -> SBI SRST type=0 shutdown
    ├── OpenSBI -> syscon-poweroff（FDT /poweroff value=0x5555）
    └── QEMU sifive_test FINISHER_PASS -> qemu exit=0
```

## 11. 关键源码位置索引

```text
QEMU（src/targets/linx64/qemu-linx/）
├── hw/riscv/virt.c
│   ├── virt_memmap[]（82）
│   ├── virt_flash_create1 / virt_flash_map（117/150）
│   ├── create_pcie_irq_map（178）
│   ├── create_fdt_socket_cpus / memory / aclint / clint / plic（232/303/355/319/442）
│   ├── create_fdt_virtio / pcie / reset / uart / rtc / flash / fw_cfg（844/872/918/959/984/1007/1022）
│   ├── gpex_pcie_init（1201）
│   ├── create_fw_cfg（1273）
│   ├── create_platform_bus（1367）
│   ├── virt_build_smbios（1392）
│   ├── virt_machine_done（1431）
│   ├── virt_machine_init（1529）
│   └── virt_machine_class_init / instance_init（1919/1750）
├── hw/riscv/virt-acpi-build.c
│   ├── riscv_acpi_madt_add_rintc（64）
│   ├── acpi_dsdt_add_cpus / plic / uart（118/144/167）
│   ├── spcr_setup（228）
│   ├── build_rhct（274）
│   ├── build_fadt_rev6（425）
│   ├── build_dsdt（441）
│   ├── build_madt（514）
│   ├── virt_acpi_build（862）
│   └── virt_acpi_setup（1003）
├── hw/riscv/boot.c
│   ├── riscv_plic_hart_config_string（47）
│   ├── riscv_default_firmware_name（86）
│   ├── riscv_compute_fdt_addr（312）
│   ├── riscv_load_fdt（370）
│   ├── riscv_rom_copy_firmware_info（380）
│   ├── riscv_setup_rom_reset_vec（432）
│   └── riscv_setup_firmware_boot（500）
├── include/hw/riscv/virt.h（memmap enum、IRQ、PLIC 常量）
├── include/hw/riscv/boot_opensbi.h（fw_dynamic_info64/32）
├── hw/intc/sifive_plic.{c,h}
├── hw/intc/riscv_aclint.{c,h}
├── hw/misc/sifive_test.{c,h}
├── hw/rtc/goldfish_rtc.c、include/hw/rtc/goldfish_rtc.h
├── hw/char/serial.c、serial-mm.c、include/hw/char/serial.h
├── hw/block/pflash_cfi01.c、include/hw/block/flash.h
├── hw/nvram/fw_cfg.c、include/hw/nvram/fw_cfg.h、include/standard-headers/linux/qemu_fw_cfg.h
├── hw/pci-host/gpex.{c,h}、gpex-acpi.c
├── hw/virtio/virtio-mmio.c、include/hw/virtio/virtio-mmio.h
├── hw/virtio/virtio-pci.c、hw/virtio/virtio-acpi.c
├── hw/acpi/aml-build.c、hw/acpi/pci.c、hw/acpi/utils.c
├── hw/smbios/smbios.c
├── target/riscv/cpu.h（CPUArchState）、cpu_cfg.h、cpu_bits.h、cpu.c、csr.c、pmu.c
└── include/standard-headers/linux/virtio_*.h、pci_regs.h

Linux 7.1.8（src/targets/riscv64/linux-7.1.8/）
├── arch/riscv/kernel/head.S（_start / _start_kernel / relocate_enable_mmu）
├── arch/riscv/kernel/efi-header.S（PE/COFF 头）
├── arch/riscv/kernel/setup.c（parse_dtb / setup_arch）
├── arch/riscv/kernel/sbi.c、sbi_ecall.c
├── arch/riscv/kernel/time.c（time_init）
├── arch/riscv/kernel/acpi.c（acpi_boot_table_init / acpi_init_rintc_map）
├── arch/riscv/kernel/cpufeature.c（riscv_fill_hwcap）
├── arch/riscv/include/asm/csr.h、sbi.h、image.h、pgtable.h、pgtable-64.h、pgtable-bits.h、irq.h
├── drivers/irqchip/irq-sifive-plic.c、irq-riscv-intc.c、irq-aclint-sswi.c
├── drivers/clocksource/timer-riscv.c
├── drivers/rtc/rtc-goldfish.c、include/clocksource/timer-goldfish.h
├── drivers/tty/serial/8250/8250_platform.c、8250_core.c
├── drivers/virtio/virtio_mmio.c、virtio_pci_modern.c、virtio_pci_legacy.c
├── drivers/block/virtio_blk.c、include/uapi/linux/virtio_blk.h
├── drivers/net/virtio_net.c、include/uapi/linux/virtio_net.h
├── drivers/firmware/efi/libstub/efi-stub-entry.c、efi-stub.c、fdt.c、riscv.c、riscv-stub.c、efistub.h
├── drivers/acpi/riscv/irq.c、rhct.c、init.c
├── drivers/acpi/spcr.c
├── include/acpi/actbl.h、actbl2.h、actbl3.h
├── include/linux/efi.h
├── include/uapi/linux/pci_regs.h、virtio_ring.h、virtio_config.h、virtio_ids.h、virtio_pci.h
├── fs/ext4/ext4.h、ext4_extents.h
└── block/partitions/efi.h

固件/引导/脚本
├── scripts/lfs/stages/chapter11-diskboot-uefi.sh（QEMU 命令、GRUB 配置、GPT 构建）
├── scripts/lfs/stages/chapter10-kernel.sh（Image 构建）
├── scripts/lfs/stages/chapter10-image.sh（ext4 根镜像）
├── scripts/lfs/target-riscv64-opensbi-probe.sh（OpenSBI 探针）
├── build/targets/riscv64/L4.done（L4 证据）
├── logs/targets/riscv64/lfs/chapter11-diskboot-boot.log（完整启动日志）
└── logs/targets/riscv64/opensbi-probe.log（OpenSBI 探针日志）
```
