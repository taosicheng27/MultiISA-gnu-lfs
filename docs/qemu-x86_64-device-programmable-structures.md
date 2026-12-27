<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU (LFS-x86_64) EDK2 OVMF + GRUB + ext4 根盘场景：相关设备可编程数据结构源码分析

> 版本：V1.1.0（2026-12-26）
> 场景：`qemu-system-x86_64 -machine q35` + EDK2 OVMF pflash（`fw-code.fd`/`fw-vars.fd`）+ GRUB standalone `x86_64-efi` + Linux 7.1.8 `bzImage-7.1.8` EFI stub + ext4 根盘（LFS 13.1-systemd）
> 主要源码：
> - QEMU（工作区树，`VERSION=10.2.50`）：`src/targets/linx64/qemu-linx/hw/i386/`、`hw/pci-host/`、`hw/isa/`、`hw/acpi/`、`hw/timer/`、`hw/intc/`、`hw/char/`、`hw/rtc/`、`hw/input/`、`hw/ide/`、`hw/i2c/`、`hw/display/`、`hw/virtio/`、`hw/nvram/`、`hw/smbios/`、`target/i386/`、`include/hw/`、`include/standard-headers/linux/`
> - Linux 7.1.8（x86_64 目标）：`src/targets/x86_64/linux-7.1.8/arch/x86/`、`drivers/firmware/efi/`、`drivers/acpi/`、`drivers/pci/`、`drivers/tty/serial/8250/`、`drivers/input/serio/`、`drivers/rtc/`、`drivers/ata/`、`drivers/i2c/busses/`、`drivers/virtio/`、`drivers/block/`、`drivers/net/`、`fs/ext4/`、`block/partitions/`、`include/acpi/`、`include/uapi/linux/`
> - 固件/引导：工作区 `vendor/firmware/edk2-x86_64-code.fd`（纯源码构建 EDK2 OVMF code）、`vendor/firmware/edk2-i386-vars.fd`（vars 模板）、`build/targets/x86_64/host/grub-efi/bin/grub-mkstandalone`（纯源码构建 GRUB 2.14，`x86_64-efi`）、`scripts/lfs/stages/chapter11-diskboot-uefi.sh`
>
> 证据来源：`build/targets/x86_64/L4.done`、`logs/targets/x86_64/lfs/chapter11-diskboot-boot.log`、`chapter11-diskboot-firmware.log`、实际 OVMF pflash（`fw-code.fd` 3,653,632 B；`fw-vars.fd` 540,672 B 清零）、实际 `lfs-x86_64-disk.img`（GPT/FAT32/ext4 原始字段）、实际 `bzImage-7.1.8`（PE/COFF + setup_header）、L4 客体内核探针（`/proc/cpuinfo`、`/proc/cmdline`、`/proc/interrupts`、`/proc/iomem`、`/proc/ioports`、`dmesg`、`/sys/firmware/acpi/tables/*`、`/sys/bus/pci/devices/*/config`、`/sys/class/dmi/id/*`、`/sys/kernel/boot_params/data`、`/sys/kernel/boot_params/setup_data/*`、`/sys/firmware/efi/*`）。
>
> 说明 1：L4 实际运行命令使用 `-machine q35`、不传 `-cpu`（默认 `qemu64`）、`-m 512M -smp 1`、`-display none -serial stdio`，**未传 `-vga none`**，因此 Q35 默认的 `std` VGA（1234:1111）仍存在于 PCI 00:01.0；实际 PCI 设备为 00:00.0 Q35 MCH、00:01.0 VGA std、00:02.0 virtio-blk-pci、00:03.0 virtio-net-pci、00:1f.0 ICH9 LPC、00:1f.2 ICH9 AHCI、00:1f.3 ICH9 SMBus，无 USB 设备。
> 说明 2：x86_64 没有设备树；Linux 通过 **ACPI** 枚举平台设备、通过 **MCFG/ECAM** 枚举 PCI、通过 **SMBIOS/DMI** 获取整机信息。实际 L4 的 ACPI 表为 RSDP、XSDT、FACP、DSDT、FACS、APIC(MADT)、HPET、MCFG、WAET、BGRT；无 SPCR、DMAR、SRAT。实际 OVMF 通过 `fw_cfg` 提供 `etc/acpi/*`、`etc/e820`、`etc/smbios/*` 等文件。
> 说明 3：实际 OVMF 为 `EFI v2.7 by EDK II`，DMI 报告 `SMBIOS 2.8 present`，固件平台位宽 64（`/sys/firmware/efi/fw_platform_size=64`）。`fw-vars.fd` 在 L4 启动前被清零为 540,672 字节全零，OVMF 启动后自行建立变量存储；因此 L4 不使用预置 `BootOrder`，而由 BdsDxe 自动生成 `Boot0001 "UEFI Misc Device"`（从 virtio-blk 的 GPT ESP 启动）。
> 说明 4：工作区 QEMU 源码树版本为 `10.2.50`，L4 宿主实际 `qemu-system-x86_64 --version` 为 `QEMU emulator version 10.0.13 (Debian 1:10.0.13+ds-0+deb13u1)`；Q35/ICH9 设备模型与本文分析一致，源码行号以工作区树为准，所有实际寄存器/表值以 L4 客体内核探针与原始磁盘/固件文件为准。

## 1. 场景、设备清单与地址/中断总览

### 1.1 启动命令与设备拓扑

```text
QEMU (LFS-x86_64) L4 启动命令（scripts/lfs/stages/chapter11-diskboot-uefi.sh: x86_64 分支）
└── qemu-system-x86_64（宿主 Debian QEMU 10.0.13；工作区源码树 10.2.50）
    ├── -machine q35（Q35 + ICH9, 2009；实际 DMI product_version = pc-q35-10.0）
    │   ├── 不传 -cpu -> 默认 qemu64（AuthenticAMD family 15 model 107 stepping 1）
    │   ├── pcmc->pci_root_uid = 0
    │   ├── default_display = "std" -> 未传 -vga none 时创建 QEMU std VGA
    │   ├── default_nic = "e1000e"（但命令行显式 -device virtio-net-pci，实际无 e1000e）
    │   ├── no_floppy = 1（不创建软盘控制器）
    │   ├── max_cpus = 4096；本场景 -smp 1 -> 1 vCPU
    │   └── default_machine_opts = "firmware=bios-256k.bin"（被 pflash 覆盖）
    ├── -m 512M -smp 1 -no-reboot
    │   ├── ram_size = 512 MiB = 0x2000_0000
    │   ├── lowmem = 0xb000_0000（因 512M < 0xb000_0000）
    │   └── below_4g_mem_size = 0x2000_0000，above_4g_mem_size = 0
    ├── -display none -serial stdio -monitor none
    │   └── 串口 chardev = serial_hd(0)，接到 ISA 8250 UART COM1（0x3F8）
    ├── -drive if=pflash,format=raw,readonly=on,file=fw-code.fd
    │   └── pflash0 = OVMF code（3,653,632 B = 0x37C000，只读）
    │       └── 映射到 0xFFC8_4000 .. 0xFFFF_FFFF（4 GiB 向下）
    ├── -drive if=pflash,format=raw,file=fw-vars.fd
    │   └── pflash1 = 清零 OVMF vars（540,672 B = 0x84000，可写）
    │       └── 映射到 0xFFC0_0000 .. 0xFFC8_3FFF（紧邻 pflash0 下方）
    ├── -drive if=none,id=vd0,file=lfs-x86_64-disk.img,format=raw,snapshot=on
    │   └── -device virtio-blk-pci,drive=vd0
    │       └── PCI 00:02.0，1AF4:1001（transitional，Linux 实际绑定 modern）
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    │   └── PCI 00:03.0，1AF4:1000（transitional，Linux 实际绑定 modern）
    └── 未传 -bios / -kernel / -append / -initrd
        └── QEMU 走“固件启动”路径：
            ├── CPU 复位 CS:IP = F000:FFF0 -> 线性地址 0xFFFF_FFF0（pflash0 最后 16 字节）
            ├── OVMF 从 pflash0 运行，枚举 PCI，读取 fw_cfg
            ├── BdsDxe 自动生成 Boot0001 "UEFI Misc Device"
            │   └── 日志：from PciRoot(0x0)/Pci(0x2,0x0)（即 virtio-blk 00:02.0）
            └── 从 GPT p1 FAT32 ESP 读取 /EFI/BOOT/BOOTX64.EFI
```

```text
Q35 机器实际实例化的设备（hw/i386/pc_q35.c: pc_q35_init）
├── CPU：1 × x86_64 qemu64（TCG；不传 -cpu；默认 CPU model version 1）
├── 内存：512 MiB（0x0000_0000 .. 0x1FFF_FFFF 的 RAM 减去低端/固件/ACPI 空洞）
├── 固件与配置
│   ├── pflash0：0xFFC8_4000 / 0x37C000（OVMF code，只读）
│   ├── pflash1：0xFFC0_0000 / 0x84000（OVMF vars，可写）
│   ├── ISA BIOS 别名：0xF0000 .. 0xFFFFF（复制 pflash0 最后 128 KiB）
│   ├── fw_cfg：I/O 0x510..0x51B（ctl 0x510/0x511，data 0x511，DMA 0x514）
│   └── Q35 MCH 配置空间：00:00.0（PCIEXBAR/ECAM、PAM、SMRAM、SMBASE）
├── 中断与定时器
│   ├── LAPIC：每 CPU 0xFEE0_0000 / 0x400（xAPIC；qemu64 无 x2APIC 标志）
│   ├── IOAPIC 0：0xFEC0_0000 / 0x400，24 pins，version 0x20，GSI 0..23
│   ├── 8259 PIC：PIC1 0x20/0x21，PIC2 0xA0/0xA1（PCAT_COMPAT；Linux 用 IOAPIC）
│   ├── 8254 PIT：0x40..0x43，1193182 Hz，通道 0 -> IRQ0 -> GSI2
│   ├── HPET：0xFED0_0000 / 0x400，3 个 timer，100 MHz，capability 0x00989680_8086A201
│   ├── ACPI PM Timer：ICH9 PMBASE 0x600 + 0x08 = 0x608，24-bit，3.579545 MHz
│   └── MC146818 RTC：0x70/0x71（保留 0x70..0x77），IRQ8
├── 低端 ISA/超级 I/O
│   ├── 8250/16550A UART COM1：0x3F8..0x3FF，IRQ4 -> ttyS0
│   ├── i8042 PS/2：0x60/0x64，IRQ1（KBD）/ IRQ12（AUX/MOU）
│   ├── 并口 LPT1：0x378..0x37F，IRQ7（DSDT/PNP0400 存在；L4 未加载 parport）
│   ├── 8237 DMA1/DMA2：0x0000..0x001F / 0x00C0..0x00DF
│   ├── 端口 0x80（POST）、0x92（port92/A20）、0xF0（FPU clear）
│   └── ICH9 LPC：00:1F.0（PMBASE 0x600、ACPI_CTRL 0x44、RCBA 0xFED1C000）
├── 存储与网络
│   ├── ICH9 AHCI：00:1F.2，BAR4 I/O 0x60C0..0x60DF，BAR5 MMIO 0x8104_0000..0x8104_0FFF
│   │   └── 6 ports；ata3 接 QEMU DVD-ROM -> /dev/sr0；Linux 使用 MSI IRQ26
│   ├── ICH9 SMBus：00:1F.3，BAR4 I/O 0x6080..0x60BF，IRQ16；i801_smbus；i2c-0
│   ├── virtio-blk-pci：00:02.0（1AF4:1001），BAR0 I/O 0x6000，BAR1 0x8104_2000，BAR4 64-bit 0xC0_0000_0000
│   └── virtio-net-pci：00:03.0（1AF4:1000），BAR0 I/O 0x60E0，BAR1 0x8104_1000，BAR4 64-bit 0xC0_0000_4000
├── 显示
│   └── QEMU std VGA：00:01.0（1234:1111），BAR0 VRAM 0x8000_0000/16 MiB，BAR2 MMIO 0x8104_3000/4 KiB
│       └── OVMF GOP 实际帧缓冲：1280×800×32，lfb_base=0x8000_0000，line_length=0x1400
├── 未实例化/未启用
│   ├── USB UHCI/EHCI（machine_usb=false；无 00:1D.x）
│   ├── 软盘控制器（no_floppy=1）
│   ├── e1000e（default_nic 未创建；实际只有显式 virtio-net-pci）
│   ├── TPM / SMM / IOMMU / NVDIMM / CXL / SGX（均未配置）
│   └── 第二个串口/并口之外的超级 I/O（COM2/COM3/COM4 仅有 serial8250 平台占位）
└── 块盘
    └── lfs-x86_64-disk.img：4,365,221,888 B = 8,525,824 × 512 B
        ├── p1 FAT32 ESP 64 MiB（LBA 2048..133119）
        └── p2 ext4 root 4 GiB（LBA 133120..8521727）
```

### 1.2 物理地址空间（QEMU q35 memmap / 实际 e820 / /proc/iomem）

```text
QEMU q35 物理地址空间（hw/i386/pc_q35.c + hw/pci-host/q35.c + hw/i386/pc_sysfw.c）
地址区间                                     大小/属性        来源/使用者
─────────────────────────────────────────────────────────────────────────────────────
0x0000_0000 .. 0x0009_FFFF                   640 KiB          System RAM（e820 type 1）
0x000A_0000 .. 0x000B_FFFF                   128 KiB          PCI Bus（VGA 显存/MMIO 窗口）
0x000C_0000 .. 0x000D_FFFF                   128 KiB          VGA ROM 影子（ROM BAR shadow）
0x000E_0000 .. 0x000F_FFFF                   128 KiB          ISA BIOS（pflash0 最后 128 KiB 拷贝）
0x0010_0000 .. 0x1FFF_FFFF                   511 MiB          System RAM（减去固件/ACPI 保留区）
0x2000_0000 .. 0xDFFF_FFFF                   3 GiB            PCI MMIO32 窗口（pci_hole 前半）
  ├── 0x2000_0000 .. 0x2003_FFFF             256 KiB          virtio-net option ROM（实际分配）
  └── 0x8000_0000 .. 0x80FF_FFFF             16 MiB           VGA BAR0 VRAM（实际分配）
0xE000_0000 .. 0xEFFF_FFFF                   256 MiB          PCIe ECAM（MCFG；MCH PCIEXBAR=0xE000_0001）
0xF000_0000 .. 0xFEBF_FFFF                   0xEC00000        PCI MMIO32 窗口（pci_hole 后半）
0xFEC0_0000 .. 0xFEC0_03FF                   1 KiB            IOAPIC 0
0xFED0_0000 .. 0xFED0_03FF                   1 KiB            HPET 0
0xFED1_C000 .. 0xFED1_FFFF                   16 KiB           ICH9 RCBA（chip_config，RCBA=0xFED1C001）
0xFEE0_0000 .. 0xFEE0_03FF                   1 KiB            LAPIC（每 CPU）
0xFFC0_0000 .. 0xFFC8_3FFF                   0x84000          pflash1（OVMF vars，可写）
0xFFC8_4000 .. 0xFFFF_FFFF                   0x37C000         pflash0（OVMF code，只读；复位向量在末尾）
0xFD00_0000_00 .. 0xFFFF_FFFF_FF             12 GiB           e820 device reserved（高端保留）
0xC0_0000_0000 .. 0xC7_FFFF_FFFF         32 GiB           PCI MMIO64 窗口（Q35 pci_hole64_size=1<<35）
  ├── 0xC0_0000_0000 .. 0xC0_0000_3FFF   16 KiB           virtio-blk BAR4（modern）
  └── 0xC0_0000_4000 .. 0xC0_0000_7FFF   16 KiB           virtio-net BAR4（modern）
```

```text
实际 BIOS-provided e820（L4 dmesg，21 条；同时见 /sys/kernel/boot_params/data）
#   起始            结束            大小          类型
0   0x0000_0000     0x0009_FFFF     0xA0000       System RAM
1   0x0010_0000     0x007F_FFFF     0x700000      System RAM
2   0x0080_0000     0x0080_7FFF     0x8000        ACPI NVS
3   0x0080_8000     0x0080_AFFF     0x3000        System RAM
4   0x0080_B000     0x0080_BFFF     0x1000        ACPI NVS
5   0x0080_C000     0x0081_0FFF     0x5000        System RAM
6   0x0081_1000     0x008F_FFFF     0xEF000       ACPI NVS
7   0x0090_0000     0x1EA4_1FFF     0x1E142000    System RAM
8   0x1EA4_2000     0x1EB0_2FFF     0xC1000       device reserved
9   0x1EB0_3000     0x1F4E_CFFF     0x9EA000      System RAM
10  0x1F4E_D000     0x1F76_CFFF     0x280000      device reserved
11  0x1F76_D000     0x1F77_EFFF     0x12000       ACPI data
12  0x1F77_F000     0x1F7F_EFFF     0x80000       ACPI NVS
13  0x1F7F_F000     0x1FEA_FFFF     0x6B1000      System RAM
14  0x1FEB_0000     0x1FEB_3FFF     0x4000        device reserved
15  0x1FEB_4000     0x1FEB_5FFF     0x2000        ACPI NVS
16  0x1FEB_6000     0x1FEF_3FFF     0x3E000       System RAM
17  0x1FEF_4000     0x1FF7_7FFF     0x84000       device reserved
18  0x1FF7_8000     0x1FFF_FFFF     0x88000       ACPI NVS
19  0xE000_0000     0xEFFF_FFFF     0x10000000    device reserved（PCIe ECAM）
20  0xFD00_0000_00  0xFFFF_FFFF_FF  0x300000000   device reserved（高端 PCIe 保留）

e820 空洞（不在 e820 表中，Linux 视为 PCI/不可用）
├── 0x000A_0000 .. 0x000F_FFFF：VGA/BIOS ROM 区（Linux 在 setup_arch 中移除）
├── 0x2000_0000 .. 0xDFFF_FFFF：PCI MMIO32 窗口
├── 0xF000_0000 .. 0xFCFF_FFFF_FF：PCI/固件空洞
└── 说明：dmesg 打印 21 条有效 e820，另有 3 行 "[gap ...]" 仅用于显示空洞。
```

```text
实际 /proc/iomem（L4 内核运行时；仅列关键项）
00000000-00000fff : Reserved
00001000-0009ffff : System RAM
000a0000-000bffff : PCI Bus 0000:00
000f0000-000fffff : System ROM
00100000-007fffff : System RAM
00800000-00807fff : ACPI Non-volatile Storage
00808000-0080afff : System RAM
0080b000-0080bfff : ACPI Non-volatile Storage
0080c000-00810fff : System RAM
00811000-008fffff : ACPI Non-volatile Storage
00900000-1dd4dfff : System RAM
  09800000-0abb6adf : Kernel code        ← KASLR 解压后内核物理基址 0x0980_0000
  0ac00000-0b433fff : Kernel rodata
  0b600000-0b8fbb7f : Kernel data
  0c228000-0c2c1fff : Kernel bss
1dd4e000-1dd56fff : Reserved
1dd57000-1ea41fff : System RAM
1ea42000-1eb02fff : Reserved
1eb03000-1f4ecfff : System RAM
1f4ed000-1f76cfff : Reserved
1f76d000-1f77efff : ACPI Tables
1f77f000-1f7fefff : ACPI Non-volatile Storage
1f7ff000-1feaffff : System RAM
1feb0000-1feb3fff : Reserved
1feb4000-1feb5fff : ACPI Non-volatile Storage
1feb6000-1fef3fff : System RAM
1fef4000-1ff77fff : Reserved
1ff78000-1fffffff : ACPI Non-volatile Storage
20000000-dfffffff : PCI Bus 0000:00
  20000000-2003ffff : 0000:00:03.0（virtio-net option ROM）
  80000000-80ffffff : 0000:00:01.0（VGA BAR0）
  81040000-81040fff : 0000:00:1f.2（AHCI BAR5）
    81040000-81040fff : ahci
  81041000-81041fff : 0000:00:03.0（virtio-net BAR1）
  81042000-81042fff : 0000:00:02.0（virtio-blk BAR1）
  81043000-81043fff : 0000:00:01.0（VGA BAR2）
e0000000-efffffff : PCI ECAM 0000 [bus 00-ff]
  e0000000-efffffff : Reserved
    e0000000-efffffff : PNP0C01:00
f0000000-febfffff : PCI Bus 0000:00
fec00000-fec003ff : IOAPIC 0
fed00000-fed003ff : HPET 0
  fed00000-fed003ff : PNP0103:00
c000000000-c7ffffffff : PCI Bus 0000:00
  c000000000-c000003fff : 0000:00:02.0
    c000000000-c000003fff : virtio-pci-modern
  c000004000-c000007fff : 0000:00:03.0
    c000004000-c000007fff : virtio-pci-modern
fd00000000-ffffffffff : Reserved
```

```text
实际 ACPI 表在内存中的位置（dmesg + /sys/firmware/acpi/tables）
RSDP        0x1F77_E014  0x024  rev 2  "RSD PTR " / "BOCHS "
XSDT        0x1F77_D0E8  0x054  rev 1  6 个表项
FACP        0x1F77_9000  0x0F4  rev 3
DSDT        0x1F77_A000  0x211A rev 1
FACS        0x1F7D_D000  0x040  （全零）
APIC(MADT)  0x1F77_8000  0x078  rev 3
HPET        0x1F77_7000  0x038  rev 1
MCFG        0x1F77_6000  0x03C  rev 1
WAET        0x1F77_5000  0x028  rev 1
BGRT        0x1F77_4000  0x038  rev 1
```

### 1.3 I/O 端口空间（实际 /proc/ioports + QEMU 设备端口）

```text
实际 /proc/ioports（L4 内核运行时）
0000-0cf7 : PCI Bus 0000:00
  0000-001f : dma1
  0020-0021 : pic1
  0040-0043 : timer0
  0050-0053 : timer1
  0060-0060 : keyboard
  0064-0064 : keyboard
  0070-0077 : PNP0B00:00
    0070-0077 : rtc0
  0080-008f : dma page reg
  00a0-00a1 : pic2
  00c0-00df : dma2
  00f0-00ff : fpu
  03f8-03ff : serial
  0510-051b : QEMU0002:00（fw_cfg）
  0600-067f : 0000:00:1f.0（ICH9 LPC PMBASE）
    0600-0603 : ACPI PM1a_EVT_BLK
    0604-0605 : ACPI PM1a_CNT_BLK
    0608-060b : ACPI PM_TMR
    0620-062f : ACPI GPE0_BLK
0cf8-0cff : PCI conf1
0d00-ffff : PCI Bus 0000:00
  6000-607f : 0000:00:02.0（virtio-blk BAR0 legacy I/O）
  6080-60bf : 0000:00:1f.3
    6080-60bf : i801_smbus
  60c0-60df : 0000:00:1f.2
    60c0-60df : ahci
  60e0-60ff : 0000:00:03.0（virtio-net BAR0 legacy I/O）

QEMU/ACPI 定义但未出现在 /proc/ioports 的端口（未申请 region 或未加载驱动）
├── 0x0000..0x0CF7 整体被 PCI Bus 0000:00 窗口覆盖（其中子区域见上）
├── 0x0378..0x037F：并口 LPT1（DSDT LPT1/_CRS 与 PNP0400；L4 未加载 parport_pc）
├── 0x03B0..0x03DF：VGA 传统 I/O（0x3B0..0x3BF/0x3C0..0x3DF；VGA 设备存在，未绑定 fbdev）
├── 0x01CE/0x01CF：Bochs VBE 索引/数据端口（VGA 设备扩展）
├── 0x00B2：ACPI SMI_CMD（FADT smi_command=0xB2；ACPI_ENABLE=2，ACPI_DISABLE=3）
├── 0x00CF9：ICH9 RST_CNT（写 bit2=1 触发系统复位）
├── 0x0060/0x0064：i8042 数据/命令（已列）
├── 0x0070/0x0071：RTC 索引/数据（QEMU 仅响应前两个端口，ACPI 保留 8 个端口）
└── 0x0000..0xFFFF 中 0x0D00..0xFFFF 为 PCI I/O 窗口（桥窗口）
```

```text
关键 I/O 端口设备模型（QEMU）
├── 0x0000..0x001F DMA1（i8257，8-bit，通道 0..3）
├── 0x0020..0x0021 PIC1（i8259 主片）
├── 0x0040..0x0043 PIT（i8254，通道 0..2 + 控制字）
├── 0x0050..0x0053 timer1（QEMU 兼容占位）
├── 0x0060/0x0064 i8042（PS/2 数据/状态与命令）
├── 0x0070..0x0077 MC146818 RTC（索引/数据/NVRAM；QEMU 响应 0x70/0x71）
├── 0x0080..0x008F DMA page registers
├── 0x00A0..0x00A1 PIC2（i8259 从片）
├── 0x00C0..0x00DF DMA2（i8257，16-bit，通道 4..7）
├── 0x00F0..0x00FF FPU（x87 错误/clear）
├── 0x01CE/0x01CF Bochs VBE（VBE_DISPI_INDEX/DATA）
├── 0x03B0..0x03DF VGA（CRTC/序列/图形/属性/DAC/输入状态）
├── 0x03F8..0x03FF 8250 UART COM1（8 个寄存器）
├── 0x0510..0x051B fw_cfg（ctl 0x510/0x511，data 0x511，DMA 0x514..0x51B）
├── 0x0600..0x067F ICH9 PMBASE（PM1_STS/EN/CNT/TMR、GPE0、SMI、TCO）
├── 0x0CF8..0x0CFF PCI config mechanism #1（CONFIG_ADDRESS/CONFIG_DATA）
└── 0x0CF9 ICH9 RST_CNT（reset control）
```

### 1.4 中断路由矩阵（LAPIC + IOAPIC + 8259 + HPET + PCI MSI/MSI-X）

```text
x86 中断硬件拓扑（Q35 + ICH9）
├── LAPIC（每 CPU）：MMIO 0xFEE0_0000 / 0x400；APIC ID 0（BSP）
│   ├── LVT Timer：Linux 使用 TSC/APIC timer（LOC 计数）
│   ├── LVT LINT0/LINT1：MADT LAPIC_NMI (acpi_id=0xFF, lint=1)
│   └── APICBASE：0xFEE0_0000 | BSP | ENABLE（MSR 0x1B）
├── IOAPIC 0：MMIO 0xFEC0_0000 / 0x400，24 pins（GSI 0..23）
│   ├── IOREGSEL 0x00，IOWIN 0x10
│   ├── REG_ID 0x00 -> 0；REG_VER 0x01 -> 0x0020_0000（version 0x20, 24 entries）
│   ├── REG_ARB 0x02；REG_REDTBL 0x10..0x3F（24 项，每项 2×32-bit）
│   └── 实际 dmesg：IOAPIC[0]: apic_id 0, version 32, address 0xfec00000, GSI 0-23
├── 8259 PIC（PCAT_COMPAT，MADT flags=0x0001）
│   ├── PIC1 0x20/0x21：IRQ0..7；PIC2 0xA0/0xA1：IRQ8..15
│   └── Linux 实际使用 IOAPIC 路由（"ACPI: Using IOAPIC for interrupt routing"）
├── MADT 中断源覆盖（INT_SRC_OVR，type=2）
│   ├── bus_irq 0  -> GSI 2  flags 0x0000（edge, active high）← PIT timer
│   ├── bus_irq 5  -> GSI 5  flags 0x000D（level, active high）
│   ├── bus_irq 9  -> GSI 9  flags 0x000D（level, active high）← ACPI SCI
│   ├── bus_irq 10 -> GSI 10 flags 0x000D（level, active high）
│   └── bus_irq 11 -> GSI 11 flags 0x000D（level, active high）
├── ACPI SCI
│   ├── FADT sci_interrupt = 9
│   ├── ICH9 LPC ACPI_CTRL (0x44) = 0x80：ACPI_EN=1，SCI_IRQ_SEL=0 -> IRQ9
│   └── Linux IRQ 9：IO-APIC 9-fasteoi acpi
├── HPET
│   ├── MMIO 0xFED0_0000，capability 0x00989680_8086A201
│   ├── 3 timers；timer0/1/2；legacy replacement route 支持
│   └── 实际 dmesg：hpet0: at MMIO 0xfed00000, IRQs 2, 8, 0；3 comparators, 64-bit 100.000000 MHz
├── PCI INTx（ACPI _PRT / ICH9 PIRQ）
│   ├── ICH9 LPC PIRQ A/B/E/F = 0x8A -> IRQ10；C/D/G/H = 0x8B -> IRQ11
│   ├── ACPI LNKA..LNKH 配置：LNKA/B/E/F=10，LNKC/D/G/H=11
│   ├── ACPI GSIA..GSIH：GSI 16..23
│   └── L4 实际 PCI 设备均使用 MSI/MSI-X（未走 INTx），sysfs irq 仅显示 line：
│       ├── 00:02.0 virtio-blk：line 11, pin 1 -> GSIG 22（未使用）
│       ├── 00:03.0 virtio-net：line 11, pin 1 -> GSIH 23（未使用）
│       ├── 00:1f.2 AHCI：line 10, pin 1 -> GSIA 16（实际改用 MSI 26）
│       └── 00:1f.3 SMBus：line 10, pin 1 -> GSIA 16（实际 IRQ16）
└── MSI/MSI-X（实际 Linux 分配）
    ├── virtio-blk 00:02.0：MSI-X 2 vectors -> IRQ 24（config）、IRQ 25（req.0）
    ├── AHCI 00:1f.2：MSI 1 vector -> IRQ 26
    └── virtio-net 00:03.0：MSI-X 4 vectors -> IRQ 27（config）、28（input.0）、29（output.0）、30（未用）
```

```text
实际 /proc/interrupts（L4，CPU0）
  0:        760  IO-APIC   2-edge      timer
  1:          9  IO-APIC   1-edge      i8042
  4:       3049  IO-APIC   4-edge      ttyS0
  8:          0  IO-APIC   8-edge      rtc0
  9:          0  IO-APIC   9-fasteoi   acpi
 12:        125  IO-APIC  12-edge      i8042
 16:          0  IO-APIC  16-fasteoi   i801_smbus
 24:          0  PCI-MSIX-0000:00:02.0   0-edge  virtio0-config
 25:        922  PCI-MSIX-0000:00:02.0   1-edge  virtio0-req.0
 26:         56  PCI-MSI-0000:00:1f.2    0-edge  ahci[0000:00:1f.2]
 27:          0  PCI-MSIX-0000:00:03.0   0-edge  virtio1-config
 28:          1  PCI-MSIX-0000:00:03.0   1-edge  virtio1-input.0
 29:         17  PCI-MSIX-0000:00:03.0   2-edge  virtio1-output.0
NMI/LOC/SPU/PMI/IWI/RTR/RES/CAL/TLB/TRM/THR/DFR/MCE/MCP/ERR/MIS（LOC=57179，IWI=45）
```

### 1.5 启动链各阶段涉及的设备与数据结构

```text
阶段                     特权级/环境   关键设备/寄存器/表                     主要数据结构
────────────────────────────────────────────────────────────────────────────────────────────
QEMU reset               实模式        pflash0 @0xFFFF_FFF0、Q35 MCH          x86 reset state / FV
OVMF PEI/DXE             UEFI 64-bit   pflash0/1、fw_cfg 0x510、MCH/ICH9      FV、fw_cfg、PCI config
  ├── PCI 枚举           UEFI 64-bit   ECAM 0xE000_0000（MCH 0x60）、BAR      PCI config/BAR/MSI-X
  ├── ACPI/SMBIOS 构建   UEFI 64-bit   fw_cfg、ICH9 LPC PM、HPET、VGA         ACPI RSDP/XSDT/FACP/DSDT/APIC/HPET/MCFG/WAET/BGRT
  └── BdsDxe             UEFI 64-bit   GPT p1 FAT32 ESP、virtio-blk 00:02.0   GPT/FAT32/PE32+
GRUB standalone          UEFI 64-bit   p2 ext4、/boot/bzImage-7.1.8           GRUB 内嵌 grub.cfg/PE32+
  └── linux 命令         UEFI 64-bit   LoadImage/StartImage bzImage            PE/COFF + setup_header
Linux EFI stub           UEFI 64-bit   EFI System Table、GOP、PCI I/O、memmap  boot_params/e820/EFI memmap
  ├── efi_pe_entry       UEFI 64-bit   PE entry 0xED099E、LoadOptions          efi_allocate_bootparams
  ├── efi_decompress     UEFI 64-bit   KASLR 随机物理地址、decompress_kernel   bzImage payload
  ├── exit_boot          UEFI 64-bit   ExitBootServices、GetMemoryMap          efi_info/e820_table/setup_data
  └── enter_kernel       long mode    RSI=boot_params、jmp 解压内核入口        x86_64_start_kernel
Linux kernel             long mode     CPUID/MSR/MTRR/PAT、LAPIC/IOAPIC/HPET   CPUX86State / IDT / 页表
  ├── setup_arch         long mode     e820、ACPI、MCFG/ECAM、HPET、APIC        boot_params/e820/ACPI
  ├── PCI/ACPI           long mode     MCFG ECAM、_CRS、_PRT、MSI/MSI-X         pci_dev/irq_domain
  ├── 8250/i8042/RTC     long mode     0x3F8 IRQ4、0x60/0x64 IRQ1/12、0x70 IRQ8 ttyS0/serio/rtc0
  ├── AHCI/SMBus         long mode     BAR5/BAR4、MSI 26、i801 IRQ16            ahci/i2c-i801
  ├── virtio-blk/net     long mode     BAR4 modern、MSI-X 24/25、27/28/29       virtio-pci/virtqueue
  └── ext4 root          long mode     /dev/vda2（virtio-blk）                  ext4 superblock/inode
systemd (PID 1)          long mode     ttyS0、ext4、virtio-net                 systemd units
poweroff                 long mode     ACPI S5（PM1a_CNT 0x604，SLP_TYP=0）     ACPI PM1_CNT
```

### 1.6 与 aarch64/riscv64/loongarch64 场景的主要差异

```text
维度                 x86_64 (Q35)                         aarch64/riscv64/loongarch64 (virt)
────────────────────────────────────────────────────────────────────────────────────────────
固件                 OVMF pflash0/1（4 MiB 窗口）          AAVMF/EDK2 pflash（64 MiB 等）
设备枚举             ACPI（无设备树）                      ACPI（早期仍消费 FDT 或 EFI stub 参数）
PCI 主机桥           Q35 MCH + ICH9（ECAM @0xE000_0000）   GPEX（ECAM highmem）
中断控制器           LAPIC + IOAPIC + 8259 + HPET         GICv2/GICv3 + arch timer + GICv2m
定时器               PIT 8254 + HPET + ACPI PM Timer      ARM arch timer / SBI timer / ACPI GTDT
串口                 8250/16550A @0x3F8 IRQ4              PL011 @0x9000000 SPI1 / 16550 / UART
RTC                  MC146818 CMOS @0x70 IRQ8             PL031（L4 未绑定，用 rtc-efi）
电源管理             ACPI PM1a_CNT（S5，SLP_TYP=0）       PSCI SYSTEM_OFF / ACPI GED
引导镜像             bzImage（PE32+ + setup_header）      Image/PE32+（arm64/riscv/loongarch）
内核入口             efi_pe_entry -> boot_params -> long  EFI stub -> Image entry / startup_arch
根盘                 同一套 GPT+FAT32+ext4（布局一致）    同一套 GPT+FAT32+ext4（布局一致）
```

## 2. CPU（x86_64 `qemu64`）可编程状态

### 2.1 实际 CPU 型号、CPUID 与特征

```text
L4 /proc/cpuinfo（实际）
processor        : 0
vendor_id        : AuthenticAMD
cpu family       : 15
model            : 107（0x6B）
model name       : QEMU Virtual CPU version 2.5+
stepping         : 1
microcode        : 0x1000065
cpu MHz          : 2611.201
cache size       : 512 KB
physical id      : 0
siblings         : 1
core id          : 0
cpu cores        : 1
apicid           : 0
initial apicid   : 0
fpu              : yes
fpu_exception    : yes
cpuid level      : 13（0x0D）
wp               : yes
flags            : fpu de pse tsc msr pae mce cx8 apic sep mtrr pge mca
                   cmov pat pse36 clflush mmx fxsr sse sse2 syscall nx lm
                   rep_good nopl xtopology cpuid extd_apicid pni cx16
                   hypervisor lahf_lm svm 3dnowprefetch vmmcall
bugs             : fxsave_leak sysret_ss_attrs null_seg swapgs_fence
                   amd_e400 spectre_v1 spectre_v2 spectre_v2_user
bogomips         : 5222.40
TLB size         : 1024 4K pages
clflush size     : 64
cache_alignment  : 64
address sizes    : 40 bits physical, 48 bits virtual
power management : （空）

QEMU 源码定义（target/i386/cpu.c: builtin_x86_defs["qemu64"]，约 3446 行）
├── .level        = 0x0D（CPUID 最大基本叶）
├── .vendor       = CPUID_VENDOR_AMD（"AuthenticAMD"）
├── .family       = 15（0xF）
├── .model        = 107（0x6B）
├── .stepping     = 1
├── .features[FEAT_1_EDX] =
│   ├── PPRO_FEATURES：FP87/DE/PSE/TSC/MSR/MCE/CX8/PGE/CMOV/PAT/FXSR/MMX/SSE/SSE2/PAE/SEP/APIC
│   ├── 额外：CPUID_MTRR、CPUID_CLFLUSH、CPUID_MCA、CPUID_PSE36
│   └── 实际 /proc/cpuinfo 的 fpu..pse36 即此集合
├── .features[FEAT_1_ECX] = CPUID_EXT_SSE3 | CPUID_EXT_CX16
├── .features[FEAT_8000_0001_EDX] = CPUID_EXT2_LM | CPUID_EXT2_SYSCALL | CPUID_EXT2_NX
├── .features[FEAT_8000_0001_ECX] = CPUID_EXT3_LAHF_LM | CPUID_EXT3_SVM
├── .xlevel       = 0x8000_000A（扩展叶上限）
├── .model_id     = "QEMU Virtual CPU version " QEMU_HW_VERSION
│   └── QEMU_HW_VERSION = "2.5+"（include/qemu/hw-version.h:18）
└── 未暴露：SMEP/SMAP/PCID/AVX/AVX2/XSAVE/X2APIC/FSGSBASE/RDTSCP 等

CPUID 叶使用（Linux 启动与运行）
├── 0x0000_0000：vendor "AuthenticAMD"
├── 0x0000_0001：family/model/stepping、EDX/ECX 基础特征
├── 0x0000_0007：结构化扩展特征（qemu64 无 AVX2 等，返回受限）
├── 0x0000_000D：XSAVE 区域（qemu64 未置 XSAVE，实际仅 FXSAVE）
├── 0x8000_0000：最大扩展叶 0x8000_000A
├── 0x8000_0001：LM/SYSCALL/NX/LAHF_LM/SVM
├── 0x8000_0008：物理/虚拟地址宽度（40/48）
└── 0x8000_000A：SVM 特性（QEMU 返回基础 SVM 能力）
```

### 2.2 复位状态、实模式到长模式

```text
QEMU x86_cpu_reset_hold（target/i386/cpu.c:9076）实际复位值
├── CR0 = 0x6000_0010（ET | CD | NW；PE=0，PG=0）
├── CR4 = 0（含 OSFXSR=0、OSXSAVE=0、PAE=0、PGE=0、SMEP/SMAP=0）
├── EFER = 0（LME=0、LMA=0、NXE=0、SCE=0、SVME=0）
├── CS：selector=0xF000，base=0xFFFF_0000，limit=0xFFFF
├── DS/ES/SS/FS/GS：selector=0，base=0，limit=0xFFFF
├── EIP = 0x0000_FFF0
├── EDX = cpuid_version（family/model/stepping 编码）
├── EFLAGS = 0x0000_0002（保留位 1；IF=0）
├── GDTR.limit = 0xFFFF；IDTR.limit = 0xFFFF；LDTR/TR.limit = 0xFFFF
├── SMBASE = 0x0003_0000
├── A20 mask = ~0x0（A20 打开）
├── PAT = 0x0007_0406_0007_0406
├── FPU：fptags 全 1（空），FPU control word = 0x037F
├── MXCSR = 0x1F80；XSTATE_BV = 0（INIT 状态）
└── 首指令：线性地址 0xFFFF_FFF0 -> pflash0 最后 16 字节
    └── 实际 fw-code.fd 末尾 16 字节：0f 20 c0 a8 01 74 05 e9 2c ff ff ff e9 11 ff 90
        （mov %cr0,%eax; test $1,%al; jz ...; jmp ...；OVMF reset vector）

启动模式切换（x86 启动协议）
├── 实模式：OVMF SEC/PEI 早期，CS.base=0xFFFF_0000，访问 4 GiB 顶端
├── 保护模式：OVMF 设置 GDT/CR0.PE，进入 32-bit/64-bit DXE
├── 长模式：OVMF 设置 CR4.PAE=1、EFER.LME=1、CR0.PG=1、EFER.LMA=1
├── Linux EFI stub：在 UEFI 64-bit 长模式下运行，使用 UEFI 页表
├── enter_kernel：跳转到解压内核入口，仍为长模式；内核早期页表接管
└── Linux 内核：CR3 -> init_top_pgt，开启 NX（EFER.NXE）、PAT、MTRR
```

### 2.3 关键 MSR（实际使用/配置）

```text
MSR 编号            名称                    作用/实际值（Linux 7.1.8 x86_64）
─────────────────────────────────────────────────────────────────────────────────────
0x0000_0010         IA32_TIME_STAMP_COUNTER TSC；实际 2611.201 MHz（dmesg）
0x0000_001B         IA32_APIC_BASE          0xFEE0_0000 | BSP(bit8) | ENABLE(bit11)
0x0000_006E0        IA32_TSC_DEADLINE       qemu64 未暴露 TSC_DEADLINE；Linux 使用 LAPIC timer（LVT Timer）
0x0000_00FE         MTRRcap                 实际 dmesg：8 variable MTRRs，2 fixed ranges（MTRR map: 2 fixed + 2 variable）
0x0000_0200+2*i     MTRRphysBase(i)         物理基址/类型（WB=6）；i=0..7
0x0000_0201+2*i     MTRRphysMask(i)         掩码/有效位（bit11）
0x0000_0250..0x026F MTRRfix*               固定范围 64K/16K/4K MTRR
0x0000_0277         IA32_PAT                Linux 配置 [0..7] = WB WC UC- UC WB WP UC- WT
0x0000_02FF         MTRRdefType             默认类型 WB + MTRR 使能（bit11）
0xC000_0080         IA32_EFER               SCE(0)=1、LME(8)=1、LMA(10)=1、NXE(11)=1（SVME 仅 nested SVM 场景）
0xC000_0081         IA32_STAR               syscall/sysret 段选择子
0xC000_0082         IA32_LSTAR              64-bit syscall 入口
0xC000_0083         IA32_CSTAR              compat syscall 入口
0xC000_0084         IA32_FMASK              syscall 标志掩码
0xC000_0100         IA32_FS_BASE            用户 FS 基址
0xC000_0101         IA32_GS_BASE            内核 GS 基址（per-cpu）
0xC000_0102         IA32_KERNEL_GS_BASE     用户态保存的内核 GS
0x0000_0174/175/176 IA32_SYSENTER_CS/ESP/EIP 32-bit sysenter（兼容路径）
0x0000_01A0         IA32_MISC_ENABLE        由 QEMU 默认
0x0000_017A         IA32_MCG_CAP / MCE       qemu64 支持 MCA；Linux 初始化 MCE

实际 MTRR/PAT 日志
├── "MTRR map: 4 entries (2 fixed + 2 variable; max 18), built from 8 variable MTRRs"
├── "x86/PAT: Configuration [0-7]: WB WC UC- UC WB WP UC- WT"
└── "NX (Execute Disable) protection: active"
```

```text
MSR 编程时机（Linux）
├── head64/early：设置 EFER.NXE、CR4.PAE/PGE/OSFXSR 等
├── setup_arch：mtrr_bp_init / pat_init / cache_bp_init
│   ├── mtrr_trim_uncached_memory(max_pfn)（清理未缓存 RAM）
│   ├── pat_init：写 IA32_PAT
│   └── 读取 MTRRcap/MTRRdefType/变量 MTRR
├── smp：每个 CPU 同步 MTRR/PAT
└── 运行期：syscall 使用 STAR/LSTAR/FMASK/FS_BASE/GS_BASE/KERNEL_GS_BASE
```

### 2.4 异常、中断向量、描述符表与页表

```text
x86_64 异常/中断向量（Linux arch/x86/include/asm/traps.h / idt.c）
├── 0x00 #DE 除零；0x01 #DB 调试；0x02 NMI；0x03 #BP 断点
├── 0x04 #OF 溢出；0x05 #BR 边界；0x06 #UD 无效指令；0x07 #NM 设备不可用
├── 0x08 #DF 双重故障；0x0A #TS 无效 TSS；0x0B #NP 段不存在；0x0C #SS 栈段
├── 0x0D #GP 通用保护；0x0E #PF 页故障；0x10 #MF x87 FPU；0x11 #AC 对齐检查
├── 0x12 #MC 机器检查；0x13 #XM SIMD FPU；0x14 #VE 虚拟化异常（TDX）
├── 0x20..0x2F：外部 IRQ 向量（IRQ0..15 映射）
├── 0x30：APIC timer 向量（实际 dmesg "..TIMER: vector=0x30 apic1=0 pin1=2"）
├── 0x80：int 0x80 系统调用（32-bit 兼容）
├── 0xF0..0xFF：Linux 本地 APIC/IPI 向量（RESCHEDULE/CALL_FUNCTION/IRQ_WORK 等）
└── 0x100+：MSI/MSI-X 向量（实际 virtio/AHCI 使用动态分配的向量号）

实际 IDT/GDT 初始化
├── head64：早期 IDT（early_idt_handler_array）用于启动阶段 #PF
├── setup_arch：idt_setup_early_traps -> idt_setup_early_handler -> idt_setup_traps
├── cpu_init：加载每个 CPU 的 GDT/TSS，设置 IST（NMI/#DF/#MC/#DB）
└── 中断入口：IDT -> common_interrupt/asm_exc_* -> 内核 C 处理

页表与地址转换（x86_64 4-level，L4 实测）
├── 物理地址宽度：40 bits（1 TiB）；虚拟地址宽度：48 bits（256 TiB）
├── 页表层级：PML4 -> PDPT -> PD -> PT（4 KiB 页）
│   ├── 2 MiB 大页：PDPT/PD 的 PS=1
│   └── 1 GiB 大页：PDPT 的 PS=1（qemu64 未暴露 pdpe1gb；Linux dmesg 1GB dTLB=0，未使用）
├── 内核映射：__START_KERNEL_map = 0xFFFF_FFFF_8000_0000（-2 GiB）
├── 直接映射：page_offset_base = 0xFFFF_8880_0000_0000（4-level）
├── vmalloc：0xFFFF_C900_0000_0000；vmemmap：0xFFFF_EA00_0000_0000
├── 用户空间：0x0000_0000_0000_0000 .. 0x0000_7FFF_FFFF_FFFF
├── NX：EFER.NXE=1；只读数据/栈/堆禁止执行
├── CR3：每进程页表；内核页表 init_top_pgt
├── PCID：qemu64 未暴露 PCID，Linux 不启用
├── KASLR：CONFIG_RANDOMIZE_BASE=y；物理随机化由 EFI stub efi_decompress_kernel 选择
│   └── 实际 Kernel code @0x0980_0000（/proc/iomem）
└── PTI：CONFIG_PAGE_TABLE_ISOLATION（若启用；qemu64 支持 PCID 为否，走无 PCID 路径）
```

### 2.5 x87/SSE/FPU 与 XSAVE

```text
实际配置（dmesg + /proc/cpuinfo）
├── fpu=yes，fpu_exception=yes
├── "x86/fpu: x87 FPU will use FXSAVE"
├── qemu64 暴露：FP87、MMX、FXSR、SSE、SSE2、SSE3、CX16
├── 未暴露：XSAVE/AVX/AVX2/AVX512（cpuid 0x0D 不提供扩展状态）
└── 内核仅使用 FXSAVE/FXRSTOR 保存 x87+SSE 状态（512 B 区域）

FXSAVE 区域（512 字节，16 字节对齐；Linux struct fxregs_state）
├── 0x000..0x01F：FCW(0x000)、FSW(0x002)、FTW(0x004)、FOP(0x006)、
│                 RIP/FIP(0x008)、RDP/FDP(0x010)、MXCSR(0x018)、MXCSR_MASK(0x01C)
├── 0x020..0x09F：ST0..ST7（8 × 16 B；每项 80-bit 扩展精度 + 6 B 保留）
├── 0x0A0..0x19F：XMM0..XMM15（16 × 16 B，SSE）
├── 0x1A0..0x1CF：padding[12]（48 B）
└── 0x1D0..0x1FF：padding1[12]（48 B）
    └── 实际 Linux 仅在 context switch 时保存/恢复；qemu64 无 AVX 无需 XSAVE 扩展区
```

### 2.6 TSC、HPET、ACPI PM 与时钟源

```text
实际时钟源（dmesg + /sys/devices/system/clocksource）
├── 可用：tsc hpet acpi_pm
├── 当前：tsc
├── 启动顺序：
│   ├── refined-jiffies（早期）
│   ├── hpet（clocksource: hpet: mask 0xffffffff，max_idle_ns 19112604467）
│   ├── tsc-early（clocksource: tsc-early: mask 0xffffffffffffffff）
│   ├── tsc（Refined TSC clocksource calibration: 2611.212 MHz）
│   └── acpi_pm（备用：mask 0xffffff，max_idle_ns 2085701024）
├── TSC：实际 2611.201 MHz（dmesg "tsc: Detected 2611.201 MHz processor"）
│   ├── 快速校准：tsc: Fast TSC calibration using PIT
│   ├── 精细校准：tsc: Refined TSC clocksource calibration: 2611.212 MHz
│   └── 特征：tsc=yes；实际 flags 未列 constant_tsc/nonstop_tsc，Linux 用 PIT/HPET 校准 TSC
└── 定时器中断：
    ├── PIT 通道 0 -> IRQ0 -> GSI2（timer）
    ├── HPET timer0..2 -> IRQ2/8/0（legacy replacement route）
    ├── LAPIC timer -> LOC（local timer interrupts）
    └── ACPI PM Timer 0x608 仅作为 clocksource/延迟读取，不产生中断
```

### 2.7 QEMU `CPUX86State` / `X86CPU` 结构

```text
struct X86CPU（target/i386/cpu.h）
├── CPUState parent_obj
├── CPUX86State env                    ← 架构状态
├── bool hyperv_* / FeatureWordArray features
├── uint32_t max_features / user_features
├── X86CPUModel *model
├── uint32_t apic_id
├── uint32_t cpu_index
├── uint32_t smt_level / core_id / die_id / socket_id / cluster_id / module_id
├── bool enable_pmu / pmu
├── bool host_phys_bits / phys_bits
├── bool check_cpuid / enforce_cpuid / user_features
└── uint32_t tsc_khz / user_tsc_khz

struct CPUX86State（target/i386/cpu.h: 约 2180-2297 行）
├── /* 通用寄存器 */ regs[CPU_NB_REGS]（RAX..R15）、eip、eflags
├── /* 段寄存器 */ segs[R_CS..R_GS]（selector/base/limit/flags）
├── /* 控制寄存器 */ cr[4]（CR0/CR2/CR3/CR4）、efer、xcr[3]
├── /* 描述符表 */ gdt/idt/ldt/tr（base/limit/flags）
├── /* MSR 状态 */
│   ├── sysenter_cs/esp/eip
│   ├── star/lstar/cstar/sfmask
│   ├── kernelgsbase、fs_base、gs_base
│   ├── mtrr_fixed[11]、mtrr_deftype、mtrr_var[8]
│   ├── pat
│   └── msr_ia32_tsc_aux / tsc / tsc_adjust
├── /* 浮点/向量 */
│   ├── fpregs[8]、fptags[8]、fpuc、fpus、fptag
│   ├── xmm_regs[16]、ymmh_regs[16]、zmmh_regs[16]
│   ├── mxcsr、xstate_bv、xss
│   └── xsave_state / xsave_buf
├── /* 中断/APIC */
│   ├── apic_state、apicbase、int_ctl
│   ├── nmi_injected / nmi_pending
│   └── interrupt_injected / exception_injected
├── /* 虚拟化/调试 */
│   ├── dr[8]（DR0..DR7）
│   ├── hflags/hflags2
│   ├── vmptr/vmptr12、vmcs、vmx_*、svm_*
│   └── exception_nr / triple_fault_pending
├── /* CPUID 缓存 */
│   ├── cpuid_level / cpuid_xlevel / cpuid_xlevel2
│   ├── cpuid_vendor1/2/3、cpuid_version
│   ├── features[]、user_features[]、cpuid_model[12]
│   └── cache_info / CPUCaches
├── /* 机器检查 */
│   ├── mcg_cap / mcg_ctl / mcg_ext_ctl
│   ├── mce_banks[MCE_BANKS_DEF*4]
│   └── xstate_bv
├── /* 热插拔/拓扑 */
│   ├── topo_info（X86CPUTopoInfo）
│   └── avail_cpu_topo bitmap
└── /* 复位分界 */ end_reset_fields（其前字段由 memset 清零）
```

```text
Linux x86_64 对应的核心结构（源码视角）
├── struct cpuinfo_x86（arch/x86/include/asm/processor.h）：x86_vendor/family/model/stepping、x86_capability[]、x86_phys_bits、x86_virt_bits、loops_per_jiffy、cacheinfo 等
├── struct thread_struct：fsbase/gsbase、ioperm、io_bitmap、fpu state、tls_array
├── struct pt_regs：r15..rdi、orig_ax、rip、cs、eflags、rsp、ss
└── struct desc_ptr / gate_desc：GDTR/IDTR 与 16 字节中断门描述符
```

## 3. 中断控制器与定时器

### 3.1 LAPIC（Local APIC，MMIO 0xFEE0_0000）

```text
QEMU 创建（hw/intc/apic.c + hw/intc/apic_common.c + target/i386/cpu-apic.c）
├── 类型：TYPE_APIC（xAPIC；qemu64 未暴露 x2APIC）
├── MMIO：APIC_DEFAULT_ADDRESS = 0xFEE0_0000，长度 0x400
├── APIC ID：0（BSP；MADT LAPIC entry acpi_processor_id=0, apic_id=0, flags=1）
├── 版本：APIC_LVR = version(0x14) | ((APIC_LVT_NB-1)<<16)
│   └── APIC_LVT_NB=6 -> APIC_LVR = 0x0005_0014（max LVT=5）
├── APICBASE MSR 0x1B：0xFEE0_0000 | BSP(0x100) | ENABLE(0x800)
├── 定时器：APIC timer（LVT Timer + TMICT/TMCCT + TDCR）
│   ├── Linux 实际使用 APIC timer 产生本地定时中断（LOC）
│   └── qemu64 未暴露 TSC_DEADLINE，不使用 LVT Timer TSC-deadline 模式
└── 中断投递：apic_local_deliver() -> cpu_interrupt() -> IDT 向量

LAPIC 寄存器映射（offset 为 MMIO 偏移；Linux arch/x86/include/asm/apicdef.h）
0x020 APIC_ID        APIC ID（xAPIC：ID<<24）
0x030 APIC_LVR       版本寄存器（0x0005_0014）
0x080 APIC_TASKPRI   任务优先级（TPR，8-bit）
0x090 APIC_ARBPRI    仲裁优先级（只读）
0x0A0 APIC_PROCPRI   处理器优先级（只读，PPR）
0x0B0 APIC_EOI       中断结束（写 0 表示 EOI）
0x0C0 APIC_RRR       远程读寄存器
0x0D0 APIC_LDR       逻辑目的寄存器
0x0E0 APIC_DFR       目的格式寄存器（flat/cluster）
0x0F0 APIC_SPIV      伪中断向量寄存器
  ├── [7:0]  SVR（Spurious Vector）
  ├── [8]    APIC_ENABLED
  ├── [9]    FOCUS_DISABLED
  └── [12]   DIRECTED_EOI
0x100..0x17F APIC_ISR[0..7]   服务中中断寄存器（8×32-bit）
0x180..0x1FF APIC_TMR[0..7]   触发模式寄存器
0x200..0x27F APIC_IRR[0..7]   中断请求寄存器
0x280 APIC_ESR       错误状态寄存器（写清除）
0x2F0 APIC_LVTCMCI   CMCI LVT（qemu64 不支持 CMCI）
0x300 APIC_ICR       中断命令寄存器（低 32-bit）
0x310 APIC_ICR2      中断命令寄存器（高 32-bit；xAPIC 目的字段在 [31:24]）
0x320 APIC_LVTT      LVT Timer
  ├── [7:0]  vector
  ├── [10:8] delivery mode（0=Fixed,1=Lowest,4=NMI,5=INIT,7=ExtINT）
  ├── [12]   delivery status
  ├── [14]   remote IRR
  ├── [16]   mask
  └── [18:17] timer mode（00=One-shot, 01=Periodic, 10=TSC-deadline）
0x330 APIC_LVTTHMR   LVT Thermal
0x340 APIC_LVTPC     LVT Performance Counter
0x350 APIC_LVT0      LVT LINT0
  ├── [15] level trigger
  ├── [13] input polarity
  └── [10:8] delivery mode（ExtINT=7 用于 PIC 兼容）
0x360 APIC_LVT1      LVT LINT1（NMI=4 用于 NMI）
0x370 APIC_LVTERR    LVT Error
0x380 APIC_TMICT     定时器初始计数
0x390 APIC_TMCCT     定时器当前计数
0x3E0 APIC_TDCR      定时器分频配置
  ├── 0xB = div1；0x0=div2；0x1=div4；0x2=div8；0x3=div16；
  ├── 0x8=div32；0x9=div64；0xA=div128
  └── bit2 = TMBASE
0x3F0 APIC_SELF_IPI  自 IPI（仅 x2APIC）
```

```text
Linux LAPIC 初始化（arch/x86/kernel/apic/apic.c）
├── init_apic_mappings()：映射 0xFEE0_0000
├── setup_local_APIC()：
│   ├── 读 APIC_LVR 确认版本
│   ├── 写 APIC_SPIV = 0x1FF（使能 APIC + spurious vector 0xFF）
│   ├── 写 APIC_TASKPRI = 0
│   ├── 写 APIC_LVT0 = ExtINT（或 masked）
│   ├── 写 APIC_LVT1 = NMI
│   ├── 写 APIC_LVTERR = 0xFE
│   └── 配置 APIC_LVTT（周期/单次）与 TMICT
├── apic_intr_mode_init()：选择 APIC 模式（实际 IOAPIC 模式）
└── 实际 /proc/interrupts：LOC 57179（本地定时器中断）
```

### 3.2 IOAPIC（I/O APIC 0，MMIO 0xFEC0_0000）

```text
QEMU 创建（hw/intc/ioapic.c + hw/intc/ioapic_common.c）
├── 类型：TYPE_IOAPIC（IO_APIC_DEFAULT_ADDRESS = 0xFEC0_0000）
├── 长度：0x400（实际占用 0xFEC0_0000..0xFEC0_03FF）
├── 引脚数：IOAPIC_NUM_PINS = 24（GSI 0..23）
├── ID：0（REG_ID = id<<24）
├── 版本：IOAPIC_VER_DEF = 0x20；REG_VER = 0x20 | ((24-1)<<16) = 0x0017_0020
├── 仲裁：REG_ARB（只读）
└── 实际 dmesg：IOAPIC[0]: apic_id 0, version 32, address 0xfec00000, GSI 0-23

IOAPIC 间接访问寄存器
├── 0x000 IOREGSEL（只写索引；QEMU 也支持读回 ioregsel）
├── 0x010 IOWIN（索引选择后读写 32-bit 窗口）
└── 索引空间
    ├── 0x00 REG_ID       ID（[31:24]）
    ├── 0x01 REG_VER      版本（[7:0]=0x20，[23:16]=entries-1=0x17）
    ├── 0x02 REG_ARB      仲裁 ID（[31:24]）
    ├── 0x10..0x3F REG_REDTBL[0..23]（每 pin 两个 32-bit 寄存器）
    │   ├── 低 32-bit（0x10+2*pin）：
    │   │   ├── [7:0]   vector
    │   │   ├── [10:8]  delivery mode（000=Fixed, 001=Lowest, 100=NMI, 101=INIT, 111=ExtINT）
    │   │   ├── [11]    dest mode（0=Physical, 1=Logical）
    │   │   ├── [12]    delivery status（只读）
    │   │   ├── [13]    active low（极性）
    │   │   ├── [14]    remote IRR（只读）
    │   │   ├── [15]    trigger mode（0=Edge, 1=Level）
    │   │   └── [16]    masked
    │   └── 高 32-bit（0x11+2*pin）：
    │       └── [31:24] destination APIC ID（xAPIC physical）
    └── 0x40 IOAPIC_EOI（Linux 特殊路径）
```

```text
Linux IOAPIC 初始化（arch/x86/kernel/apic/io_apic.c）
├── mp_register_ioapic(0, 0xFEC0_0000, 0, ...)：注册 IOAPIC 0，GSI base=0
├── setup_IO_APIC()：
│   ├── 读 REG_VER 得到 24 pins
│   ├── 屏蔽全部 pin，按 Linux IRQ 向量映射写 vector（实际 timer vector=0x30）
│   ├── 按 MADT INT_SRC_OVR 配置 IRQ0->GSI2、IRQ5/9/10/11 level
│   └── 写 IOAPIC redirection entry（vector、dest=0、trigger/polarity）
├── setup_IO_APIC_irqs()：为已注册 IRQ 编程 redirection table
└── 实际路由结果（/proc/interrupts）：
    ├── GSI2  <- PIT/IRQ0（timer）
    ├── GSI1  <- i8042 键盘
    ├── GSI4  <- ttyS0
    ├── GSI8  <- rtc0
    ├── GSI9  <- ACPI SCI（fasteoi）
    ├── GSI12 <- i8042 鼠标
    └── GSI16 <- i801_smbus
```

### 3.3 8259 PIC（PCAT_COMPAT）

```text
QEMU 创建（hw/intc/i8259.c + hw/i386/pc.c: pc_i8259_create）
├── 类型：TYPE_I8259（两片级联）
├── PIC1（主片）：I/O 0x20（命令）、0x21（数据/IMR）；IRQ0..7
├── PIC2（从片）：I/O 0xA0（命令）、0xA1（数据/IMR）；IRQ8..15
├── 级联：PIC2 输出接 PIC1 IRQ2
└── MADT flags=0x0001（ACPI_MADT_PCAT_COMPAT）：系统同时存在双 8259
    └── Linux 实际 "ACPI: Using IOAPIC for interrupt routing"，PIC 仅早期/兼容路径

8259 可编程寄存器/命令
├── ICW1..ICW4（初始化命令字，写端口 0x20/0xA0）
│   ├── ICW1：bit4=1（ICW1 标志）、bit1=SNGL、bit0=IC4
│   ├── ICW2：中断向量基址（主片 0x20，从片 0x28）
│   ├── ICW3：级联（主片 bit2=1 表示 IRQ2 有从片；从片=2）
│   └── ICW4：8086 模式等
├── OCW1：中断屏蔽（IMR，端口 0x21/0xA1）
├── OCW2：EOI/优先级轮转（端口 0x20/0xA0）
├── OCW3：读 IRR/ISR、轮询模式
└── 实际 Linux 日志：PIC 存在但中断经 IOAPIC 路由；未使用 PIC 处理设备中断
```

### 3.4 8254 PIT（Programmable Interval Timer）

```text
QEMU 创建（hw/timer/i8254.c + hw/timer/i8254_common.c）
├── 类型：TYPE_PIT（i8254）
├── I/O 基址：0x40（通道 0=0x40，通道 1=0x41，通道 2=0x42，控制=0x43）
├── 输入时钟：PIT_FREQ = 1,193,182 Hz
├── 通道 0：系统定时器 -> IRQ0 -> 经 MADT ISO 映射到 GSI2 -> IOAPIC pin 2
├── 通道 1：DRAM 刷新（QEMU 占位）
├── 通道 2：PC speaker（与端口 0x61 控制）
└── 实际 /proc/ioports：0040-0043 timer0、0050-0053 timer1

PIT 寄存器/命令
├── 0x40/0x41/0x42：通道 0/1/2 计数端口（读/写 16-bit 分两次）
├── 0x43：模式/命令寄存器
│   ├── [7:6] SC（选择通道：00=ch0,01=ch1,10=ch2,11=read-back）
│   ├── [5:4] RW（00=latch,01=LSB,10=MSB,11=LSB then MSB）
│   ├── [3:1] MODE（0=interrupt on terminal count, 2=rate generator, 3=square wave 等）
│   └── [0]   BCD（0=binary, 1=BCD）
├── 通道 0 编程（Linux 典型）：
│   ├── 写 0x43 = 0x34（ch0, LSB+MSB, mode 2 rate generator, binary）
│   ├── 写 0x40 = 低字节，再写 0x40 = 高字节（分频值 = 1193182 / HZ）
│   └── 读 0x40 得到当前计数（先写 0x43 latch 命令）
├── 端口 0x61（NMI status/control）：
│   ├── bit0 = timer 2 gate
│   ├── bit1 = speaker data enable
│   └── bit5 = timer 2 output
└── 实际中断：IRQ0 在 /proc/interrupts 显示 "IO-APIC 2-edge timer"
```

### 3.5 HPET（High Precision Event Timer，MMIO 0xFED0_0000）

```text
QEMU 创建（hw/timer/hpet.c + hw/i386/pc.c: pc_basic_device_init）
├── 类型：TYPE_HPET
├── 基址：HPET_BASE = 0xFED0_0000，长度 HPET_LEN = 0x400
├── 时钟：HPET_CLK_PERIOD = 10 ns -> 100 MHz
├── timer 数：默认 HPET_MIN_TIMERS = 3（属性 timers=3；范围 3..32）
├── MSI 支持：属性 msi=false（默认），FSB 中断不启用
├── intcap：Q35 传入 0xff0104（IRQ 2、8、16..23 可用）
│   └── pc_q35.c: pc_basic_device_init(..., 0xff0104)
├── capability：0x8086a001 | ((3-1)<<8) | ((10*1000000)<<32)
│   └── 64-bit = 0x00989680_8086A201
│       ├── 低 32-bit = 0x8086A201（vendor 0x8086, rev 0x01, num_timers-1=2, 64-bit 计数）
│       └── 高 32-bit = 0x00989680（period = 10,000,000 fs = 10 ns）
├── 实际 dmesg：
│   ├── "ACPI: HPET id: 0x8086a201 base: 0xfed00000"
│   ├── "hpet: 3 channels of 0 reserved for per-cpu timers"
│   ├── "hpet0: at MMIO 0xfed00000, IRQs 2, 8, 0"
│   └── "hpet0: 3 comparators, 64-bit 100.000000 MHz counter"
└── ACPI HPET 表：event_timer_block_id=0x8086A201，base GAS=0xFED0_0000

HPET 寄存器映射（offset）
0x000 HPET_ID           General Capabilities & ID（64-bit）
  ├── [7:0]   revision = 0x01
  ├── [12:8]  num_timers - 1 = 0x02（3 个 timer）
  ├── [13]    count size capable（64-bit counter）= 1
  ├── [15]    legacy replacement route capable = 1
  ├── [31:16] vendor ID = 0x8086
  └── [63:32] counter period（fs）= 0x00989680
0x010 HPET_CFG           General Configuration（64-bit）
  ├── [0] ENABLE
  ├── [1] LEGACY_REPLACEMENT_ROUTE
  └── [2..] 保留
0x020 HPET_STATUS        General Interrupt Status（64-bit，写 1 清）
0x0F0 HPET_COUNTER       Main Counter（64-bit）
0x100 + 0x20*n           Timer n 配置/比较/路由（n=0..2）
  ├── 0x100/0x120/0x140 Timer n Configuration（64-bit）
  │   ├── [1]   type（1=level triggered）
  │   ├── [2]   interrupt enable
  │   ├── [3]   periodic
  │   ├── [4]   periodic capable
  │   ├── [5]   64-bit timer capable
  │   ├── [6]   setval
  │   ├── [8]   32-bit timer
  │   ├── [13:9] interrupt route（IRQ 选择）
  │   ├── [14]  FSB enable
  │   ├── [15]  FSB capable
  │   └── [63:32] interrupt route capability（intcap 0xff0104）
  ├── 0x108/0x128/0x148 Timer n Comparator（64-bit）
  └── 0x110/0x130/0x150 Timer n FSB Interrupt Route（64-bit，本场景 msi=false 未用）

HPET 与 PIT/RTC 的关系
├── HPET legacy replacement route 可把 timer0 映射到 IRQ0（PIT）、timer1 映射到 IRQ8（RTC）
├── QEMU 在 pc_basic_device_init 中把 PIT IRQ 与 RTC IRQ 接到 HPET legacy 输入
├── Linux 早期使用 HPET 作为 clocksource，随后切换到 TSC；HPET 仍保留为可用时钟源
└── 实际 /proc/interrupts 中 timer 为 IO-APIC 2-edge（PIT/HPET legacy 路径）
```

### 3.6 ACPI PM Timer（ICH9 PMBASE + 0x08 = 0x608）

```text
QEMU 实现（hw/acpi/core.c: acpi_pm_tmr_* + hw/acpi/ich9.c）
├── 寄存器：PMBASE(0x600) + 0x08 = 0x608，长度 4 字节
├── 实际 FADT：pm_timer_block=0x608，pm_timer_length=4，xpm_timer_block GAS=0x608
├── 时钟频率：3,579,545 Hz（ACPI PM Timer 规范）
├── 位宽：24-bit（FADT flags bit8=0 -> 24-bit；Linux "clocksource: acpi_pm: mask 0xffffff"）
├── 行为：自由运行计数器，读 0x608 返回 32-bit（高 8 位保留/0）
├── 用途：
│   ├── clocksource "acpi_pm"（备用）
│   ├── ACPI 延时/超时
│   └── 不产生中断
└── 实际 /proc/ioports：0608-060b ACPI PM_TMR
```

### 3.7 RTC IRQ8 与中断源汇总

```text
RTC 中断（MC146818）
├── 端口 0x70/0x71；IRQ8 -> IOAPIC pin 8（edge）
├── 实际 /proc/interrupts：8: IO-APIC 8-edge rtc0
├── Linux rtc-cmos：PNP0B00:00，注册 rtc0
└── RTC 可唤醒 S4（dmesg "RTC can wake from S4"）

中断源完整表（实际 L4）
GSI/pin  触发/极性     设备/来源                   Linux IRQ/向量        备注
─────────────────────────────────────────────────────────────────────────────────────
GSI 0    edge/high     （被 ISO 0->2 重定向）       —                  MADT ISO 0->2
GSI 1    edge/high     i8042 键盘                 IRQ1                  PNP0303
GSI 2    edge/high     PIT 通道 0 / HPET legacy   IRQ0                  timer
GSI 4    edge/high     8250 UART COM1             IRQ4                  ttyS0
GSI 8    edge/high     RTC 闹钟/周期              IRQ8                  rtc0
GSI 9    level/high    ACPI SCI                   IRQ9                  acpi（fasteoi）
GSI 12   edge/high     i8042 鼠标                 IRQ12                 PNP0f13
GSI 16   level/high    ICH9 SMBus（GSIA）         IRQ16                 i801_smbus
GSI 22   level/high    virtio-blk INTx（GSIG）    （未使用，改用 MSI-X） sysfs irq=22
GSI 23   level/high    virtio-net INTx（GSIH）    （未使用，改用 MSI-X） sysfs irq=23
MSI-X    edge          virtio-blk 00:02.0         IRQ24/25              config / req.0
MSI      edge          AHCI 00:1f.2               IRQ26                 ahci
MSI-X    edge          virtio-net 00:03.0         IRQ27/28/29           config / input / output
```

## 4. 固件存储与配置设备

### 4.1 Q35 pflash（OVMF code/vars）

```text
QEMU 创建与映射（hw/i386/pc_sysfw.c）
├── FLASH_SECTOR_SIZE = 4096
├── pc_pflash_create：
│   ├── qdev_new(TYPE_PFLASH_CFI01)
│   ├── sector-length = 4096
│   ├── width = 1（8-bit）
│   └── name = "system.flash0"/"system.flash1"
├── pc_system_flash_map：
│   ├── 从 4 GiB 向下连续映射，pflash0 在最上方，pflash1 紧邻其下
│   ├── total_size 累加；gpa = 0x1_0000_0000 - total_size
│   ├── flash0 大小 0x37C000 -> gpa = 0xFFC8_4000
│   ├── flash1 大小 0x84000  -> gpa = 0xFFC0_0000
│   ├── num-blocks = size / 4096
│   │   ├── pflash0：0x37C000 / 0x1000 = 892 blocks
│   │   └── pflash1：0x84000 / 0x1000 = 132 blocks
│   └── 对 flash0 调用 pc_isa_bios_init：
│       └── 取 flash0 最后 128 KiB（0x20000），复制到 ISA BIOS 0xF0000..0xFFFFF（只读）
└── 实际固件文件：
    ├── vendor/firmware/edk2-x86_64-code.fd
    │   ├── 大小 3,653,632 B = 0x37C000
    │   ├── FV @0x000000：len 0x348000，attr 0x0004FEFF，hdrlen 0x48，cksum 0x62F3，ext 0x60，rev 2
    │   │   └── FS GUID = 8c8ce578-8a3d-4f1c-9935-896185c32dd3
    │   ├── FV @0x348000：len 0x34000，attr 0x0004FEFF，hdrlen 0x48，cksum 0xA638，ext 0x60，rev 2
    │   │   └── 同一 FS GUID
    │   ├── 末尾 16 字节（复位向量 @0xFFFFFFF0）：
    │   │   └── 0f 20 c0 a8 01 74 05 e9 2c ff ff ff e9 11 ff 90
    │   └── 最后 128 KiB 除复位向量外为 0xFF（擦除态）
    └── fw-vars.fd
        ├── 大小 540,672 B = 0x84000
        ├── L4 启动前由脚本 truncate -s 540672 清零（全零）
        └── OVMF 运行时在 pflash1 上建立变量存储（NVRAM）
```

```text
OVMF 启动镜像结构（fw-code.fd 视角）
├── FV 0x000000..0x347FFF（FVMAIN_COMPACT / 压缩固件卷）
│   ├── FV 头：ZeroVector(16) + FS GUID(16) + FvLength(8) + "_FVH"(4)
│   │   + Attributes(4) + HeaderLength(2) + Checksum(2) + ExtHeaderOffset(2)
│   │   + Reserved(1) + Revision(1) + BlockMap...
│   └── 含 SEC/PEI/DXE 驱动与压缩数据
├── FV 0x348000..0x37BFFF（FVMAIN / 第二个固件卷）
│   └── 含 DXE 驱动/协议实现（含 BdsDxe、ACPI/SMBIOS 构建、GOP 等）
└── 复位入口：
    ├── 0xFFFF_FFF0：pflash0 最后 16 字节
    ├── QEMU 复位 CS.base=0xFFFF_0000，EIP=0xFFF0 -> 线性 0xFFFF_FFF0
    └── 执行 OVMF reset vector（mov %cr0,%eax; test ...; jmp ...）
```

### 4.2 fw_cfg（QEMU firmware configuration，I/O 0x510..0x51B）

```text
QEMU 创建（hw/i386/fw_cfg.c: fw_cfg_arch_create）
├── fw_cfg_init_io_dma(FW_CFG_IO_BASE=0x510, 0x514, &address_space_memory)
├── I/O 布局（Linux drivers/firmware/qemu_fw_cfg.c 实际探测 ioport=12@0x510:0:1:4）
│   ├── 0x510..0x511：comb_iomem（2 字节）
│   │   ├── 16-bit 写 0x510：选择 selector key（小端）
│   │   ├── 8-bit 读 0x511：读取当前 key 的下一个数据字节
│   │   └── 8-bit 写 0x510/0x511：写通道（FW_CFG_WRITE_CHANNEL）
│   └── 0x514..0x51B：DMA 地址寄存器（8 字节，big-endian 64-bit 物理地址）
│       └── 读 DMA 寄存器返回签名 "QEMU CFG" = 0x51454d5520434647
├── ACPI DSDT 节点：
│   └── \_SB.PCI0.FWCF：_HID="QEMU0002"，_STA=0xB，_CRS io 0x510 len 12
└── 实际 /proc/ioports：0510-051b : QEMU0002:00

fw_cfg selector（well-known keys）
0x0000 FW_CFG_SIGNATURE       "QEMU"（4 字节）
0x0001 FW_CFG_ID              版本位：bit0=VERSION, bit1=DMA -> 实际 0x0000_0003
0x0002 FW_CFG_UUID            UUID
0x0003 FW_CFG_RAM_SIZE        0x0000_0000_2000_0000（512 MiB）
0x0005 FW_CFG_NB_CPUS         1
0x000F FW_CFG_MAX_CPUS        apic_id_limit（1）
0x0019 FW_CFG_FILE_DIR        文件目录（struct fw_cfg_file[]）
0x8000 FW_CFG_ACPI_TABLES     ACPI tables blob
0x8001 FW_CFG_SMBIOS_ENTRIES  SMBIOS entries
0x8002 FW_CFG_IRQ0_OVERRIDE   1
0x8004 FW_CFG_HPET            hpet_fw_config（struct hpet_fw_entry[8]）

fw_cfg 文件（FW_CFG_FILE_FIRST=0x20 起，文件目录 name[56]）
├── etc/acpi/tables           ACPI 表聚合 blob（OVMF 写入 guest RAM 的 ACPI 表）
├── etc/acpi/rsdp             RSDP blob
├── etc/table-loader          ACPI linker/loader 命令序列
├── etc/e820                  QEMU 生成的 e820 表（struct e820_entry[]）
├── etc/smbios/smbios-tables  SMBIOS 结构表
├── etc/smbios/smbios-anchor  SMBIOS 入口点（32/64-bit anchor）
├── etc/msr_feature_control   MSR feature control 位图
├── etc/system-states         S3/S4 睡眠状态配置（6 字节）
└── etc/boot-fail-wait        启动失败等待（4 字节）

fw_cfg DMA 传输（struct fw_cfg_dma_access，16 字节）
├── +0x00 le32 control
│   ├── 0x01 ERROR
│   ├── 0x02 READ
│   ├── 0x04 SKIP
│   ├── 0x08 SELECT
│   └── 0x10 WRITE
├── +0x04 le32 length
└── +0x08 le64 address（guest 物理地址）
    └── 写 DMA 寄存器（big-endian 64-bit）触发传输；control bit[31:16] 为 select key
```

### 4.3 Q35 MCH 主机桥（00:00.0，8086:29C0）

```text
QEMU 模型（hw/pci-host/q35.c + include/hw/pci-host/q35.h）
├── 类型：TYPE_Q35_HOST_DEVICE（Q35PCIHost，父类 PCIExpressHost）
│   ├── MCHPCIState mch（TYPE_MCH_PCI_DEVICE，addr=00:00.0，multifunction=false）
│   ├── pci_hole64_size 默认 1<<35 = 32 GiB
│   ├── below_4g_mem_size = 0x2000_0000
│   ├── above_4g_mem_size = 0
│   └── pci_root_bus_new("pcie.0", ...)
├── PCI 配置访问：
│   ├── I/O 0xCF8（CONFIG_ADDRESS）、0xCFC（CONFIG_DATA）
│   └── ECAM 由 MCH PCIEXBAR 决定（mch_update_pciexbar）
├── 实际 PCI ID：8086:29C0，class 0x060000，rev 0，subsystem 1AF4:1100
└── 实际配置空间（00:00.0）
    ├── 0x00 86 80 c0 29 07 00 00 00 00 00 00 06 00 00 00 00
    │   ├── vendor 0x8086，device 0x29C0
    │   ├── command 0x0007（I/O+Mem+BusMaster）
    │   └── class 0x060000（Host bridge）
    ├── 0x2C subsystem vendor/device = 1AF4:1100
    ├── 0x50 EXT_TSEG_MBYTES = 0x0010（实际读取值）
    ├── 0x60 PCIEXBAR = 0xE000_0001（实际值）
    │   ├── bit0 = PCIEXBAREN = 1
    │   ├── bits[2:1] = LENGTH = 00 -> 256 MiB
    │   └── bits[35:28] 基址 = 0xE000_0000
    ├── 0x90..0x96 PAM0..PAM6 = 0x00（运行时）
    ├── 0x9C SMBASE = 0x00
    ├── 0x9D SMRAM = 0x02（C_BASE_SEG）
    └── 0x9E ESMRAMC = 0x38（SM_CACHE|SM_L1|SM_L2）

MCH 关键配置寄存器（include/hw/pci-host/q35.h）
0x50 EXT_TSEG_MBYTES     16-bit（默认/查询 0xFFFF；QEMU 返回 ext_tseg_mbytes）
0x60 PCIEXBAR            64-bit（默认 0xB000_0000；实际 OVMF 写 0xE000_0001）
  ├── bit0 PCIEXBAREN
  ├── bits[2:1] 长度：00=256M, 01=128M, 10=64M, 11=保留
  ├── 256M 地址掩码：bits[35:28]（Q35_MASK(64,35,28)）
  └── 实际 256M ECAM：0xE000_0000..0xEFFF_FFFF
0x90 PAM0                 0xF0000..0xFFFFF 读/写路由
0x91..0x96 PAM1..PAM6     0xC0000..0xEFFFF 读/写路由
  ├── bits[3:0]（低半区）读使能/写使能
  └── bits[7:4]（高半区）读使能/写使能
0x9C SMBASE               8-bit（SMBASE 黑 hole/window）
0x9D SMRAM                8-bit（D_OPEN/D_CLS/D_LCK/G_SMRAME/C_BASE_SEG）
0x9E ESMRAMC              8-bit（H_SMRAME/TSEG_SZ/T_EN 等）
```

```text
ECAM 与 PCI 配置机制（实际）
├── MCFG 表：base=0xE000_0000，segment=0，start_bus=0x00，end_bus=0xFF
├── MCH PCIEXBAR：0xE000_0001（256 MiB）
├── Linux 日志：
│   ├── "PCI: ECAM [mem 0xe0000000-0xefffffff] (base 0xe0000000) for domain 0000 [bus 00-ff]"
│   ├── "PCI: Using configuration type 1 for base access"
│   └── "PCI: Using ACPI for IRQ routing"
├── ECAM 地址计算：0xE000_0000 + (bus<<20) + (dev<<15) + (func<<12) + (offset & 0xFFF)
└── 传统 CF8/CFC：
    ├── 0xCF8：bit31=EN，bits[23:16]=bus，bits[15:11]=dev，bits[10:8]=func，bits[7:0]=reg
    └── 0xCFC：32-bit 配置数据窗口
```

### 4.4 OVMF 变量存储与 EFI 运行时

```text
fw-vars.fd（pflash1）
├── 文件大小 540,672 B = 0x84000（132 × 4 KiB sectors）
├── L4 启动前：全零（truncate -s 540672；无 _FVH）
├── 用途：OVMF 变量存储（UEFI variables：BootOrder/Boot0001/Setup 等）
└── 说明：由于启动前清零，OVMF 不读取预置 BootOrder；BdsDxe 自动生成
    "UEFI Misc Device" 启动项（实际日志 PciRoot(0x0)/Pci(0x2,0x0)）

OVMF/EFI 运行时实际值（/sys/firmware/efi + dmesg）
├── "efi: EFI v2.7 by EDK II"
├── /sys/firmware/efi/fw_platform_size = 64
├── /sys/firmware/efi/fw_vendor = 0x1f5cb498
├── /sys/firmware/efi/systab：
│   ├── ACPI20=0x1f77e014（RSDP 2.0）
│   ├── ACPI=0x1f77e000
│   └── SMBIOS=0x1f588000
├── /sys/firmware/efi/config_table = 0x1f5ecc98（EFI 配置表数组）
├── dmesg："efi: SMBIOS=0x1f588000 ACPI=0x1f77e000 ACPI 2.0=0x1f77e014 MEMATTR=0x1de53018"
├── dmesg："efi: Freeing EFI boot services memory: 39160K"
└── EFI 内存图：efi_info.efi_memmap=0x1f772040，memmap_size=5184，desc_size=48 -> 108 个描述符
```

## 5. 串口、RTC、PS/2、并口与 ACPI PM

### 5.1 8250/16550A UART（COM1，0x3F8..0x3FF，IRQ4）

```text
QEMU 创建（hw/char/serial.c + hw/char/serial-isa.c + hw/i386/pc.c: pc_superio_init）
├── 类型：TYPE_ISA_SERIAL（ISASerialState，内含 SerialState）
├── ISA 默认表（hw/char/serial-isa.c）：
│   ├── isa_serial_io[]  = { 0x3f8, 0x2f8, 0x3e8, 0x2e8 }
│   └── isa_serial_irq[] = { 4, 3, 4, 3 }
├── 本场景：serial_hds_isa_init 创建 COM1..COM4；只有 COM1 接 chardev（-serial stdio）
│   ├── COM1：0x3F8，IRQ4，实际 ttyS0
│   ├── COM2/COM3/COM4：无 chardev，Linux 仅注册 serial8250 平台占位（ttyS1..3）
│   └── QEMU ACPI DSDT：COM1（PNP0501，_UID=1，_CRS io 0x3F8 len 8，IRQ4）
├── 实际内核日志：
│   ├── "Serial: 8250/16550 driver, 4 ports, IRQ sharing enabled"
│   ├── "00:03: ttyS0 at I/O 0x3f8 (irq = 4, base_baud = 115200) is a 16550A"
│   └── /sys/class/tty/ttyS0/type = 4（PORT_16550A），uartclk = 1843200
├── 实际 /proc/interrupts：4: IO-APIC 4-edge ttyS0
└── 实际 DSDT：COM1（PNP0501）由 ICH9 LPC 的 ISA 总线 AML 生成（Linux PnP 枚举为 pnp0/00:03）
```

```text
8250/16550 寄存器映射（offset 0..7；DLAB=LCR bit7）
0x0 RBR（读，DLAB=0）   接收缓冲寄存器
0x0 THR（写，DLAB=0）   发送保持寄存器
0x0 DLL（DLAB=1）       波特率除数低字节
0x1 IER（DLAB=0）       中断使能寄存器
  ├── [0] ERBFI 接收数据可用中断
  ├── [1] ETBEI 发送保持寄存器空中断
  ├── [2] ELSI  接收线路状态中断
  ├── [3] EDSSI 调制解调状态中断
  └── [7:4] 保留
0x1 DLM（DLAB=1）       波特率除数高字节
0x2 IIR（读）           中断标识寄存器
  ├── [0] 1=无中断挂起
  ├── [3:1] 中断 ID（0=MSI,1=THRI,2=RDI,3=RLSI,6=CTI）
  ├── [7:6] FIFO 使能状态
0x2 FCR（写）           FIFO 控制寄存器
  ├── [0] FIFO 使能
  ├── [1] RX FIFO 清空
  ├── [2] TX FIFO 清空
  ├── [3] DMA 模式选择
  └── [7:6] RX FIFO 触发阈值（1/4/8/14 字节）
0x3 LCR                 线路控制寄存器
  ├── [1:0] 字长（00=5,01=6,10=7,11=8）
  ├── [2] 停止位（0=1,1=1.5/2）
  ├── [3] 奇偶校验使能
  ├── [4] 偶校验选择
  ├── [5] 强制奇偶校验
  ├── [6] Break 控制
  └── [7] DLAB（除数锁存访问位）
0x4 MCR                 调制解调控制寄存器
  ├── [0] DTR；[1] RTS；[2] OUT1；[3] OUT2（中断门控）
  ├── [4] LOOP（回环测试）
  └── [5..7] 保留
0x5 LSR                 线路状态寄存器（只读）
  ├── [0] DR（数据就绪）
  ├── [1] OE（溢出错误）
  ├── [2] PE（奇偶错误）
  ├── [3] FE（帧错误）
  ├── [4] BI（Break 中断）
  ├── [5] THRE（发送保持寄存器空）
  ├── [6] TEMT（发送器空）
  └── [7] 保留
0x6 MSR                 调制解调状态寄存器
  ├── [0] DCTS；[1] DDSR；[2] TERI；[3] DDCD
  ├── [4] CTS；[5] DSR；[6] RI；[7] DCD
0x7 SCR                 暂存寄存器

Linux 8250 驱动（drivers/tty/serial/8250/8250_core.c + 8250_pnp.c）
├── PNP0501 匹配（COM1）
├── serial8250_isa_init_ports / serial8250_register_ports
├── 控制台：console=ttyS0 + earlycon（earlycon 使用 8250 early console）
└── 实际 printk console [ttyS0] enabled
```

### 5.2 MC146818 CMOS RTC（0x70/0x71，IRQ8）

```text
QEMU 创建（hw/rtc/mc146818rtc.c + hw/isa/lpc_ich9.c）
├── 类型：TYPE_MC146818_RTC（MC146818RtcState）
├── 由 ICH9 LPC 在 realize 中创建并挂到 ISA 总线：
│   ├── qdev_prop_set_int32("base_year", 2000)
│   ├── IRQ：isa_connect_gpio_out(rtc, 0, irq) -> IRQ8
│   └── I/O：0x70/0x71（QEMU 响应前两个端口；ACPI 保留 0x70..0x77）
├── ACPI DSDT：RTC_（PNP0B00，_CRS io 0x70 len 8，IRQ8）
├── 实际 Linux：
│   ├── rtc_cmos PNP0B00:00: RTC can wake from S4
│   ├── rtc_cmos PNP0B00:00: registered as rtc0
│   ├── rtc_cmos PNP0B00:00: alarms up to one day, y3k, 242 bytes nvram
│   └── /sys/class/rtc/rtc0 -> .../0000:00:1f.0/PNP0B00:00/rtc/rtc0
└── 实际读取：/sys/class/rtc/rtc0/date=2026-12-25，time=17:46:11，since_epoch=1798220771

CMOS 寄存器索引（include/hw/rtc/mc146818rtc_regs.h）
0x00 RTC_SECONDS          秒（BCD/二进制，取决于 REG_B.DM）
0x01 RTC_SECONDS_ALARM    秒闹钟
0x02 RTC_MINUTES          分
0x03 RTC_MINUTES_ALARM    分闹钟
0x04 RTC_HOURS            时（bit7=1 表示 PM 在 12 小时模式）
0x05 RTC_HOURS_ALARM      时闹钟
0x06 RTC_DAY_OF_WEEK      星期（1..7）
0x07 RTC_DAY_OF_MONTH     日（1..31）
0x08 RTC_MONTH            月（1..12）
0x09 RTC_YEAR             年（00..99）
0x0A RTC_REG_A            A：UIP(bit7)、DV(6:4)、RS(3:0)
0x0B RTC_REG_B            B：SET(7)、PIE(6)、AIE(5)、UIE(4)、SQWE(3)、DM(2)、24H(1)、DSE(0)
0x0C RTC_REG_C            C：IRQF(7)、PF(6)、AF(5)、UF(4)（只读，读清）
0x0D RTC_REG_D            D：VRT(7)（电池有效）
0x0E..0x7F                114 字节通用 NVRAM（QEMU 实际报告 242 字节 nvram）
0x32 RTC_CENTURY          世纪（QEMU 默认 RTC_CENTURY=0x32）

访问协议
├── 写 0x70 = index（bit7 可屏蔽 NMI；QEMU 忽略 NMI 位）
├── 读/写 0x71 = CMOS[index]
├── 时间读取：等待 REG_A.UIP=0，读秒/分/时/日/月/年/世纪
└── 中断：REG_B.PIE/AIE/UIE 使能 -> REG_C 标志 -> IRQ8
```

### 5.3 i8042 PS/2 控制器（0x60/0x64，IRQ1/IRQ12）

```text
QEMU 创建（hw/input/pckbd.c + hw/input/ps2.c）
├── 类型：TYPE_I8042（ISAKBDState；含 PS2 KBD 与 PS2 Mouse）
├── I/O：
│   ├── 0x60：数据端口（键盘/鼠标数据）
│   └── 0x64：状态/命令端口
├── IRQ：键盘 IRQ1（PNP0303 KBD），鼠标 IRQ12（PNP0f13 MOU）
├── ACPI DSDT：
│   ├── KBD_：PNP0303，_CRS io 0x60/0x64 len 1，IRQ1
│   └── MOU_：PNP0f13，_CRS IRQ12
├── 实际内核：
│   ├── "i8042: PNP: PS/2 Controller [PNP0303:KBD,PNP0f13:MOU] at 0x60,0x64 irq 1,12"
│   ├── "serio: i8042 KBD port at 0x60,0x64 irq 1"
│   ├── "serio: i8042 AUX port at 0x60,0x64 irq 12"
│   ├── "input: AT Translated Set 2 keyboard"
│   └── "input: ImExPS/2 Generic Explorer Mouse"
└── 实际 /proc/interrupts：1: IO-APIC 1-edge i8042；12: IO-APIC 12-edge i8042

i8042 状态寄存器（读 0x64）
├── [0] OBF 输出缓冲满
├── [1] IBF 输入缓冲满
├── [2] SYS 系统标志
├── [3] A2 命令/数据（0=data,1=command）
├── [4] INH 禁止
├── [5] AUX 数据来自鼠标（1=AUX）
├── [6] TO 超时
└── [7] PAR 奇偶错误

i8042 命令（写 0x64；QEMU pckbd.c）
0x20 READ_MODE          读控制器命令字节
0x60 WRITE_MODE         写控制器命令字节
0xA1 GET_VERSION        读版本
0xA7 MOUSE_DISABLE      禁用鼠标接口
0xA8 MOUSE_ENABLE       使能鼠标接口
0xA9 TEST_MOUSE         测试鼠标接口
0xAA SELF_TEST          控制器自检
0xAB KBD_TEST           键盘接口测试
0xAD KBD_DISABLE        禁用键盘接口
0xAE KBD_ENABLE         使能键盘接口
0xC0 READ_INPORT        读输入端口
0xD0 READ_OUTPORT       读输出端口
0xD1 WRITE_OUTPORT      写输出端口
0xD2 WRITE_OBUF         写输出缓冲
0xD3 WRITE_AUX_OBUF     写鼠标输出缓冲
0xD4 WRITE_MOUSE        写鼠标数据
0xDD DISABLE_A20        禁止 A20
0xDF ENABLE_A20         使能 A20
0xF0..0xFF PULSE/RESET/NO_OP（0xFE 复位 CPU，0xFF 空操作）
```

### 5.4 并口 LPT1（0x378..0x37F，IRQ7）

```text
QEMU 创建（hw/char/parallel.c + hw/i386/pc.c: pc_superio_init）
├── 类型：TYPE_ISA_PARALLEL（ISAParallelState）
├── ISA 默认表：isa_parallel_io[] = { 0x378, 0x278, 0x3bc }
├── 本场景：parallel_hds_isa_init 创建 LPT1..LPT3；LPT1 = 0x378，IRQ7
├── ACPI DSDT：LPT1（PNP0400，_UID=1，_CRS io 0x378 len 8，IRQ7）
├── 实际 PnP：00:02 PNP0400（与 KBD/MOU/COM1 一起被 Linux PnP ACPI 发现）
└── 实际 L4：未加载 parport_pc 驱动，/proc/ioports 未申请 0x378 区域

并口寄存器（标准 PC 并口）
├── 0x378：数据端口（8-bit）
├── 0x379：状态端口（bit7 BUSY, bit6 ACK, bit5 PE, bit4 SEL, bit3 ERR）
├── 0x37A：控制端口（bit0 STROBE, bit1 AUTOFD, bit2 INIT, bit4 IRQEN）
└── 0x37B..0x37F：ECP/扩展端口（QEMU 未实现）
```

### 5.5 ICH9 LPC 与 ACPI PM（00:1F.0）

```text
QEMU 模型（hw/isa/lpc_ich9.c + hw/acpi/ich9.c + include/hw/southbridge/ich9.h）
├── 类型：TYPE_ICH9_LPC_DEVICE（ICH9LPCState，D31:F0）
├── PCI ID：8086:2918，class 0x060100（ISA bridge），rev 2，header type 0x80
├── 内部子设备：
│   ├── MC146818RTC（RTC）
│   ├── APMState（APM 控制）
│   ├── ICH9LPCPMRegs（PM1/GPE0/SMI/TCO）
│   └── chip_config[16 KiB]（RCBA）
├── 实际配置空间（00:1f.0）
│   ├── 0x00 86 80 18 29 07 00 00 00 02 00 01 06 00 00 80 00
│   ├── 0x40 PMBASE = 0x0000_0601（base 0x600 + RTE bit0）
│   ├── 0x44 ACPI_CTRL = 0x80（ACPI_EN=1，SCI_IRQ_SEL=0 -> IRQ9）
│   ├── 0x60..0x63 PIRQA..D = 8A 8A 8B 8B
│   ├── 0x68..0x6B PIRQE..H = 8A 8A 8B 8B
│   ├── 0x82 = 0x05（COM1 + LPT 存在；QEMU ich9_lpc_machine_ready 写入）
│   └── 0xF0 RCBA = 0xFED1_C001（base 0xFED1_C000 + EN bit0）
├── 实际 Linux：
│   ├── PCI quirk 声明 [io 0x600-0x67f] claimed by ICH6 ACPI/GPIO/TCO
│   ├── "ACPI: PM: (supports S0 S3 S4 S5)"
│   └── "ACPI: Enabled 2 GPEs in block 00 to 3F"

ICH9 LPC 关键配置寄存器
0x40 PMBASE          bits[31:7] 基址（128 字节对齐），bit0 RTE
  └── 实际 0x601 -> PMBASE=0x600
0x44 ACPI_CTRL       bit7 ACPI_EN；bits[2:0] SCI_IRQ_SEL
  ├── 0=IRQ9，1=IRQ10，2=IRQ11，4=IRQ20，5=IRQ21
  └── 实际 0x80 -> ACPI_EN=1，SCI=IRQ9
0x60..0x63 PIRQA..D  每个字节：bit7 IRQEN，bits[3:0] PIRQ->PIC IRQ
0x68..0x6B PIRQE..H  同上
  └── 实际 0x8A=IRQ10，0x8B=IRQ11
0xF0 RCBA            bits[31:14] 基址，bit0 EN
  └── 实际 0xFED1_C001 -> RCBA=0xFED1_C000（16 KiB）
0xA0..0xA6 GEN_PMCON  SMI_LOCK 等电源管理配置

ICH9 PMBASE I/O 寄存器（PMBASE=0x600；ICH9_PMIO_*）
0x00 PM1_STS        16-bit PM1 状态（0x600..0x601）
  ├── bit0  TMR_STS（timer）
  ├── bit4  BM_STS（bus master）
  ├── bit5  GBL_STS（global lock）
  ├── bit8  PWRBTN_STS（power button）
  ├── bit9  SLPBTN_STS（sleep button）
  ├── bit10 RTC_STS（RTC）
  ├── bit14 PCIEXP_WAKE_STS
  └── bit15 WAK_STS
0x02 PM1_EN         16-bit PM1 使能（0x602..0x603）
  └── 与 PM1_STS 位对应
0x04 PM1_CNT        16-bit PM1 控制（0x604..0x605）
  ├── bit0  SCI_EN（ACPI 使能）
  ├── bit1  BM_RLD
  ├── bit2  GBL_RLD
  ├── bits[12:10] SLP_TYP（睡眠类型）
  └── bit13 SLP_EN（写 1 触发睡眠）
  └── 实际 S5：DSDT _S5 = {0,0,0,0} -> SLP_TYP=0，写 PM1_CNT |= 0x2000
0x08 PM1_TMR        32-bit ACPI PM Timer（0x608..0x60B；24-bit 计数）
0x20 GPE0_STS       8 字节 GPE0 状态（0x620..0x627）
  └── 实际 ACPI GPE0_BLK：0x620..0x62F，长度 16（STS 8 B + EN 8 B）
0x28 GPE0_EN        8 字节 GPE0 使能（0x628..0x62F）
0x30 SMI_EN         32-bit SMI 使能（0x630..0x633；APMC_EN bit5，SWSMI_EN bit6，TCO_EN bit13）
0x34 SMI_STS        32-bit SMI 状态（0x634..0x637）
0x60..0x7F TCO       32 字节 TCO 看门狗寄存器

ICH9 PM 行为（QEMU）
├── ich9_pmbase_sci_update：
│   ├── 仅当 ACPI_CTRL.ACPI_EN=1 时使能 PMBASE I/O region
│   ├── PMBASE 基址 = config[0x40] & 0xFF80
│   └── SCI GSI = ACPI_CTRL.SCI_IRQ_SEL 解码（实际 9）
├── SCI：ich9_set_sci -> sci_level -> qemu_set_irq(gsi[9])
├── S5：acpi_pm_cnt_write 检测 SLP_EN，SLP_TYP=0 -> qemu_system_shutdown_request
├── S3：SLP_TYP=1 -> qemu_system_suspend_request
├── S4：SLP_TYP=s4_val -> suspend disk + shutdown
├── ACPI_ENABLE：向 SMI_CMD(0xB2) 写 2；ACPI_DISABLE 写 3
└── 复位：FADT reset_reg SystemIO 0xCF9，reset_value=0x0F
    └── QEMU ich9_rst_cnt_write：val & 4 -> qemu_system_reset_request
```

### 5.6 其他 ISA 设备与端口

```text
ISA DMA（i8257，hw/dma/i8257.c）
├── DMA1：0x0000..0x001F，8-bit，通道 0..3
├── DMA2：0x00C0..0x00DF，16-bit，通道 4..7
├── 页寄存器：0x0080..0x008F
└── 本场景：无 ISA DMA 设备实际使用（软盘未创建，并口/串口未用 DMA）

x87 FPU 错误/清除
├── 端口 0x00F0..0x00FF（QEMU pc.c ioportF0_io_ops）
└── Linux /proc/ioports：00f0-00ff fpu

POST/杂项端口
├── 0x0080：QEMU ioport80_io_ops（POST 诊断端口；写入值记录）
├── 0x0092：port92（A20 gate / fast reset）
└── 0x0061：NMI status/control（PIT 通道 2 门控/扬声器）

实际 I/O 端口使用总结（L4）
├── 活跃：0x3F8 UART、0x510 fw_cfg、0x600..0x67F ACPI PM、0xCF8 PCI config
├── 中断活跃：PIC/IOAPIC、PIT/HPET、RTC、i8042、UART、SMBus、AHCI、virtio
└── 未绑定驱动：并口 LPT1；VGA 仅注册 vgaarb（无 DRM/fbdev/efifb，console=dummy）
```

## 6. Q35 PCIe/PCI 与 virtio 设备

### 6.1 Q35 PCIe 根复合体与 PCI 总线窗口

```text
Q35 主机桥/根总线（hw/pci-host/q35.c: q35_host_realize + q35_host_initfn）
├── 类型：TYPE_Q35_HOST_DEVICE（Q35PCIHost，父类 PCIExpressHost）
├── MCH 设备：TYPE_MCH_PCI_DEVICE，PCI 00:00.0（8086:29C0）
├── 根总线：pci_root_bus_new("pcie.0", ..., TYPE_PCIE_BUS)
├── 总线路径：0000:00（q35_host_root_bus_path 返回 "0000:00"）
├── 配置空间访问：
│   ├── I/O 0xCF8/0xCFC（pci_host_conf_le_ops / pci_host_data_le_ops）
│   └── ECAM：MCH PCIEXBAR=0xE000_0001 -> 0xE000_0000..0xEFFF_FFFF（256 MiB）
├── 32-bit PCI hole：range [below_4g_mem_size=0x2000_0000, IOAPIC-1=0xFEBF_FFFF]
│   └── 被 ECAM（0xE000_0000..0xEFFF_FFFF）与 ACPI _CRS 切分为：
│       ├── 0x2000_0000..0xDFFF_FFFF（3 GiB）
│       └── 0xF000_0000..0xFEBF_FFFF（0xEC00000）
├── 64-bit PCI hole：pci_hole64_size = 1<<35 = 32 GiB
│   └── 实际 OVMF/Linux 使用窗口：0xC0_0000_0000..0xC7_FFFF_FFFF（768..800 GiB）
└── 实际 Linux root bus 资源（dmesg）
    ├── [io  0x0000-0x0cf7 window]
    ├── [io  0x0d00-0xffff window]
    ├── [mem 0x000a0000-0x000bffff window]
    ├── [mem 0x20000000-0xdfffffff window]
    ├── [mem 0xf0000000-0xfebfffff window]
    ├── [mem 0xc000000000-0xc7ffffffff window]
    └── [bus 00-ff]
```

```text
Q35 PCIe 配置空间与地址计算
├── ECAM（Enhanced Configuration Access Mechanism）
│   ├── 基址：0xE000_0000（MCFG 表 + MCH PCIEXBAR）
│   ├── 长度：256 MiB（bus 0..255 × 1 MiB）
│   ├── 地址公式：base + (bus << 20) + (dev << 15) + (func << 12) + (offset & 0xFFF)
│   └── Linux：drivers/pci/ecam.c（pci_ecam_map_bus），drivers/acpi/pci_mcfg.c（MCFG 解析）
├── 传统机制 #1（0xCF8/0xCFC）
│   ├── 0xCF8：bit31=Enable，bits[23:16]=bus，bits[15:11]=dev，bits[10:8]=func，bits[7:0]=reg
│   └── 0xCFC：32-bit 配置数据
└── 实际 dmesg：
    ├── "PCI: ECAM [mem 0xe0000000-0xefffffff] (base 0xe0000000) for domain 0000 [bus 00-ff]"
    └── "PCI: Using configuration type 1 for base access"
```

### 6.2 实际 PCI 设备、BAR 与资源

```text
实际 PCI 设备列表（L4 /sys/bus/pci/devices，按 bus:dev.fn 排序）
00:00.0  8086:29C0  class 060000  Host bridge（Q35 MCH）
  ├── rev 0，header type 0x00，subsystem 1AF4:1100
  ├── BAR：无
  └── 配置：0x50=0x0010，0x60=0xE0000001，0x90..0x96=0，0x9C=0，0x9D=0x02，0x9E=0x38

00:01.0  1234:1111  class 030000  VGA compatible controller（QEMU std VGA）
  ├── rev 2，header type 0x00，subsystem 1AF4:1100
  ├── BAR0：0x8000_0000..0x80FF_FFFF（16 MiB，prefetchable，flags 0x42208）
  ├── BAR2：0x8104_3000..0x8104_3FFF（4 KiB，MMIO，flags 0x40200）
  ├── ROM：0xFFFF_0000..0xFFFF_FFFF（prefetchable，flags 0x46200）
  ├── ROM shadow：0x000C_0000..0x000D_FFFF（Linux dmesg）
  ├── 传统 I/O：0x3B0..0x3BF、0x3C0..0x3DF（VGA）、0x1CE/0x1CF（Bochs VBE）
  └── IRQ：无（VGA 无中断；sysfs irq=0）

00:02.0  1AF4:1001  class 010000  Mass storage controller（virtio-blk-pci，transitional）
  ├── rev 0，header type 0x00，subsystem 1AF4:0002
  ├── BAR0：I/O 0x6000..0x607F（128 B，legacy）
  ├── BAR1：0x8104_2000..0x8104_2FFF（4 KiB，modern cfg / MSI-X table/PBA）
  ├── BAR4：64-bit prefetch 0xC0_0000_0000..0xC0_0000_3FFF（16 KiB，modern）
  ├── MSI-X：cap @0x98，2 vectors；实际 IRQ 24/25（config/req.0）
  ├── INTx：config line=11，pin=1；sysfs irq=22（GSIG，未使用）
  └── 实际驱动：virtio-pci modern + virtio_blk -> virtio0 -> vda/vda2

00:03.0  1AF4:1000  class 020000  Network controller（virtio-net-pci，transitional）
  ├── rev 0，header type 0x00，subsystem 1AF4:0001
  ├── BAR0：I/O 0x60E0..0x60FF（32 B，legacy）
  ├── BAR1：0x8104_1000..0x8104_1FFF（4 KiB，modern cfg / MSI-X table/PBA）
  ├── BAR4：64-bit prefetch 0xC0_0000_4000..0xC0_0000_7FFF（16 KiB，modern）
  ├── ROM：0x2000_0000..0x2003_FFFF（256 KiB，prefetchable；option ROM）
  ├── MSI-X：cap @0x98，4 vectors；实际 IRQ 27/28/29（config/input/output）
  ├── INTx：config line=11，pin=1；sysfs irq=23（GSIH，未使用）
  └── 实际驱动：virtio-pci modern + virtio_net -> virtio1 -> enp0s3

00:1F.0  8086:2918  class 060100  ISA bridge（ICH9 LPC）
  ├── rev 2，header type 0x80，subsystem 1AF4:1100
  ├── BAR：无
  ├── 配置：0x40=0x00000601，0x44=0x80，0x60..0x63=8A8A8B8B，0x68..0x6B=8A8A8B8B，0x82=0x05，0xF0=0xFED1C001
  └── 无 MSI/MSI-X；IRQ line=0xFF

00:1F.2  8086:2922  class 010601  SATA controller（ICH9 AHCI）
  ├── rev 2，header type 0x80，subsystem 1AF4:1100
  ├── BAR4：I/O 0x60C0..0x60DF（32 B，IDP）
  ├── BAR5：0x8104_0000..0x8104_0FFF（4 KiB，AHCI MMIO）
  ├── MSI：cap @0x80，msg ctrl=0x0081（64-bit capable + enabled），addr=0xFEE0_0000，data=0x0023
  ├── SATA cap：@0xA8（PCI_CAP_ID_SATA=0x12），rev 0x10，BAR=(4+4)|(4<<4)
  ├── INTx：line=10，pin=1；sysfs irq=26（实际 MSI）
  └── 实际驱动：ahci -> 6 ports（ata1..ata6），ata3 QEMU DVD-ROM -> sr0

00:1F.3  8086:2930  class 0C0500  SMBus controller（ICH9 SMBus）
  ├── rev 2，header type 0x80，subsystem 1AF4:1100
  ├── BAR4：I/O 0x6080..0x60BF（64 B）
  ├── 配置：0x40 HOSTC = 0x01（HST_EN）
  ├── INTx：line=10，pin=1；实际 IRQ 16（GSIA）
  └── 实际驱动：i801_smbus -> i2c-0；SPD EEPROM 槽 0x50..0x57 未实例化
```

### 6.3 PCI 配置空间与 MSI/MSI-X 能力

```text
PCI 配置头（前 64 字节，所有设备通用）
0x00 u16 vendor_id；0x02 u16 device_id
0x04 u16 command；0x06 u16 status
  ├── command：I/O(0)、Mem(1)、BusMaster(2)、SpecialCycle(3)、MemWrInv(4)、
  │            VGA palette(5)、Parity(6)、Wait(7)、SERR(8)、FastB2B(9)、IntxDisable(10)
  └── status：CapList(4)、66MHz(5)、UDF(6)、FastB2B(7)、ParityErr(8)、DEVSEL(9:10)、
              SigTAbort(11)、RcvTAbort(12)、RcvMAbort(13)、SysErr(14)、DetParity(15)
0x08 u8 revision_id；0x09 u8 prog_if；0x0A u8 subclass；0x0B u8 class_code
0x0C u8 cache_line_size；0x0D u8 latency_timer；0x0E u8 header_type；0x0F u8 bist
0x10..0x24 BAR0..BAR5（每项 32-bit；64-bit BAR 占两项）
0x28 u32 cardbus_cis_ptr（本场景 0）
0x2C u16 subsystem_vendor；0x2E u16 subsystem_device
0x30 u32 expansion_rom_bar
0x34 u8 capability_pointer（0 表示无能力链）
0x35..0x3B 保留
0x3C u8 interrupt_line；0x3D u8 interrupt_pin；0x3E u8 min_gnt；0x3F u8 max_lat

实际关键配置字段
├── virtio-blk 00:02.0
│   ├── command=0x0407（I/O+Mem+BusMaster+IntxDisable），status=0x0010（CapList）
│   ├── BAR0=0x6001（I/O），BAR1=0x8104_2000，BAR4/5=0x0000_000C/0x0000_00C0 -> 0xC0_0000_0000
│   ├── subsystem=1AF4:0002，cap_ptr=0x98，interrupt_line=0x0B，pin=0x01
│   └── capability 链：0x98 -> 0x84 -> 0x70 -> 0x60 -> 0x50 -> 0x40 -> 0
├── virtio-net 00:03.0
│   ├── command=0x0407，status=0x0010
│   ├── BAR0=0x60E1（I/O），BAR1=0x8104_1000，BAR4/5=0x0000_400C/0x0000_00C0 -> 0xC0_0000_4000
│   ├── ROM=0xFFFC_0000（初始，0xFFFC0000..0xFFFFFFFF）；Linux 重新分配 0x2000_0000..0x2003_FFFF
│   ├── subsystem=1AF4:0001，cap_ptr=0x98，interrupt_line=0x0B，pin=0x01
│   └── capability 链：0x98 -> 0x84 -> 0x70 -> 0x60 -> 0x50 -> 0x40 -> 0
├── AHCI 00:1F.2
│   ├── command=0x0407，status=0x0010
│   ├── BAR4=0x60C1（I/O），BAR5=0x8104_0000
│   ├── cap_ptr=0x80；capability 链：0x80（MSI）-> 0xA8（SATA）-> 0
│   └── MSI msg_ctrl=0x0081，msg_addr=0xFEE0_0000，msg_data=0x0023
└── VGA 00:01.0：cap_ptr=0（无能力链），command=0x0007，BAR0=0x8000_0008（prefetch），BAR2=0x8104_3000
```

```text
MSI 能力结构（PCI_CAP_ID_MSI=0x05；AHCI @0x80）
0x00 u8 cap_id = 0x05
0x01 u8 next = 0xA8
0x02 u16 message_control
  ├── bit0 MSI Enable
  ├── bits[3:1] Multiple Message Capable
  ├── bits[6:4] Multiple Message Enable
  ├── bit7 64-bit Address Capable
  └── bit8 Per-Vector Masking Capable
0x04 u32 message_address_lo
0x08 u32 message_address_hi（64-bit capable 时）
0x0C u16 message_data
0x0E u16 mask_bits（per-vector masking 时）
0x10 u32 pending_bits
  └── 实际 AHCI：message_control=0x0081（enable + 64-bit capable），addr=0xFEE0_0000，data=0x0023

MSI-X 能力结构（PCI_CAP_ID_MSIX=0x11；virtio-blk/net @0x98）
0x00 u8 cap_id = 0x11
0x01 u8 next = 0x84
0x02 u16 message_control
  ├── bits[10:0] Table Size（N-1，实际 blk=1 -> 2 vectors；net=3 -> 4 vectors）
  ├── bit14 Mask All
  └── bit15 MSI-X Enable（实际 0x8001 / 0x8003）
0x04 u32 table_offset（BIR=bits[2:0]，offset=bits[31:3]）
  └── 实际 0x0000_0001：BIR=1（BAR1），offset=0
0x08 u32 pba_offset
  └── 实际 0x0000_0801：BIR=1（BAR1），offset=0x800
```

```text
MSI-X Table Entry（16 字节，位于 BAR1 + table_offset）
0x00 u64 msg_addr（APIC 地址，通常 0xFEE0_0000 | dest_apic_id<<12）
0x08 u32 msg_data（vector）
0x0C u32 vector_ctrl（bit0=Mask）
  ├── virtio-blk BAR1=0x8104_2000，table @0x8104_2000，PBA @0x8104_2800
  └── virtio-net BAR1=0x8104_1000，table @0x8104_1000，PBA @0x8104_1800

Linux MSI-X 分配（/proc/interrupts 实际）
├── virtio-blk（2 vectors）：
│   ├── vector 0 -> IRQ24，virtio0-config
│   └── vector 1 -> IRQ25，virtio0-req.0
├── virtio-net（4 vectors）：
│   ├── vector 0 -> IRQ27，virtio1-config
│   ├── vector 1 -> IRQ28，virtio1-input.0
│   ├── vector 2 -> IRQ29，virtio1-output.0
│   └── vector 3 -> 未使用
└── AHCI：MSI 1 vector -> IRQ26
```

### 6.4 标准 VGA（00:01.0，1234:1111）

```text
QEMU 模型（hw/display/vga-pci.c + hw/display/vga.c + hw/display/bochs-vbe.h）
├── 类型：TYPE_PCI_VGA（PCIVGAState，内含 VGACommonState）
├── PCI ID：1234:1111，class 030000，rev 2（qext 使能时 rev=2），subsystem 1AF4:1100
├── 属性：mmio=true、qext=true、edid=true（默认）
├── BAR0：VRAM（16 MiB，prefetchable），实际 0x8000_0000..0x80FF_FFFF
├── BAR2：MMIO（4 KiB，PCI_VGA_MMIO_SIZE=0x1000），实际 0x8104_3000..0x8104_3FFF
│   ├── +0x000..0x17F：EDID 区域（384 字节；qemu_edid_region_io）
│   ├── +0x400..0x41F：VGA I/O 端口重映射（0x3C0..0x3DF）
│   ├── +0x500..0x515：Bochs VBE 索引/数据（0x1CE/0x1CF 的 MMIO 映射）
│   └── +0x600..0x607：QEMU 扩展寄存器（size/byteorder）
│       ├── 0x600 PCI_VGA_QEXT_REG_SIZE：返回 8
│       └── 0x604 PCI_VGA_QEXT_REG_BYTEORDER：0x1E1E1E1E=LE，0xBEBEBEBE=BE
├── ROM：QEMU 加载 vgabios-stdvga.bin；ROM BAR 0xFFFF_0000..0xFFFF_FFFF；影子 0xC0000..0xDFFFF
├── 传统 I/O：0x3B0..0x3BF（MDA）、0x3C0..0x3DF（VGA）、0x1CE/0x1CF（Bochs VBE）
└── 实际 OVMF GOP：
    ├── screen_info.lfb_width=0x500（1280）
    ├── screen_info.lfb_height=0x320（800）
    ├── screen_info.lfb_depth=0x20（32 bpp）
    ├── screen_info.lfb_base=0x8000_0000（BAR0）
    ├── screen_info.lfb_size=0x3E8000（1280×800×4 = 4,096,000）
    ├── screen_info.lfb_linelength=0x1400（5120 B）
    ├── 像素格式：red 8@16、green 8@8、blue 8@0、reserved 8@24
    └── capabilities=0x1（VIDEO_CAPABILITY_SKIP_QUIRKS）
```

```text
Bochs VBE 寄存器（VBE_DISPI_INDEX，端口 0x1CE 索引 / 0x1CF 数据）
0x0 ID                  读：0xB0C0..0xB0C5；写选择版本
0x1 XRES                水平分辨率（最大 16000）
0x2 YRES                垂直分辨率（最大 12000）
0x3 BPP                 色深（最大 32）
0x4 ENABLE              bit0=ENABLED, bit1=GETCAPS, bit5=8BIT_DAC,
                        bit6=LFB_ENABLED, bit7=NOCLEARMEM
0x5 BANK                银行号
0x6 VIRT_WIDTH          虚拟宽度
0x7 VIRT_HEIGHT         虚拟高度（只读）
0x8 X_OFFSET            水平偏移
0x9 Y_OFFSET            垂直偏移
0xA VIDEO_MEMORY_64K    显存大小（只读，64 KiB 单位）

VGA 传统寄存器（端口 0x3C0..0x3DF）
├── 0x3C0 属性索引/数据；0x3C1 属性读
├── 0x3C2 输入状态 0（Misc Output 读）
├── 0x3C4/0x3C5 序列索引/数据
├── 0x3C6/0x3C7/0x3C8/0x3C9 DAC 掩码/读索引/写索引/数据
├── 0x3CA 特性控制读；0x3CC Misc Output 读
├── 0x3CE/0x3CF 图形索引/数据
├── 0x3D4/0x3D5 CRTC 索引/数据
└── 0x3DA 输入状态 1（垂直回扫/显示使能）
```

```text
VGA 在 L4 中的实际使用
├── OVMF GOP 用 VGA BAR0 作帧缓冲（1280×800×32），BGRT 图像 543×371 位于 0x1DD4E018
├── Linux 启动后：vgaarb 检测到 00:01.0（boot VGA），无 DRM/fbdev 绑定
│   └── dmesg "Console: colour dummy device 80x25"（console=ttyS0）
├── L4 启动命令 -display none 不显示窗口，但 VGA 设备仍存在
└── 若改为 -vga none，则 00:01.0 不存在，BdsDxe 的启动路径可能变化（窗口模式日志曾见 Pci(0x1,0x0)）
```

### 6.5 ICH9 AHCI（00:1F.2，8086:2922）

```text
QEMU 模型（hw/ide/ich.c + hw/ide/ahci.c + hw/ide/ahci-internal.h）
├── 类型：TYPE_ICH9_AHCI（AHCIPCIState，D31:F2）
├── PCI ID：8086:2922，class 010601（SATA AHCI 1.0），rev 2，header type 0x80
├── BAR4：I/O 0x60C0..0x60DF（IDP 索引数据端口，32 B）
├── BAR5：MMIO 0x8104_0000..0x8104_0FFF（AHCI_MEM_BAR_SIZE=0x1000）
├── MSI：cap @0x80，1 vector；SATA cap @0xA8
├── 端口数：6（d->ahci.ports=6）
├── 控制器寄存器（ahci_reg_init）：
│   ├── CAP = (ports-1) | (31<<8) | (1<<20) | NCQ | AHCI | 64
│   │   └── = 0xC014_1F05
│   ├── PI  = (1<<6)-1 = 0x3F（6/6 ports implemented）
│   ├── VS  = 0x0001_0000（AHCI 1.0）
│   └── GHC 复位后 = AHCI_EN（bit31）
├── 实际 dmesg：
│   ├── "ahci 0000:00:1f.2: AHCI vers 0001.0000, 32 command slots, 1.5 Gbps, SATA mode"
│   ├── "ahci 0000:00:1f.2: 6/6 ports implemented (port mask 0x3f)"
│   ├── "ahci 0000:00:1f.2: flags: 64bit ncq only"
│   ├── "ata1..ata6: SATA max UDMA/133 abar m4096@0x81040000 port 0x81040100..0x81040380 irq 26"
│   ├── "ata3.00: ATAPI: QEMU DVD-ROM, 2.5+, max UDMA/100"
│   ├── "ata3: SATA link up 1.5 Gbps (SStatus 113 SControl 300)"
│   └── "sr 2:0:0:0: [sr0] scsi3-mmc drive: 4x/4x cd/rw xa/form2 tray"
└── 实际使用：sr0 为 QEMU DVD-ROM；根盘是 virtio-blk（vda），不是 AHCI
```

```text
AHCI HBA 寄存器（BAR5 MMIO 偏移）
0x000 CAP    Host Capabilities（32-bit 只读）
  ├── [4:0]  NP（Number of Ports - 1）= 5
  ├── [5]    SXS（External SATA）= 0
  ├── [6]    EMS（Enclosure Management）= 0
  ├── [7]    CCC（Command Completion Coalescing）= 0
  ├── [12:8] NCS（Number of Command Slots - 1）= 31
  ├── [13]   PSS/PART（Partial State Capable）= 0
  ├── [14]   SSC（Slumber State Capable）= 0
  ├── [15]   PIO_MULTI（PIO Multiple DRQ）= 0
  ├── [16]   FBS（FIS-Based Switching）= 0
  ├── [17]   PMP（Port Multiplier）= 0
  ├── [18]   AHCI_ONLY = 1
  ├── [23:20] 速度支持（Gen1=1 -> 1.5 Gbps）
  ├── [24]   CLO（Command List Override）= 0
  ├── [25]   LED = 0
  ├── [26]   ALPM = 0
  ├── [27]   SSS = 0
  ├── [28]   MPS = 0
  ├── [29]   SNTF = 0
  ├── [30]   NCQ = 1
  └── [31]   64-bit Addressing（HOST_CAP_64）= 1
0x004 GHC    Global Host Control
  ├── [0]  HR（HBA Reset，自清）
  ├── [1]  IE（Global Interrupt Enable）
  ├── [31] AE（AHCI Enable）
0x008 IS     Interrupt Status（写 1 清）
0x00C PI     Ports Implemented（0x3F）
0x010 VS     Version（0x0001_0000）
0x014 CCC_CTL / 0x018 CCC_PORTS / 0x01C EM_LOC / 0x020 EM_CTL
0x024 CAP2 / 0x028 BOHC
0x100 + 0x80*n：Port n 寄存器（n=0..5）
  ├── 0x00 PxCLB    Command List Base Address（低 32）
  ├── 0x04 PxCLBU   Command List Base Address（高 32）
  ├── 0x08 PxFB     FIS Receive Base Address（低 32）
  ├── 0x0C PxFBU    FIS Receive Base Address（高 32）
  ├── 0x10 PxIS     Port Interrupt Status
  │   ├── bit0 D2H_REG_FIS；bit1 PIOS_FIS；bit2 DMAS_FIS；bit3 SDB_FIS
  │   ├── bit4 UNK_FIS；bit5 SG_DONE；bit6 CONNECT；bit7 DEV_ILCK
  │   ├── bit22 PHYRDY；bit23 BAD_PMP；bit24 OVERFLOW
  │   ├── bit26 IF_NONFATAL；bit27 IF_ERR；bit28 HBUS_DATA_ERR
  │   ├── bit29 HBUS_ERR；bit30 TF_ERR；bit31 COLD_PRES
  ├── 0x14 PxIE     Port Interrupt Enable（位定义同 PxIS）
  ├── 0x18 PxCMD    Port Command
  │   ├── bit0 ST（Start）
  │   ├── bit1 SUD（Spin-Up Device）
  │   ├── bit2 POD（Power On Device）
  │   ├── bit3 CLO（Command List Override）
  │   ├── bit4 FRE（FIS Receive Enable）
  │   ├── bit14 FR（FIS Receive Running，只读）
  │   ├── bit15 CR（Command List Running，只读）
  │   ├── bit24 ATAPI（ATAPI device）
  │   └── [31:28] ICC（Interface Communication Control：1=Active,2=Partial,6=Slumber）
  ├── 0x20 PxTFD    Task File Data（bit7 BSY，bit3 DRQ，bit0 ERR）
  ├── 0x24 PxSIG    Device Signature（CDROM=0xEB140101，DISK=0x00000101）
  ├── 0x28 PxSSTS   SATA SStatus（DET/SPD/IPM）
  ├── 0x2C PxSCTL   SATA SControl
  ├── 0x30 PxSERR   SATA SError
  ├── 0x34 PxSACT   SATA SActive
  ├── 0x38 PxCI     Command Issue（32-bit，每位对应一个 command slot）
  ├── 0x3C PxSNTF   SNotification
  ├── 0x40 PxFBS    FIS-Based Switching
  └── 0x44 PxDEVSLP Device Sleep
```

```text
AHCI 命令列表/命令表（DMA 结构）
├── 命令列表：32 项 × 32 B = 1024 B（AHCI_CMD_SLOT_SZ），PxCLB 指向
│   └── struct ahci_cmd_hdr（32 B）：
│       ├── u16 opts（CFL bits[4:0], ATAPI bit5, WRITE bit6, PREFETCH bit7,
│       │             RESET bit8, CLEAR_BUSY bit10, PMP bits[15:12]）
│       ├── u16 prdtl（PRDT 项数）
│       ├── u32 prdbc（已传输字节）
│       ├── u32 ctba（Command Table 基址低）
│       ├── u32 ctbau（高）
│       └── u32 reserved[4]
├── 命令表：AHCI_CMD_TBL_HDR_SZ=0x80 + AHCI_MAX_SG(168)×16 = 0xB00（每 slot）
│   ├── CFIS（Command FIS，64 B）
│   ├── ACMD（ATAPI Command，16 B，偏移 0x40）
│   └── PRDT（Physical Region Descriptor Table，每项 16 B）
│       ├── u64 dba（数据基址）
│       ├── u32 dbc（字节数，bit0=中断）
│       └── u32 reserved
└── FIS 接收缓冲：256 B（AHCI_RX_FIS_SZ），PxFB 指向
    ├── 0x00 DSFIS（DMA Setup FIS）
    ├── 0x20 PSFIS（PIO Setup FIS）
    ├── 0x40 RFIS（Register D2H FIS）
    ├── 0x58 SDBFIS（Set Device Bits FIS）
    └── 0x60 UFIS（Unknown FIS）
```

### 6.6 ICH9 SMBus（00:1F.3，8086:2930）

```text
QEMU 模型（hw/i2c/smbus_ich9.c + hw/i2c/pm_smbus.c）
├── 类型：TYPE_ICH9_SMB_DEVICE（ICH9SMBState，D31:F3）
├── PCI ID：8086:2930，class 0C0500（SMBus），rev 2，header type 0x80
├── BAR4：I/O 0x6080..0x60BF（64 B；pm_smbus_init 映射 64 字节）
├── HOSTC（config 0x40）：bit0 HST_EN，bit1 SMB_SMI_EN，bit2 I2C_EN，bit3 SSRESET
│   └── 实际 HOSTC=0x01（HST_EN=1），Linux i801_smbus 使能
├── IRQ：INTx pin 1，line=10；实际 Linux 映射 GSI 16 -> IRQ16
├── I2C 总线：i2c-0；SPD EEPROM 槽：0x50..0x57（8 × 256 B，QEMU smbus_eeprom_init）
├── 实际 dmesg：
│   ├── "i801_smbus 0000:00:1f.3: Enabling SMBus device"
│   ├── "i801_smbus 0000:00:1f.3: SMBus using PCI interrupt"
│   └── "i2c i2c-0: Memory type 0x07 not supported yet, not instantiating SPD"
└── 实际 /proc/interrupts：16: IO-APIC 16-fasteoi i801_smbus

ICH9 SMBus I/O 寄存器（BAR4 偏移；pm_smbus.c）
0x00 SMBHSTSTS   Host Status
  ├── bit0 HOST_BUSY；bit1 INTR；bit2 DEV_ERR；bit3 BUS_ERR
  ├── bit4 FAILED；bit5 SMBALERT；bit6 INUSE_STS；bit7 BYTE_DONE
0x02 SMBHSTCNT   Host Control
  ├── bit0 INTREN；bit1 KILL；bit5 LAST_BYTE；bit6 START；bit7 PEC_EN
  └── bits[4:2] protocol：0=QUICK,1=BYTE,2=BYTE_DATA,3=WORD_DATA,
                          4=PROC_CALL,5=BLOCK_DATA,6=I2C_BLOCK_READ
0x03 SMBHSTCMD   Command
0x04 SMBHSTADD   Transmit Slave Address（bit0=R/W）
0x05 SMBHSTDAT0  Data 0
0x06 SMBHSTDAT1  Data 1
0x07 SMBBLKDAT   Block Data
0x0D SMBAUXCTL   Auxiliary Control（bit0=PEC, bit1=BLK）

Linux i801 驱动（drivers/i2c/busses/i2c-i801.c）
├── PCI ID 8086:2930（ICH9）
├── 写 HOSTC.HST_EN 使能 SMBus I/O
├── 通过 HST_STS/HST_CNT/HST_ADD/HST_CMD/HST_D0/D1 完成事务
└── 读 SPD（0x50..0x57）失败/不支持（Memory type 0x07）
```

### 6.7 virtio-pci 传输层（virtio-blk / virtio-net）

```text
设备与 PCI ID（include/uapi/linux/virtio_ids.h / virtio_pci.h）
├── 00:02.0：1AF4:1001（virtio-blk-pci，transitional；subsystem 1AF4:0002）
├── 00:03.0：1AF4:1000（virtio-net-pci，transitional；subsystem 1AF4:0001）
└── 实际 Linux 选择 modern 传输（/proc/iomem 显示 virtio-pci-modern）

BAR 布局（两个设备相同）
├── BAR0（I/O，legacy）：virtio-blk 0x6000..0x607F；virtio-net 0x60E0..0x60FF
├── BAR1（MMIO 4 KiB）：MSI-X table/PBA（BIR=1，table offset 0，PBA offset 0x800）
└── BAR4（64-bit prefetch，16 KiB）：
    ├── +0x0000..+0x0FFF COMMON_CFG（common configuration）
    ├── +0x1000..+0x1FFF ISR_CFG（interrupt status，读清）
    ├── +0x2000..+0x2FFF DEVICE_CFG（设备特定配置）
    └── +0x3000..+0x3FFF NOTIFY_CFG（队列通知，notify_off_multiplier=4）

实际 PCI capability 链（原始字节）
├── virtio-blk 00:02.0（cap_ptr=0x98）
│   ├── 0x98 MSI-X：11 84 01 80 01 00 00 00 01 08 00 00 00 00 00 00
│   │   └── msg_ctrl=0x8001（2 vectors），table BIR=1/off=0，PBA BIR=1/off=0x800
│   ├── 0x84 PCI_CFG：09 70 14 05 00 00 00 00 00 00 00 00 00 00 00 00
│   ├── 0x70 NOTIFY：09 60 14 02 04 00 00 00 00 30 00 00 00 10 00 00
│   │   └── +0x80：04 00 00 00（notify_off_multiplier=4）
│   ├── 0x60 DEVICE：09 50 10 04 04 00 00 00 00 20 00 00 00 10 00 00
│   ├── 0x50 ISR：09 40 10 03 04 00 00 00 00 10 00 00 00 10 00 00
│   └── 0x40 COMMON：09 00 10 01 04 00 00 00 00 00 00 00 00 10 00 00
└── virtio-net 00:03.0（cap_ptr=0x98）
    ├── 0x98 MSI-X：11 84 03 80 01 00 00 00 01 08 00 00 00 00 00 00
    │   └── msg_ctrl=0x8003（4 vectors）
    ├── 0x84 PCI_CFG / 0x70 NOTIFY / 0x60 DEVICE / 0x50 ISR / 0x40 COMMON
    │   └── 与 virtio-blk 相同（BAR4 各子区偏移一致）
    └── 区别：BAR0=0x60E0（32 B），BAR1=0x8104_1000，BAR4=0xC0_0000_4000

struct virtio_pci_cap（PCI capability，16 字节）
├── u8 cap_vndr = 0x09（PCI_CAP_ID_VNDR）
├── u8 cap_next
├── u8 cap_len = 0x10（NOTIFY/PCI_CFG 为 0x14，多 4 字节 notify_off_multiplier/pci_cfg_data）
├── u8 cfg_type（1=COMMON,2=NOTIFY,3=ISR,4=DEVICE,5=PCI_CFG）
├── u8 bar（0..5）
├── u8 id
├── u8 padding[2]
├── le32 offset（BAR 内偏移）
└── le32 length（区域长度）

struct virtio_pci_notify_cap（NOTIFY 扩展，20 字节）
└── le32 notify_off_multiplier（实际 4）
    └── notify 地址 = BAR4 + 0x3000 + queue_notify_off * 4

struct virtio_pci_common_cfg（COMMON_CFG，小端）
0x00 le32 device_feature_select
0x04 le32 device_feature
0x08 le32 guest_feature_select
0x0C le32 guest_feature
0x10 le16 msix_config
0x12 le16 num_queues
0x14 u8   device_status
0x15 u8   config_generation
0x16 le16 queue_select
0x18 le16 queue_size
0x1A le16 queue_msix_vector
0x1C le16 queue_enable
0x1E le16 queue_notify_off
0x20 le32 queue_desc_lo
0x24 le32 queue_desc_hi
0x28 le32 queue_avail_lo
0x2C le32 queue_avail_hi
0x30 le32 queue_used_lo
0x34 le32 queue_used_hi
0x38 le16 queue_notify_data
0x3A le16 queue_reset
0x3C le16 admin_queue_index
0x3E le16 admin_queue_num

设备状态位（VIRTIO_CONFIG_S_*）
0x01 ACKNOWLEDGE
0x02 DRIVER
0x04 DRIVER_OK
0x08 FEATURES_OK
0x40 DEVICE_NEEDS_RESET
0x80 FAILED

Linux modern 初始化流程（drivers/virtio/virtio_pci_modern.c）
├── virtio_pci_modern_probe()：扫描 PCI vendor caps，映射 common/isr/device/notify
├── 复位：device_status = 0
├── 写 ACKNOWLEDGE -> DRIVER
├── 读 device_feature（两个 32-bit 窗口）并协商 guest_feature
├── 写 FEATURES_OK，回读确认
├── 配置 MSI-X：
│   ├── msix_config = vector 0
│   ├── 每个队列 queue_msix_vector = vector n
│   └── 写 MSI-X table entry（msg_addr=0xFEE0_0000, msg_data=vector）
├── 对每个队列：
│   ├── queue_select = i
│   ├── queue_size = 读回/协商
│   ├── queue_desc/avail/used = DMA 物理地址
│   ├── queue_msix_vector = 向量号
│   ├── queue_enable = 1
│   └── queue_notify_off 读回
├── 写 DRIVER_OK
└── notify：向 BAR4 + 0x3000 + notify_off*4 写队列索引

legacy 兼容寄存器（BAR0；实际未使用）
0x00 VIRTIO_PCI_HOST_FEATURES
0x04 VIRTIO_PCI_GUEST_FEATURES
0x08 VIRTIO_PCI_QUEUE_PFN
0x0C VIRTIO_PCI_QUEUE_NUM
0x0E VIRTIO_PCI_QUEUE_SEL
0x10 VIRTIO_PCI_QUEUE_NOTIFY
0x12 VIRTIO_PCI_STATUS
0x13 VIRTIO_PCI_ISR
0x14 VIRTIO_PCI_CONFIG（无 MSI-X）
0x18 VIRTIO_PCI_CONFIG（有 MSI-X）
```

### 6.8 virtqueue（split ring）数据结构

```text
struct vring_desc（16 字节，16 字节对齐）
0x00 le64 addr       guest 物理地址
0x08 le32 len        缓冲区长度
0x0C le16 flags
  ├── bit0 NEXT
  ├── bit1 WRITE
  └── bit2 INDIRECT
0x0E le16 next       下一个描述符索引（NEXT=1 时有效）

struct vring_avail（2 字节对齐）
0x00 le16 flags      bit0=NO_INTERRUPT
0x02 le16 idx        驱动写入的可用索引（自由运行）
0x04 le16 ring[num]  描述符链头索引
  └── 可选 used_event（VIRTIO_RING_F_EVENT_IDX）位于 ring[num]

struct vring_used_elem（8 字节，4 字节对齐）
0x00 le32 id         描述符链头索引
0x04 le32 len        设备写入的总长度

struct vring_used（4 字节对齐）
0x00 le16 flags      bit0=NO_NOTIFY
0x02 le16 idx        设备写入的已用索引
0x04 vring_used_elem ring[num]
  └── 可选 avail_event 位于 ring[num]

环形布局（vring_init / vring_size）
├── desc[num]：num * 16 B
├── avail：2 + 2 + 2*num + 2（可选）
├── 对齐到 align（通常 4096）
└── used：2 + 2 + 8*num + 2（可选）
    ├── virtio-blk：queue_size=256（QEMU 默认），1 个请求队列
    └── virtio-net：RX/TX queue_size=256（QEMU 默认），control queue=64
```

### 6.9 virtio-blk 设备（00:02.0）

```text
QEMU 模型（hw/block/virtio-blk.c + hw/virtio/virtio-pci.c）
├── 类型：TYPE_VIRTIO_BLK_PCI（transitional）
├── PCI ID：1AF4:1001，subsystem 1AF4:0002
├── 后端：-drive if=none,id=vd0,file=lfs-x86_64-disk.img,format=raw,snapshot=on
├── 队列：1 个请求队列（QEMU 默认 VIRTIO_BLK_AUTO_NUM_QUEUES -> 1）
├── MSI-X：2 vectors（config + req.0）
└── 实际 Linux：
    ├── "virtio_blk virtio0: 1/0/0 default/read/poll queues"
    ├── "virtio_blk virtio0: [vda] 8525824 512-byte logical blocks (4.37 GB/4.07 GiB)"
    ├── " vda: vda1 vda2"
    └── /proc/interrupts：IRQ24 virtio0-config，IRQ25 virtio0-req.0

struct virtio_blk_config（DEVICE_CFG，小端）
0x00 le64 capacity                扇区数（512 B）
0x08 le32 size_max                最大段大小（若 SIZE_MAX）
0x0C le32 seg_max                 最大段数（若 SEG_MAX）
0x10 le16 geometry.cylinders
0x12 u8   geometry.heads
0x13 u8   geometry.sectors
0x14 le32 blk_size                逻辑块大小（若 BLK_SIZE）
0x18 u8   physical_block_exp      若 TOPOLOGY
0x19 u8   alignment_offset
0x1A le16 min_io_size
0x1C le32 opt_io_size
0x20 u8   wce                     若 CONFIG_WCE
0x21 u8   unused
0x22 le16 num_queues              若 MQ
0x24 le32 max_discard_sectors     若 DISCARD
0x28 le32 max_discard_seg
0x2C le32 discard_sector_alignment
0x30 le32 max_write_zeroes_sectors 若 WRITE_ZEROES
0x34 le32 max_write_zeroes_seg
0x38 u8   write_zeroes_may_unmap
0x39 u8   unused1[3]
0x3C le32 max_secure_erase_sectors 若 SECURE_ERASE
0x40 le32 max_secure_erase_seg
0x44 le32 secure_erase_sector_alignment

本场景实际/默认值
├── capacity = 8,525,824（0x0082_1800）扇区 = 4,365,221,888 B
├── blk_size = 512
├── num_queues = 1
├── queue_size = 256（QEMU 默认）
├── seg_max = queue_size - 2 = 254（seg_max_adjust=true）
├── size_max = 0
├── geometry：默认 0/0/0（未配置 CHS）
└── wce：由后端写缓存决定（blk_enable_write_cache）

请求结构（split ring 典型 3 个描述符）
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

Linux 驱动（drivers/block/virtio_blk.c）
├── virtblk_probe()：读 capacity/blk_size/num_queues，注册 gendisk
├── 每个请求：virtblk_req（outhdr + sg + status）
├── virtqueue_add_sgs() -> notify
├── 中断（MSI-X vector 1）-> 完成 used ring -> blk_mq_end_request
└── 根盘 /dev/vda2 由 ext4 挂载（UUID 5b1e7a3c-...）
```

### 6.10 virtio-net 设备（00:03.0）

```text
QEMU 模型（hw/net/virtio-net.c + hw/virtio/virtio-pci.c）
├── 类型：TYPE_VIRTIO_NET_PCI（transitional）
├── PCI ID：1AF4:1000，subsystem 1AF4:0001
├── 后端：-netdev user,id=n0（SLIRP 用户态网络）
├── 队列：RX/TX（+ control）；QEMU 默认 max_virtqueue_pairs=1
├── MSI-X：4 vectors（config + input.0 + output.0 + 未用）
├── 默认 MAC：52:54:00:12:34:56（QEMU qemu_macaddr_default_if_unset）
├── 实际 Linux：
│   ├── "virtio_net virtio1 enp0s3: renamed from eth0"
│   ├── /proc/interrupts：IRQ27 virtio1-config，IRQ28 virtio1-input.0，IRQ29 virtio1-output.0
│   └── systemd-networkd 10-eth0.network（10.0.2.15/24，网关 10.0.2.2）
└── option ROM：0x2000_0000..0x2003_FFFF（256 KiB，setup_data SETUP_PCI 记录 0x27200 字节）

struct virtio_net_config（DEVICE_CFG，小端）
0x00 u8[6] mac                     MAC 地址
0x06 le16 status                   VIRTIO_NET_S_LINK_UP=1, ANNOUNCE=2
0x08 le16 max_virtqueue_pairs
0x0A le16 mtu                      （若 MTU）
0x0C le32 speed                    （若 SPEED_DUPLEX）
0x10 u8   duplex
0x11 u8   rss_max_key_size
0x12 le16 rss_max_indirection_table_length
0x14 le32 supported_hash_types

本场景实际/默认值
├── mac = 52:54:00:12:34:56
├── status = VIRTIO_NET_S_LINK_UP（1）
├── max_virtqueue_pairs = 1
├── mtu = 1500
└── 队列：RX 256、TX 256、control 64（QEMU 默认）

struct virtio_net_hdr（12 字节，默认无 VIRTIO_NET_F_MRG_RXBUF 时）
0x00 u8  flags
  ├── VIRTIO_NET_HDR_F_NEEDS_CSUM=1
  ├── VIRTIO_NET_HDR_F_DATA_VALID=2
  └── VIRTIO_NET_HDR_F_RSC_INFO=4
0x01 u8  gso_type
  ├── VIRTIO_NET_HDR_GSO_NONE=0
  ├── VIRTIO_NET_HDR_GSO_TCPV4=1
  ├── VIRTIO_NET_HDR_GSO_UDP=3
  ├── VIRTIO_NET_HDR_GSO_TCPV6=4
  └── VIRTIO_NET_HDR_GSO_ECN=0x80
0x02 le16 hdr_len
0x04 le16 gso_size
0x06 le16 csum_start
0x08 le16 csum_offset
0x0A le16 num_buffers（仅 MRG_RXBUF）

Linux 驱动（drivers/net/virtio_net.c）
├── virtnet_probe()：读 MAC/status/mtu，注册 net_device
├── 启用 MSI-X：config/input/output 三个向量
├── RX：填充 receive buffers -> used ring -> napi
├── TX：skb -> sg -> virtqueue_add_sgs -> notify
└── 实际 enp0s3 由 systemd-networkd 配置为 10.0.2.15/24
```

### 6.11 未实例化/其他 PCI 设备说明

```text
未实例化设备（L4 实际）
├── USB UHCI/EHCI（Q35 默认 machine_usb=false；无 00:1D.x）
├── e1000e（Q35 default_nic，但命令行已提供 virtio-net-pci，未创建 e1000e）
├── IDE/ATA（Q35 使用 ICH9 AHCI，无 PIIX IDE）
├── 软盘控制器（no_floppy=1，无 0x3F0..0x3F7）
├── 声卡/TPM/IOMMU/NVDIMM/CXL/SGX（未配置）
└── 第二个/第三个 PCI NIC、VGA 第二个显示器等（未配置）

已存在但 L4 未绑定驱动的设备
├── VGA 00:01.0：vgaarb 注册，无 DRM/fbdev（console=dummy/ttyS0）
├── 并口 LPT1：ACPI PNP0400 存在，无 parport_pc 驱动
├── COM2..COM4：serial8250 平台占位，无实际 chardev
└── SPD EEPROM：SMBus i2c-0 上 0x50..0x57，无 SPD 数据
```

## 7. 引导协议与固件表结构

### 7.1 Linux x86 bzImage 与 setup_header（实际文件）

```text
文件：build/targets/x86_64/lfs/boot/bzImage-7.1.8
├── 大小：15,565,824 B（0xED8400）
├── SHA256：6c98d5430b4409f04d395f0a5fca5338da8db72f53bc4c9fe50e2a507b2121d1
├── 构建：Linux 7.1.8，x86_64_defconfig + CONFIG_EFI_STUB=y + CONFIG_EFI_MIXED=y
└── 组成：setup（0x5000）+ 压缩内核（PE/COFF + .compat + .text + .data）

setup_header（位于 0x1F1，即 boot sector 内偏移 0x1F1）
字段                    偏移     实际值          说明
─────────────────────────────────────────────────────────────────────────────
setup_sects             0x1F1    0x27（39）      setup 区 = (39+1)*512 = 0x5000
root_flags              0x1F2    0x0001          ROOT_RDONLY
syssize                 0x1F4    0x000ED340      ZO__edata/16（16 字节段落数）
ram_size                0x1F8    0x0000          废弃
vid_mode                0x1FA    0xFFFF          SVGA_MODE
root_dev                0x1FC    0x0000          默认 0/0
boot_flag               0x1FE    0xAA55          引导扇区签名
jump                    0x200    0x6AEB          短跳转（jump to start_of_setup）
header                  0x202    "HdrS"          setup header 魔数
version                 0x206    0x020F          boot protocol 2.15
realmode_swtch          0x208    0x00000000
start_sys_seg           0x20C    0x1000          SYSSEG（废弃）
kernel_version          0x20E    17088           kernel_version - 512 偏移
type_of_loader          0x210    0x00            （EFI stub 运行时置 0x21）
loadflags               0x211    0x01            LOADED_HIGH
setup_move_size         0x212    0x8000
code32_start            0x214    0x0010_0000     1 MiB（32-bit 入口）
ramdisk_image           0x218    0x0000_0000
ramdisk_size            0x21C    0x0000_0000
bootsect_kludge         0x220    0x0000_0000
heap_end_ptr            0x224    0x5BA0
ext_loader_ver          0x226    0x00
ext_loader_type         0x227    0x00
cmd_line_ptr            0x228    0x0000_0000     由 bootloader 填写
initrd_addr_max         0x22C    0x7FFF_FFFF
kernel_alignment        0x230    0x0020_0000     2 MiB
relocatable_kernel      0x234    0x01
min_alignment           0x235    0x15（21）      2 MiB 对齐
xloadflags              0x236    0x007F          KERNEL_64 | CAN_BE_LOADED_ABOVE_4G |
                                                  EFI_HANDOVER_32/64 | KERNEL_INFO 等
cmdline_size            0x238    0x0000_07FF     2047 字节
hardware_subarch        0x23C    0x0000_0000     X86_SUBARCH_PC
hardware_subarch_data   0x240    0x0
payload_offset          0x248    0x0000_02C4     压缩数据在文件中的偏移
payload_length          0x24C    0x00EC_28E7     压缩数据长度
setup_data              0x250    0x0
pref_address            0x258    0x0100_0000     16 MiB（首选物理地址）
init_size               0x260    0x02D9_E000     约 45.6 MiB（解压所需连续空间）
handover_offset         0x264    0x00ED_0650     EFI handover 入口偏移
kernel_info_offset      0x268    0x00ED_1920     kernel_info 结构偏移
sentinel                0x1EF    0xFF            兼容哨兵
```

```text
bzImage 的 PE/COFF 头（arch/x86/boot/header.S）
├── e_lfanew（0x3C）= 0x40
├── PE 签名（0x40）= "PE\0\0"
├── COFF header
│   ├── Machine = 0x8664（IMAGE_FILE_MACHINE_AMD64）
│   ├── NumberOfSections = 4
│   ├── TimeDateStamp = 0
│   ├── PointerToSymbolTable = 0
│   ├── NumberOfSymbols = 1
│   ├── SizeOfOptionalHeader = 0xF0（160）
│   └── Characteristics = 0x0206（EXECUTABLE_IMAGE|DEBUG_STRIPPED|LINE_NUMS_STRIPPED）
├── Optional header（PE32+，magic 0x020B）
│   ├── MajorLinkerVersion=2，MinorLinkerVersion=0x14
│   ├── SizeOfCode = ZO__data
│   ├── SizeOfInitializedData = ZO__end - ZO__data
│   ├── AddressOfEntryPoint = 0x00ED_099E（= setup_size 0x5000 + ZO_efi_pe_entry）
│   ├── BaseOfCode = 0x0000_5000（setup_size）
│   ├── ImageBase = 0
│   ├── SectionAlignment = 0x1000（salign）
│   ├── FileAlignment = 0x200（falign）
│   ├── MajorImageVersion / MinorImageVersion = Linux EFI stub 版本
│   ├── Subsystem = 10（IMAGE_SUBSYSTEM_EFI_APPLICATION）
│   ├── DllCharacteristics = 0x0100（NX_COMPAT）
│   ├── SizeOfImage = setup_size + ZO__end
│   ├── SizeOfHeaders = salign
│   └── NumberOfRvaAndSizes = 0
└── Section table（4 项）
    ├── .setup：VirtualAddress=0x1000，VirtualSize=0x3000，RawPtr=0x1000，RawSize=0x3000
    ├── .compat：VirtualAddress=0x4000，VirtualSize=0x1000，RawPtr=0x4000，RawSize=0x1000
    │   └── IA-32 兼容入口（CONFIG_EFI_MIXED）：
    │       ├── Version=1，Size=8，Machine=0x014C（I386）
    │       └── Entrypoint = setup_size + ZO_efi32_pe_entry
    ├── .text：VirtualAddress=0x5000，VirtualSize=0xED3000，RawPtr=0x5000，RawSize=0xED3000
    │   └── 压缩内核 + EFI stub 代码（含 efi_pe_entry / efi_stub_entry）
    └── .data：VirtualAddress=0xED8000，VirtualSize=0x42000，RawPtr=0xED8000，RawSize=0x400
        └── 压缩内核数据/BSS（文件仅存 0x400 字节）
```

```text
bzImage 启动路径（实际 GRUB x86_64-efi）
├── GRUB 读取 /boot/bzImage-7.1.8（ext4 p2）
├── grub_arch_efi_linux_load_image_header：识别 PE/COFF 头
│   └── 日志字符串："UEFI stub kernel: PE/COFF header @ %08x"
├── grub_efi_load_image：按 PE/COFF 加载映像到内存
├── grub_efi_start_image：跳转到 AddressOfEntryPoint = 0xED099E
│   └── 即 setup_size(0x5000) + ZO_efi_pe_entry -> efi_pe_entry
└── 说明：EFI handover 入口 handover_offset=0xED0650 仍存在，
    但 GRUB 的 linux 命令实际走 LoadImage/StartImage（PE 入口），不走 handover。
```

### 7.2 PE/COFF 与 Linux x86 EFI stub

```text
EFI stub 源码（drivers/firmware/efi/libstub/x86-stub.c）
├── efi_pe_entry(handle, sys_table_arg)（约 1047 行）
│   └── 调用 efi_stub_entry(handle, sys_table_arg, NULL)
├── efi_handover_entry(handle, sys_table_arg, boot_params)（约 1054 行）
│   ├── memset(_bss, 0, _ebss - _bss)
│   └── efi_stub_entry(handle, sys_table_arg, boot_params)
├── efi_stub_entry(handle, sys_table_arg, boot_params)（约 912 行）
│   ├── 校验 EFI_SYSTEM_TABLE_SIGNATURE
│   ├── 若 boot_params == NULL：efi_allocate_bootparams(handle, &boot_params)
│   ├── parse_options(cmdline)（来自 LoadOptions 或 boot_params.hdr.cmd_line_ptr）
│   ├── efi_setup_5level_paging()
│   ├── efi_decompress_kernel(&kernel_entry, boot_params)
│   ├── efi_load_initrd(...)
│   ├── efi_get_secureboot() -> boot_params->secure_boot
│   ├── efi_enable_reset_attack_mitigation()
│   ├── efi_random_get_seed()
│   ├── efi_retrieve_eventlog()
│   ├── setup_graphics(boot_params)（GOP -> screen_info/edid_info）
│   ├── setup_efi_pci(boot_params)（option ROM -> SETUP_PCI setup_data）
│   ├── setup_quirks(boot_params)
│   ├── setup_unaccepted_memory()
│   ├── exit_boot(boot_params, handle)
│   │   ├── allocate_e820（必要时分配 SETUP_E820_EXT）
│   │   ├── efi_exit_boot_services(handle, &priv, exit_boot_func)
│   │   │   └── exit_boot_func 填 efi_info（EL64/systab/desc_size/desc_ver/memmap/memmap_size）
│   │   ├── boot_params->alt_mem_k = 32 * 1024
│   │   └── setup_e820(boot_params, e820ext, e820ext_size)
│   ├── sev_enable(boot_params)
│   ├── efi_5level_switch()
│   └── enter_kernel(kernel_entry, boot_params)
│       └── asm("jmp *%0" :: "r"(kernel_addr), "S"(boot_params))
└── efi_allocate_bootparams(handle, &bp)（约 507 行）
    ├── HandleProtocol(handle, LOADED_IMAGE_PROTOCOL_GUID, &image)
    ├── efi_allocate_pages(PARAM_SIZE=4096, &alloc, ULONG_MAX)
    ├── memset(boot_params, 0, 4096)
    ├── hdr->root_flags = 1
    ├── hdr->vid_mode = 0xFFFF
    ├── hdr->type_of_loader = 0x21
    ├── hdr->initrd_addr_max = INT_MAX
    ├── efi_convert_cmdline(image) -> cmdline_ptr
    ├── hdr->cmd_line_ptr = cmdline_ptr 低 32 位
    └── boot_params->ext_cmd_line_ptr = cmdline_ptr 高 32 位
```

```text
实际 boot_params（/sys/kernel/boot_params/data，4096 B 中前 0x480 有内容）
├── /sys/kernel/boot_params/version = 0x0000
│   └── 原因：EFI stub 构造的 boot_params 是清零的 4 KiB 缓冲，
│       hdr.version 未从 bzImage setup_header 复制（仅设置内核实际关心的字段）
├── screen_info（0x000..0x03F，64 字节）
│   ├── orig_video_isVGA = 0x70（VIDEO_TYPE_EFI）
│   ├── lfb_width = 0x0500（1280）
│   ├── lfb_height = 0x0320（800）
│   ├── lfb_depth = 0x0020（32 bpp）
│   ├── lfb_base = 0x8000_0000（VGA BAR0）
│   ├── lfb_size = 0x003E_8000（4,096,000 B = 1280×800×4）
│   ├── lfb_linelength = 0x1400（5120 B）
│   ├── red_size=8, red_pos=16；green_size=8, green_pos=8；
│   │   blue_size=8, blue_pos=0；rsvd_size=8, rsvd_pos=24
│   └── capabilities = 0x1（VIDEO_CAPABILITY_SKIP_QUIRKS）
├── apm_bios_info（0x040）：全零
├── tboot_addr（0x058）= 0
├── ist_info（0x060）：全零
├── acpi_rsdp_addr（0x070）= 0（Linux 通过 EFI systab/ACPI 表定位 RSDP）
├── efi_info（0x1C0..0x1DF）
│   ├── efi_loader_signature = "EL64"（0x34364C45）
│   ├── efi_systab = 0x1F5E_C018（低 32 位；高 32 位 0）
│   ├── efi_memdesc_size = 48（0x30）
│   ├── efi_memdesc_version = 1
│   ├── efi_memmap = 0x1F77_2040
│   ├── efi_memmap_size = 5184（0x1440）-> 5184/48 = 108 个描述符
│   └── efi_systab_hi = 0，efi_memmap_hi = 0
├── alt_mem_k（0x1E0）= 32768（32 MiB）
├── e820_entries（0x1E8）= 21
├── eddbuf_entries（0x1E9）= 0
├── edd_mbr_sig_buf_entries（0x1EA）= 0
├── kbd_status（0x1EB）= 0
├── secure_boot（0x1EC）= 2（efi_secureboot_mode_disabled）
├── sentinel（0x1EF）= 0x00（EFI stub 清零，非 0xFF）
├── hdr（0x1F1..0x290）
│   ├── setup_sects = 0
│   ├── root_flags = 1
│   ├── syssize = 0
│   ├── ram_size = 0
│   ├── vid_mode = 0xFFFF
│   ├── boot_flag = 0
│   ├── header = 0x0000_0000（"HdrS" 未复制）
│   ├── version = 0x0000
│   ├── type_of_loader = 0x21（EFI stub）
│   ├── loadflags = 0x02（KASLR_FLAG；由 efi_decompress_kernel 置位）
│   ├── code32_start = 0
│   ├── cmd_line_ptr = 0x1DE4_3B18（EFI stub 分配的 ASCII cmdline）
│   ├── initrd_addr_max = 0x7FFF_FFFF
│   ├── kernel_alignment = 0
│   ├── relocatable_kernel = 0
│   ├── min_alignment = 0
│   ├── xloadflags = 0
│   ├── cmdline_size = 0
│   ├── payload_offset = 0
│   ├── payload_length = 0
│   ├── setup_data = 0x1DD4_1018（SETUP_PCI 链首）
│   ├── pref_address = 0
│   ├── init_size = 0
│   ├── handover_offset = 0
│   └── kernel_info_offset = 0
├── e820_table（0x2D0..，21 项 × 20 字节）
│   └── 与 1.2 的 21 条 e820 完全一致（见下）
├── setup_data 链（由 EFI stub 添加，hdr.setup_data=0x1DD4_1018）
│   ├── node 0：type=0x3（SETUP_PCI），len=39,472（0x9A30）
│   │   ├── 对应设备：VGA 00:01.0（vendor 0x1234, devid 0x1111）
│   │   ├── pcilen = 0x9A00（39,424 B）
│   │   ├── segment=0, bus=0, device=1, function=0
│   │   └── romdata：QEMU std VGA 的 option ROM
│   └── node 1：type=0x3（SETUP_PCI），len=160,304（0x27230）
│       ├── 对应设备：virtio-net 00:03.0（vendor 0x1AF4, devid 0x1000）
│       ├── pcilen = 0x27200（160,256 B）
│       ├── segment=0, bus=0, device=3, function=0
│       └── romdata：virtio-net option ROM（PXE）
└── 说明：Linux 内核 `copy_bootdata()` 复制整个 boot_params；
    `sanitize_boot_params()` 仅在 sentinel != 0 时清理，本场景 sentinel=0 不触发。
```

```text
实际 boot_params.e820_table（21 项，与 dmesg 一致）
#   addr              size            type
0   0x0000_0000       0x0000_0000_A0000  1 (RAM)
1   0x0000_0000_100000 0x0000_0000_700000 1 (RAM)
2   0x0000_0000_800000 0x0000_0000_008000 4 (ACPI NVS)
3   0x0000_0000_808000 0x0000_0000_003000 1 (RAM)
4   0x0000_0000_80B000 0x0000_0000_001000 4 (ACPI NVS)
5   0x0000_0000_80C000 0x0000_0000_005000 1 (RAM)
6   0x0000_0000_811000 0x0000_0000_0EF000 4 (ACPI NVS)
7   0x0000_0000_900000 0x0000_0000_1E142000 1 (RAM)
8   0x0000_0000_1EA42000 0x0000_0000_00C1000 2 (reserved)
9   0x0000_0000_1EB03000 0x0000_0000_09EA000 1 (RAM)
10  0x0000_0000_1F4ED000 0x0000_0000_0280000 2 (reserved)
11  0x0000_0000_1F76D000 0x0000_0000_0012000 3 (ACPI data)
12  0x0000_0000_1F77F000 0x0000_0000_0080000 4 (ACPI NVS)
13  0x0000_0000_1F7FF000 0x0000_0000_06B1000 1 (RAM)
14  0x0000_0000_1FEB0000 0x0000_0000_0004000 2 (reserved)
15  0x0000_0000_1FEB4000 0x0000_0000_0002000 4 (ACPI NVS)
16  0x0000_0000_1FEB6000 0x0000_0000_003E000 1 (RAM)
17  0x0000_0000_1FEF4000 0x0000_0000_0084000 2 (reserved)
18  0x0000_0000_1FF78000 0x0000_0000_0088000 4 (ACPI NVS)
19  0x0000_0000_E0000000 0x0000_0000_10000000 2 (reserved，ECAM)
20  0x0000_00FD_00000000 0x0000_0003_00000000 2 (reserved)
```

### 7.3 GRUB standalone `BOOTX64.EFI`

```text
文件：ESP /EFI/BOOT/BOOTX64.EFI
├── 来源：build/targets/x86_64/host/grub-efi/bin/grub-mkstandalone（GRUB 2.14）
├── 大小：4,329,472 B（0x421000）
├── SHA256：b451f36942e35e69a6e4c76cfa2a7a599cc45af5210b4e60b780fb754a97e45e
├── 格式：PE32+ EFI application
├── PE header
│   ├── Machine = 0x8664，NumberOfSections = 4
│   ├── Characteristics = 0x020E
│   ├── OptionalHeader.Magic = 0x020B（PE32+）
│   ├── Subsystem = 10（EFI application）
│   ├── AddressOfEntryPoint = 0x1000
│   └── ImageBase = 0
├── Sections
│   ├── .text：VAddr=0x1000，VSize=0xD000，RawPtr=0x1000，RawSize=0xD000
│   ├── .data：VAddr=0xE000，VSize=0x11000，RawPtr=0xE000，RawSize=0x11000
│   ├── .mods：VAddr=0x1F000，VSize=0x400000，RawPtr=0x1F000，RawSize=0x400000
│   └── .reloc：VAddr=0x41F000，VSize=0x2000，RawPtr=0x41F000，RawSize=0x2000
├── 内嵌 grub.cfg（位于 .mods 末尾，文件偏移 0x41EAE8）
│   ├── set timeout=0
│   ├── set default=0
│   ├── echo GRUB_START
│   ├── search --no-floppy --file --set=root /boot/bzImage-7.1.8
│   ├── echo GRUB_ROOT=$root
│   ├── linux /boot/bzImage-7.1.8 root=/dev/vda2 rw console=ttyS0 earlycon loglevel=2 panic=-1 init=/sbin/init
│   ├── echo GRUB_LINUX_OK
│   └── boot
├── GRUB_MODULES（脚本传入）
│   └── part_gpt part_msdos fat ext2 normal linux boot search search_fs_file
│       search_fs_uuid search_label echo serial terminal test configfile
└── linux.mod（build/targets/x86_64/host/grub-efi/lib/grub/x86_64-efi/linux.mod）
    ├── 来源：loader/efi/linux.c + loader/i386/linux.c
    ├── 字符串："UEFI stub kernel: PE/COFF header @ %08x"
    ├── 字符串："plain image kernel not supported - rebuild with CONFIG_(U)EFI_STUB enabled"
    ├── 重定位引用：grub_efi_load_image、grub_efi_start_image
    └── 结论：GRUB 用 UEFI LoadImage/StartImage 启动 bzImage 的 PE 入口
```

```text
实际 GRUB 启动日志（L4 boot.log / clean.log）
├── BdsDxe: loading Boot0001 "UEFI Misc Device" from PciRoot(0x0)/Pci(0x2,0x0)
├── BdsDxe: starting Boot0001 "UEFI Misc Device" from PciRoot(0x0)/Pci(0x2,0x0)
├── GRUB_START
├── GRUB_ROOT=hd0,gpt2
├── GRUB_LINUX_OK
└── 随后内核 cmdline：BOOT_IMAGE=/boot/bzImage-7.1.8 root=/dev/vda2 rw console=ttyS0
    earlycon loglevel=2 panic=-1 init=/sbin/init
```

### 7.4 OVMF UEFI 启动路径

```text
OVMF 启动阶段（pflash0 -> pflash1 -> DXE -> BDS）
├── QEMU reset：CS:IP=F000:FFF0 -> 0xFFFF_FFF0（pflash0 最后 16 字节）
├── SEC/PEI：
│   ├── 从 pflash0 执行 reset vector，初始化内存/芯片组
│   ├── 读取 fw_cfg（0x510）获取 e820/SMBIOS/ACPI 信息
│   └── 加载 FV 中的 PEI/DXE 驱动
├── DXE：
│   ├── 枚举 PCI 总线（ECAM 0xE000_0000；MCH PCIEXBAR=0xE000_0001）
│   ├── 发现 00:01.0 VGA、00:02.0 virtio-blk、00:03.0 virtio-net、00:1F.0 LPC、
│   │   00:1F.2 AHCI、00:1F.3 SMBus
│   ├── 初始化 VGA GOP：1280×800×32，帧缓冲 0x8000_0000
│   ├── 初始化 virtio-blk 并识别 GPT 磁盘
│   ├── 构建 ACPI 表（DSDT/FADT/MADT/HPET/MCFG/WAET/BGRT）并写入 guest RAM
│   ├── 构建 SMBIOS 表（2.8 入口点，地址 0x1F58_8000）
│   └── 建立 EFI System Table / Runtime Services / Configuration Table
└── BDS（BdsDxe）：
    ├── 自动生成启动项 Boot0001 "UEFI Misc Device"
    │   └── 设备路径：PciRoot(0x0)/Pci(0x2,0x0)（virtio-blk 00:02.0）
    ├── 读取 GPT p1 FAT32 ESP
    ├── 打开 /EFI/BOOT/BOOTX64.EFI（GRUB standalone）
    └── LoadImage + StartImage 执行 BOOTX64.EFI
```

```text
实际 OVMF 版本/标识（DMI + EFI）
├── EFI 版本：EFI v2.7 by EDK II
├── BIOS vendor：EDK II
├── BIOS version：edk2-stable202408-prebuilt.qemu.org
├── BIOS date：08/13/2024
├── BIOS release：0.0
├── System vendor：QEMU
├── Product name：Standard PC (Q35 + ICH9, 2009)
├── Product version：pc-q35-10.0
├── Chassis vendor：QEMU
├── Chassis version：pc-q35-10.0
├── Chassis type：1
├── fw_platform_size：64
├── fw_vendor：0x1F5C_B498
└── 启动前 fw-vars.fd：540,672 B 全零
```

### 7.5 Linux boot_params 结构定义与消费路径

```text
struct boot_params（arch/x86/include/uapi/asm/bootparam.h，packed）
偏移      字段                         大小      说明
─────────────────────────────────────────────────────────────────────────────
0x000     screen_info                  64 B      显示信息（EFI GOP）
0x040     apm_bios_info                20 B      APM BIOS（本场景零）
0x054     _pad2                        4 B
0x058     tboot_addr                   8 B       TBOOT（本场景零）
0x060     ist_info                     16 B      Intel SpeedStep（本场景零）
0x070     acpi_rsdp_addr               8 B       RSDP 物理地址（本场景 0）
0x078     _pad3                        8 B
0x080     hd0_info                     16 B      废弃
0x090     hd1_info                     16 B      废弃
0x0A0     sys_desc_table               16 B      废弃
0x0B0     olpc_ofw_header              16 B      OLPC OFW（本场景零）
0x0C0     ext_ramdisk_image            4 B
0x0C4     ext_ramdisk_size             4 B
0x0C8     ext_cmd_line_ptr             4 B       cmdline 高 32 位
0x0CC     _pad4                        112 B
0x13C     cc_blob_address              4 B       Confidential Computing blob
0x140     edid_info                    128 B     EDID（本场景零）
0x1C0     efi_info                     32 B      EFI 信息（EL64/systab/memmap）
0x1E0     alt_mem_k                    4 B       32768
0x1E4     scratch                      4 B
0x1E8     e820_entries                 1 B       21
0x1E9     eddbuf_entries               1 B       0
0x1EA     edd_mbr_sig_buf_entries      1 B       0
0x1EB     kbd_status                   1 B       0
0x1EC     secure_boot                  1 B       2（disabled）
0x1ED     _pad5                        2 B
0x1EF     sentinel                     1 B       0
0x1F0     _pad6                        1 B
0x1F1     hdr                          struct setup_header（0x5F 字节）
0x250     _pad7                        （到 0x290）
0x290     edd_mbr_sig_buffer[16]       64 B
0x2D0     e820_table[128]              128×20 B = 2560 B
0xCD0     _pad8                        48 B
0xD00     eddbuf[6]                    EDD 信息（6 项）
0xEEC     _pad9                        276 B
```

```text
Linux 启动入口与 boot_params 消费
├── EFI stub：enter_kernel(kernel_entry, boot_params)
│   └── RSI = boot_params，跳转到解压内核入口（KASLR 选择的物理地址）
├── arch/x86/kernel/head64.c: x86_64_start_kernel(real_mode_data)
│   ├── clear_bss()
│   ├── idt_setup_early_handler()
│   ├── copy_bootdata(__va(real_mode_data))
│   │   ├── memcpy(&boot_params, real_mode_data, sizeof(boot_params))
│   │   ├── sanitize_boot_params(&boot_params)（sentinel=0 不改）
│   │   ├── 复制 cmdline 到 boot_command_line
│   │   └── sme_unmap_bootdata()
│   ├── load_ucode_bsp()
│   ├── init_top_pgt[511] = early_top_pgt[511]
│   └── x86_64_start_reservations(real_mode_data)
│       ├── if (!boot_params.hdr.version) copy_bootdata(...)（本场景再次复制）
│       ├── x86_early_init_platform_quirks()
│       └── start_kernel()
└── init/main.c: start_kernel()
    ├── setup_arch(&command_line)（arch/x86/kernel/setup.c:884）
    │   ├── parse_boot_params()
    │   ├── e820__memory_setup()（e820__memory_setup_default -> boot_params.e820_table）
    │   ├── efi_init()（解析 EFI systab/config table/memmap）
    │   ├── early_acpi_boot_init()
    │   ├── acpi_boot_init()（MADT/FADT/HPET/MCFG 等）
    │   ├── init_apic_mappings() / io_apic_init_mappings()
    │   ├── e820__reserve_resources() / e820__setup_pci_gap()
    │   └── pci_acpi_scan_root()（后续 ACPI 枚举 PCI0）
    ├── mm_init / sched_init / rest_init
    └── kernel_init -> run_init_process("/sbin/init")
```

### 7.6 ACPI 表结构（QEMU hw/i386/acpi-build.c + 实际 L4 表）

```text
ACPI 表构建与传递（QEMU -> fw_cfg -> OVMF -> guest RAM）
├── QEMU acpi_build() 生成：
│   ├── tables.table_data（聚合 DSDT/FADT/MADT/HPET/MCFG/WAET/BGRT）
│   ├── tables.linker->cmd_blob（ACPI linker/loader 命令）
│   ├── tables.rsdp（RSDP blob）
│   └── 通过 fw_cfg 文件暴露：
│       ├── etc/acpi/tables（最大 2 MiB）
│       ├── etc/table-loader（最大 64 KiB）
│       └── etc/acpi/rsdp（最大 4 KiB）
├── OVMF 运行 ACPI linker/loader：
│   ├── 在 guest RAM 分配表空间（实际 0x1F76D000..0x1F77EFFF 区域）
│   ├── 复制各表并写入指针/校验和
│   └── 将 RSDP 放到 0x1F77E014（EFI systab 同时提供 ACPI20/ACPI）
└── 实际表地址：
    ├── BGRT 0x1F774000，WAET 0x1F775000，MCFG 0x1F776000，HPET 0x1F777000，
    │   APIC 0x1F778000，FACP 0x1F779000，DSDT 0x1F77A000，XSDT 0x1F77D0E8，
    │   RSDP 0x1F77E014，FACS 0x1F7DD000
```

```text
RSDP（Root System Description Pointer，实际 0x1F77E014）
├── signature = "RSD PTR "
├── checksum（ACPI 1.0）
├── oem_id = "BOCHS "
├── revision = 2（ACPI 2.0+）
├── rsdt_physical_address（ACPI 1.0）
├── length = 0x24（36 字节）
├── xsdt_physical_address = 0x1F77_D0E8
├── extended_checksum
└── reserved[3]
    └── 实际 dmesg：ACPI: RSDP 0x000000001F77E014 000024 (v02 BOCHS )

XSDT（实际 0x1F77D0E8，长度 0x54，rev 1）
├── header（36 字节）："XSDT", len=0x54, rev=1, oem="BOCHS ", oemtid="BXPC    ", oemrev=1
├── 6 个 64-bit 表项：
│   ├── FACP 0x1F779000
│   ├── APIC 0x1F778000
│   ├── HPET 0x1F777000
│   ├── MCFG 0x1F776000
│   ├── WAET 0x1F775000
│   └── BGRT 0x1F774000
└── 实际 dmesg：ACPI: XSDT 0x1F77D0E8 000054 (v01 BOCHS BXPC 00000001 01000013)
```

```text
FACP（FADT，实际 0x1F779000，长度 0xF4，rev 3）
字段                     偏移     实际值
─────────────────────────────────────────────────────────────────────────────
signature                0x00     "FACP"
length                   0x04     0x000000F4
revision                 0x08     0x03
checksum                 0x09     0xDF
oem_id                   0x0A     "BOCHS "
oem_table_id             0x10     "BXPC    "
oem_revision             0x18     1
creator_id               0x1C     "BXPC"
creator_revision         0x20     1
facs                     0x24     0x1F7DD000
dsdt                     0x28     0x1F77A000
model                    0x2C     1
preferred_profile        0x2D     0
sci_interrupt            0x2E     9
smi_command              0x30     0x000000B2
acpi_enable              0x34     0x02
acpi_disable             0x35     0x03
s4_bios_request          0x36     0x00
pstate_control           0x37     0x00
pm1a_event_block         0x38     0x00000600
pm1b_event_block         0x3C     0
pm1a_control_block       0x40     0x00000604
pm1b_control_block       0x44     0
pm2_control_block        0x48     0
pm_timer_block           0x4C     0x00000608
gpe0_block               0x50     0x00000620
gpe1_block               0x54     0
pm1_event_length         0x58     4
pm1_control_length       0x59     2
pm2_control_length       0x5A     0
pm_timer_length          0x5B     4
gpe0_block_length        0x5C     16
gpe1_block_length        0x5D     0
gpe1_base                0x5E     0
cst_control              0x5F     0
c2_latency               0x60     0x0FFF
c3_latency               0x62     0x0FFF
flush_size               0x64     0
flush_stride             0x66     0
duty_offset              0x68     0
duty_width               0x69     0
day_alarm                0x6A     0
month_alarm              0x6B     0
century                  0x6C     0x32（50）
boot_flags               0x6D     0x0002（ACPI_FADT_8042）
reserved                 0x6F     0
flags                    0x70     0x000084A5
  ├── bit0  WBINVD
  ├── bit2  C1_SUPPORTED
  ├── bit5  SLEEP_BUTTON
  ├── bit7  S4_RTC_WAKE
  ├── bit10 RESET_REGISTER
  └── bit15 PLATFORM_CLOCK
reset_register           0x74     GAS：space=SystemIO(1), bit_width=8, bit_offset=0,
                                   access=0, address=0xCF9
reset_value              0x80     0x0F
arm_boot_flags           0x81     0
minor_revision           0x83     0
Xfacs                    0x84     0（使用 32-bit facs）
Xdsdt                    0x8C     0x1F77A000
xpm1a_event_block        0x94     GAS：space=SystemIO, width=32, address=0x600
xpm1b_event_block        0xA0     0
xpm1a_control_block      0xAC     GAS：space=SystemIO, width=16, address=0x604
xpm1b_control_block      0xB8     0
xpm2_control_block       0xC4     0
xpm_timer_block          0xD0     GAS：space=SystemIO, width=32, address=0x608
xgpe0_block              0xDC     GAS：space=SystemIO, width=128, address=0x620
xgpe1_block              0xE8     0
└── 长度 0xF4（ACPI 3.0 FADT）：不含 sleep_control/sleep_status（ACPI 5.0 字段）
    └── 因此 S5 通过 PM1a_CNT.SLP_TYP=0 + SLP_EN 完成，不使用 sleep_control
```

```text
DSDT（实际 0x1F77A000，长度 0x211A，rev 1）
├── 构建函数：hw/i386/acpi-build.c: build_dsdt()（约 849 行）
├── AML 设备树（根据 QEMU acpi-build.c + 实际 DSDT strings）
│   ├── \_SB
│   │   ├── PCI0（_HID PNP0A08，_CID PNP0A03，_UID 0）
│   │   │   ├── _OSC（PCIe host bridge OSC）
│   │   │   ├── _PRT（PIC 模式 PRTP / APIC 模式 PRTA）
│   │   │   ├── _CRS（bus 00-FF；I/O 0x0000-0x0CF7 + 0x0D00-0xFFFF；
│   │   │   │         mem 0x000A0000-0x000BFFFF、0x20000000-0xDFFFFFFF、
│   │   │   │         0xF0000000-0xFEBFFFFF、0xC000000000-0xC7FFFFFFFF）
│   │   │   ├── DRAC（PNP0C01，_CRS ECAM 0xE0000000-0xEFFFFFFF）
│   │   │   ├── S00_（00:00.0，_ADR=0x0000）
│   │   │   ├── S08_（00:01.0，_ADR=0x0001_0000）
│   │   │   ├── S10_（00:02.0，_ADR=0x0002_0000）
│   │   │   ├── S18_（00:03.0，_ADR=0x0003_0000）
│   │   │   ├── SF8_（00:1F.0，_ADR=0x001F_0000）
│   │   │   │   ├── PIRQ（PCI config 0x60..0x6B）：PRQA..PRQH 字段
│   │   │   │   ├── KBD_（PNP0303，_STA=0xF，_CRS io 0x60/0x64 len 1 + IRQ1）
│   │   │   │   ├── MOU_（PNP0F13，_STA=0xF，_CRS IRQ12）
│   │   │   │   ├── LPT1（PNP0400，_UID=1，_STA=0xF，_CRS io 0x378 len 8 + IRQ7）
│   │   │   │   ├── COM1（PNP0501，_UID=1，_STA=0xF，_CRS io 0x3F8 len 8 + IRQ4）
│   │   │   │   └── RTC_（PNP0B00，_CRS io 0x70 len 8 + IRQ8）
│   │   │   ├── SFA_（00:1F.2，_ADR=0x001F_0002）
│   │   │   ├── SFB_（00:1F.3，_ADR=0x001F_0003）
│   │   │   ├── GPE0（PNP0A06，_UID="GPE0 resources"，_STA=0xB，
│   │   │   │        _CRS io 0x620 len 16）
│   │   │   ├── FWCF（QEMU0002，_STA=0xB，_CRS io 0x510 len 12）
│   │   │   └── PRES（PNP0A06，_UID="CPU Hotplug resources"，_CRS CPU 热插拔端口）
│   │   ├── HPET（PNP0103，_UID 0，_CRS mem32 0xFED00000/0x400，
│   │   │         _STA 检查 VEND/PRD）
│   │   ├── LNKA..LNKH（PNP0C0F，_UID 0..7，PIRQ A..H 链接设备）
│   │   ├── GSIA..GSIH（PNP0C0F，_UID 0x10..0x17，GSI 16..23 链接设备）
│   │   ├── CPUS（ACPI0010，_CID PNP0A05）
│   │   │   ├── C000（Processor，_MAT，_STA）
│   │   │   └── ...（按 max_cpus 生成）
│   ├── \_GPE
│   │   ├── _HID = "ACPI0006"
│   │   ├── _E01（PCI hotplug 事件）
│   │   ├── _E02（CPU hotplug 事件）
│   │   └── _E03（memory hotplug 事件，若启用）
│   ├── \_S3：Package(4){1,1,0,0}
│   ├── \_S4：Package(4){2,2,0,0}（s4_val=2）
│   └── \_S5：Package(4){0,0,0,0}
└── 实际 DSDT 字符串证据（strings）：
    ├── BOCHS BXPC、DBG_/DBUG、_SB_、PCI0、PNP0C01、DRAC、S5
    ├── PIRQ、PRQA..PRQH、LNKA..LNKH、GSIA..GSIH、PRTA
    ├── HPET、GPE0、PHPR、PNP0A06、FWCF、QEMU0002
    ├── KBD_、MOU_、LPT1、COM1、RTC_
    ├── S00_、S08_、S10_、S18_、SF8_、SFA_、SFB_
    ├── PRES、CPLK、CPUS、ACPI0010、C000、_E01、_E02
    └── _S3_、_S4_、_S5_
```

```text
FACS（实际 0x1F7DD000，长度 0x40）
├── signature = "FACS"
├── length = 0x40
├── hardware_signature = 0
├── firmware_waking_vector = 0
├── global_lock = 0
├── flags = 0
├── xfirmware_waking_vector = 0
├── version = 0
├── reserved[3] = 0
└── ospm_flags = 0
    └── 实际内容全零（L4 不支持 S3/S4 唤醒向量使用）

MADT/APIC（实际 0x1F778000，长度 0x78，rev 3）
├── header：oem="BOCHS ", oemtid="BXPC    ", oemrev=1
├── local_apic_address = 0xFEE0_0000
├── flags = 0x0000_0001（ACPI_MADT_PCAT_COMPAT）
├── 子表（type/len）：
│   ├── 0x00 LAPIC（len 8）：acpi_id=0, apic_id=0, flags=1（enabled）
│   ├── 0x01 IOAPIC（len 12）：id=0, addr=0xFEC0_0000, gsi_base=0
│   ├── 0x02 INT_SRC_OVR（len 10）：bus=0, src=0, gsi=2, flags=0x0000
│   ├── 0x02 INT_SRC_OVR：src=5 -> gsi=5, flags=0x000D（level, active high）
│   ├── 0x02 INT_SRC_OVR：src=9 -> gsi=9, flags=0x000D
│   ├── 0x02 INT_SRC_OVR：src=10 -> gsi=10, flags=0x000D
│   ├── 0x02 INT_SRC_OVR：src=11 -> gsi=11, flags=0x000D
│   └── 0x04 LAPIC_NMI（len 6）：acpi_processor_id=0xFF, flags=0, lint=1
└── 实际 dmesg：
    ├── IOAPIC[0]: apic_id 0, version 32, address 0xfec00000, GSI 0-23
    ├── INT_SRC_OVR (bus 0 bus_irq 0 global_irq 2 dfl dfl)
    ├── INT_SRC_OVR (bus 0 bus_irq 5 global_irq 5 high level)
    ├── INT_SRC_OVR (bus 0 bus_irq 9 global_irq 9 high level)
    ├── INT_SRC_OVR (bus 0 bus_irq 10 global_irq 10 high level)
    └── INT_SRC_OVR (bus 0 bus_irq 11 global_irq 11 high level)

HPET 表（实际 0x1F777000，长度 0x38，rev 1）
├── event_timer_block_id = 0x8086_A201
├── base_address GAS：space=SystemMemory(0), bit_width=0, bit_offset=0,
│                     access=0, address=0xFED0_0000
├── hpet_number = 0
├── minimum_tick = 0
└── page_protection = 0

MCFG 表（实际 0x1F776000，长度 0x3C，rev 1）
├── header（36 字节）
├── reserved[8] = 0
└── allocation（16 字节）：
    ├── base_address = 0x0000_0000_E000_0000
    ├── pci_segment = 0x0000
    ├── start_bus_number = 0x00
    ├── end_bus_number = 0xFF
    └── reserved = 0

WAET 表（实际 0x1F775000，长度 0x28，rev 1）
├── header（36 字节）
└── flags = 0x0000_0002（ACPI_WAET_TIMER_ONE_READ：PM timer 只需一次读取）

BGRT 表（实际 0x1F774000，长度 0x38，rev 1）
├── header：oem="INTEL ", oemtid="EDK2    ", oemrev=2
├── version = 1
├── status = 0（未显示）
├── image_type = 1（bitmap）
├── image_address = 0x0000_0000_1DD4_E018
├── image_offset_x = 543（0x21F）
└── image_offset_y = 371（0x173）
```

### 7.7 SMBIOS / DMI

```text
QEMU SMBIOS 构建（hw/smbios/smbios.c + hw/i386/fw_cfg.c: fw_cfg_build_smbios）
├── smbios_get_tables(ms, ep_type, ...)：
│   ├── smbios_build_type_0_table()  BIOS Information
│   ├── smbios_build_type_1_table()  System Information
│   ├── smbios_build_type_2_table()  Baseboard Information
│   ├── smbios_build_type_3_table()  Chassis Information
│   ├── smbios_build_type_4_table()  Processor Information（每 socket 1 个）
│   ├── smbios_build_type_8_table()  Port Connector
│   ├── smbios_build_type_9_table()  System Slot
│   ├── smbios_build_type_11_table() OEM Strings
│   ├── smbios_build_type_16_table() Physical Memory Array
│   ├── smbios_build_type_17_table() Memory Device（1/1 已插）
│   ├── smbios_build_type_19_table() Memory Array Mapped Address
│   ├── smbios_build_type_32_table() System Boot Information
│   ├── smbios_build_type_38_table() IPMI Device（可选）
│   ├── smbios_build_type_41_table() Onboard Devices Extended（可选）
│   └── smbios_build_type_127_table() End-of-Table
├── 入口点：
│   ├── 32-bit anchor（SMBIOS 2.8）"_SM_"；实际 guest 报告 "SMBIOS 2.8 present"
│   └── 64-bit anchor（SMBIOS 3.0）"_SM3_"
├── fw_cfg 文件：
│   ├── etc/smbios/smbios-tables（结构表）
│   └── etc/smbios/smbios-anchor（入口点）
└── 实际地址：SMBIOS=0x1F58_8000（EFI systab + dmesg）

实际 DMI 字段（/sys/class/dmi/id/*）
├── bios_vendor = EDK II
├── bios_version = edk2-stable202408-prebuilt.qemu.org
├── bios_date = 08/13/2024
├── bios_release = 0.0
├── sys_vendor = QEMU
├── product_name = Standard PC (Q35 + ICH9, 2009)
├── product_version = pc-q35-10.0
├── chassis_vendor = QEMU
├── chassis_version = pc-q35-10.0
├── chassis_type = 1
├── product_family / product_serial / product_sku / chassis_serial / chassis_asset_tag（空）
└── modalias = dmi:bvnEDKII:bvredk2-stable202408-prebuilt.qemu.org:bd08/13/2024:br0.0:
               svnQEMU:pnStandardPC(Q35+ICH9,2009):pvrpc-q35-10.0:cvnQEMU:ct1:cvrpc-q35-10.0:sku:pfa:

Linux DMI 解析
├── drivers/firmware/dmi_scan.c: dmi_scan_machine() / dmi_present()
├── 从 EFI systab 的 SMBIOS GUID 获取入口点（0x1F58_8000）
├── 解析 Type 0/1/2/3/4/17/19/32 等
└── 实际 dmesg：
    ├── "DMI: SMBIOS 2.8 present."
    ├── "DMI: QEMU Standard PC (Q35 + ICH9, 2009), BIOS edk2-stable202408-prebuilt.qemu.org 08/13/2024"
    └── "DMI: Memory slots populated: 1/1"
```

### 7.8 EFI 核心结构与运行时

```text
EFI System Table（efi_system_table_64_t / efi_system_table_t）
├── hdr（EFI_TABLE_HEADER）
│   ├── signature = EFI_SYSTEM_TABLE_SIGNATURE（"IBI SYST"）
│   ├── revision = EFI 2.7（0x00020700 或兼容编码）
│   ├── header_size
│   ├── crc32
│   └── reserved
├── firmware_vendor（指向 UTF-16 字符串；实际 fw_vendor=0x1F5C_B498）
├── firmware_revision
├── console_in_handle / con_in
├── console_out_handle / con_out
├── standard_error_handle / std_err
├── runtime_services（EFI Runtime Services Table）
├── boot_services（EFI Boot Services Table）
├── numberOfTableEntries
└── configurationTable（EFI_CONFIGURATION_TABLE 数组）
    └── 实际 config_table=0x1F5E_CC98

EFI Configuration Table（每项 24 字节：GUID 16 + pointer 8）
├── ACPI 2.0 Table GUID -> 0x1F77_E014（RSDP 2.0）
├── ACPI 1.0 Table GUID -> 0x1F77_E000
├── SMBIOS Table GUID -> 0x1F58_8000
├── MEMATTR Table GUID -> 0x1DE5_3018（dmesg）
└── 其他（如 EFI_RNG_PROTOCOL 等；实际由 EFI stub 查询）

EFI Memory Descriptor（标准 EFI_MEMORY_DESCRIPTOR 40 字节；本场景 OVMF 返回 desc_size=48）
├── u32 type（EFI_RESERVED_TYPE=0, LOADER_CODE=1, LOADER_DATA=2,
│            BOOT_SERVICES_CODE=3, BOOT_SERVICES_DATA=4, RUNTIME_SERVICES_CODE=5,
│            RUNTIME_SERVICES_DATA=6, CONVENTIONAL_MEMORY=7, UNUSABLE_MEMORY=8,
│            ACPI_RECLAIM_MEMORY=9, ACPI_MEMORY_NVS=10, MEMORY_MAPPED_IO=11,
│            MEMORY_MAPPED_IO_PORT_SPACE=12, PAL_CODE=13, PERSISTENT_MEMORY=14,
│            UNACCEPTED_MEMORY=15）
├── u32 pad
├── u64 phys_addr
├── u64 virt_addr
├── u64 num_pages（4 KiB 页）
└── u64 attribute
    ├── EFI_MEMORY_UC=1<<0, WC=1<<1, WT=1<<2, WB=1<<3, UCE=1<<4
    ├── EFI_MEMORY_WP=1<<12, RP=1<<13, XP=1<<14, NV=1<<15
    ├── EFI_MEMORY_MORE_RELIABLE=1<<16, RO=1<<17, SP=1<<18, CPU_CRYPTO=1<<19
    └── EFI_MEMORY_RUNTIME=1<<63

实际 EFI 内存图
├── efi_info.efi_memmap = 0x1F77_2040
├── efi_info.efi_memmap_size = 5184（0x1440）
├── efi_info.efi_memdesc_size = 48
├── efi_info.efi_memdesc_version = 1
├── 描述符数量 = 5184 / 48 = 108
└── Linux 日志："efi: EFI v2.7 by EDK II"
    ├── "efi: SMBIOS=0x1f588000 ACPI=0x1f77e000 ACPI 2.0=0x1f77e014 MEMATTR=0x1de53018"
    └── "efi: Freeing EFI boot services memory: 39160K"

EFI Runtime Services（Linux 使用）
├── GetTime/SetTime（rtc-efi 路径；本场景实际用 rtc-cmos）
├── GetVariable/SetVariable/GetNextVariableName（efivarfs）
├── QueryVariableInfo
├── ResetSystem（重启/关机备用）
├── GetWakeupTime/SetWakeupTime
└── 实际 /sys/firmware/efi 目录：config_table、fw_platform_size、runtime、
    systab、efivars、fw_vendor、runtime-map
```

### 7.9 Linux 入口、setup_arch 与设备枚举顺序

```text
Linux x86_64 启动路径（源码级）
├── efi_pe_entry（PE 入口 0xED099E）
├── efi_stub_entry
│   ├── efi_allocate_bootparams
│   ├── efi_decompress_kernel（KASLR + 解压）
│   ├── setup_graphics / setup_efi_pci
│   ├── exit_boot（ExitBootServices + e820 + efi_info）
│   └── enter_kernel（RSI=boot_params）
├── x86_64_start_kernel（arch/x86/kernel/head64.c:222）
│   ├── clear_bss / idt_setup_early_handler
│   ├── copy_bootdata
│   ├── load_ucode_bsp
│   └── x86_64_start_reservations -> start_kernel
├── start_kernel（init/main.c:972）
│   └── setup_arch（arch/x86/kernel/setup.c:884）
│       ├── parse_boot_params
│       ├── e820__memory_setup（e820.c:1272）
│       ├── efi_init（drivers/firmware/efi/efi.c）
│       ├── early_acpi_boot_init / acpi_boot_init（arch/x86/kernel/acpi/boot.c）
│       ├── init_apic_mappings（arch/x86/kernel/apic/apic.c:2068）
│       ├── acpi_boot_init -> MADT -> IOAPIC/ISO/LAPIC_NMI
│       ├── io_apic_init_mappings
│       ├── e820__reserve_resources / e820__setup_pci_gap
│       └── pci_acpi_scan_root（drivers/acpi/pci_root.c:637 -> 723）
│           ├── acpi_pci_root_add：解析 _CRS/_PRT/_OSC
│           ├── pci_acpi_scan_root -> pci_ecam_create（drivers/pci/ecam.c）
│           └── 枚举 00:00.0..00:1F.3
├── rest_init / kernel_init
└── run_init_process("/sbin/init") -> systemd 261.2
```

```text
实际设备驱动绑定顺序（dmesg 摘要）
├── ACPI 表加载：FACP/DSDT/APIC/HPET/MCFG/WAET/BGRT
├── IOAPIC/HPET/PCI ECAM 初始化
├── PCI 枚举：00:00.0/00:01.0/00:02.0/00:03.0/00:1F.0/00:1F.2/00:1F.3
├── ACPI 按钮：Power Button [PWRF]（LNXPWRBN:00）
├── 8250 UART：ttyS0 at 0x3F8 IRQ4 16550A
├── virtio-blk：virtio0 -> vda 8525824 扇区 -> vda1/vda2
├── AHCI：6 ports，ata3 QEMU DVD-ROM -> sr0
├── i8042：KBD/MOU，IRQ1/12
├── RTC：rtc_cmos PNP0B00:00 -> rtc0
├── SMBus：i801_smbus -> i2c-0
├── virtio-net：virtio1 -> enp0s3（renamed from eth0）
├── ext4：vda2 mounted（UUID 5b1e7a3c-...）
└── systemd：hostname x86-64，serial-getty@ttyS0
```

## 8. 块盘与文件系统数据结构

### 8.1 保护 MBR 与 GPT（实际 `lfs-x86_64-disk.img`）

```text
磁盘：build/targets/x86_64/lfs-build/chapter11-diskboot/lfs-x86_64-disk.img
├── 大小：4,365,221,888 B = 8,525,824 × 512 B（0x821800 扇区）
├── SHA256：92cf75fa2d9245608c4fe0b61c5472a42f71090116da4825d76fe950916b7b68
├── rootfs 副本：rootfs-disk.img（4,294,967,296 B = 8,388,608 扇区）
├── 保护 MBR（LBA 0，512 B）
│   ├── 0x1FE = 0x55 0xAA（引导签名）
│   └── 分区项 1（0x1BE）：
│       ├── boot indicator = 0x00
│       ├── partition type = 0xEE（GPT protective）
│       ├── starting LBA = 1
│       └── size in sectors = 8,525,823（0x8217FF，覆盖 LBA 1..8,525,823）
├── GPT Header（LBA 1，偏移 0x200，92 字节）
│   ├── signature = "EFI PART"
│   ├── revision = 0x0001_0000（1.0）
│   ├── header_size = 92（0x5C）
│   ├── header_crc32 = 0x1D1F_A18F（已验证）
│   ├── reserved = 0
│   ├── current_lba = 1
│   ├── backup_lba = 8,525,823（0x8217FF）
│   ├── first_usable_lba = 2048（0x800）
│   ├── last_usable_lba = 8,525,790（0x8217DE）
│   ├── disk_guid = 11111111-2222-3333-4444-555555555555
│   ├── partition_entry_lba = 2
│   ├── num_partition_entries = 128
│   ├── sizeof_partition_entry = 128
│   └── partition_entry_array_crc32 = 0xC3C4_792E（已验证）
├── 分区项数组（LBA 2..33，128 × 128 B）
│   ├── p1（entry 0）
│   │   ├── type_guid = C12A7328-F81F-11D2-BA4B-00A0C93EC93B（EFI System）
│   │   ├── unique_guid = 22222222-3333-4444-5555-666666666666
│   │   ├── first_lba = 2048（0x800）
│   │   ├── last_lba = 133,119（0x207FF）
│   │   ├── sectors = 131,072（0x20000）= 64 MiB
│   │   ├── attributes = 0
│   │   └── name = "EFI System"
│   └── p2（entry 1）
│       ├── type_guid = 0FC63DAF-8483-4772-8E79-3D69D8477DE4（Linux filesystem）
│       ├── unique_guid = 33333333-4444-5555-6666-777777777777
│       ├── first_lba = 133,120（0x20800）
│       ├── last_lba = 8,521,727（0x8207FF）
│       ├── sectors = 8,388,608（0x800000）= 4 GiB
│       ├── attributes = 0
│       └── name = "LFS root"
└── 备份 GPT
    ├── 备份分区项数组：LBA 8,525,791..8,525,822
    └── 备份 GPT Header：LBA 8,525,823
```

```text
GPT 分区项结构（128 字节，UEFI 规范）
0x00 16 B type_guid
0x10 16 B unique_partition_guid
0x20 8 B  starting_lba
0x28 8 B  ending_lba
0x30 8 B  attributes
0x38 72 B partition_name（UTF-16LE，36 个字符）
```

### 8.2 FAT32 ESP（p1，LBA 2048..133119）

```text
分区起始：LBA 2048 × 512 = 1,048,576 B（1 MiB）
BPB（FAT32 引导扇区，实际偏移 0）
字段                     偏移     实际值
─────────────────────────────────────────────────────────────────────────────
jump_boot                0x00     EB 58 90
OEM_name                 0x03     "mkfs.fat"
bytes_per_sector         0x0B     512（0x0200）
sectors_per_cluster      0x0D     1
reserved_sector_count    0x0E     32（0x0020）
num_fats                 0x10     2
root_entry_count         0x11     0
total_sectors_16         0x13     0
media                    0x15     0xF8
fat_size_16              0x16     0
sectors_per_track        0x18     32
num_heads                0x1A     8
hidden_sectors           0x1C     0
total_sectors_32         0x20     131,072（0x20000）
fat_size_32              0x24     1009（0x3F1）
ext_flags                0x28     0
fs_version               0x2A     0
root_cluster             0x2C     2
fs_info_sector           0x30     1
backup_boot_sector       0x32     6
drive_number             0x40     0x80
boot_signature           0x42     0x29
volume_id                0x43     0x6955_B900
volume_label             0x47     "LFSESP     "
file_system_type         0x52     "FAT32   "
boot_code_signature      0x1FE    0x55AA

FAT 布局（FAT32）
├── FAT1：分区内扇区 32..1040（1009 扇区）
├── FAT2：分区内扇区 1041..2049（1009 扇区）
├── 数据区：分区内扇区 2050 起（绝对 LBA 2048+2050 = 4098）
├── 簇大小：512 B（1 扇区）
├── 数据簇数：(131072 - 32 - 2*1009) / 1 = 129,022
├── FAT[0] = 0x0FFFFFF8（媒体描述）
├── FAT[1] = 0x0FFFFFFF（EOC）
├── FAT[2] = 0x0FFFFFFF（根目录簇 2，EOC）
├── FAT[3] = 0x0FFFFFFF（EFI 目录簇 3，EOC）
├── FAT[4] = 0x0FFFFFFF（BOOT 目录簇 4，EOC）
└── FAT[5..8460]：BOOTX64.EFI 簇链（5 -> 6 -> ... -> 8460 -> EOC）

FSInfo 扇区（分区内扇区 1，绝对 LBA 2049）
├── lead_signature = "RRaA"（0x41615252）
├── struct_signature = "rrAa"（0x61417272）
├── free_count = 120,563（0x1D6F3）
├── next_free = 8,460（0x210C，实际提示值）
├── reserved[12] = 0
└── trail_signature = 0xAA55_0000

目录结构（实际）
├── 根目录（簇 2）
│   ├── 卷标项："LFSESP"（attr=0x08）
│   └── EFI（attr=0x10，起始簇 3）
├── EFI 目录（簇 3）
│   ├── "."（簇 3）
│   ├── ".."（簇 0）
│   └── BOOT（attr=0x10，起始簇 4）
└── EFI/BOOT 目录（簇 4）
    ├── "."（簇 4）
    ├── ".."（簇 3）
    └── BOOTX64.EFI（attr=0x20，起始簇 5，大小 4,329,472 B）
        └── 簇链：5..8460（8456 个簇，连续）
            └── 文件内容：GRUB standalone x86_64-efi PE32+ 应用
```

```text
FAT32 目录项（32 字节）
0x00 11 B 短文件名（8.3，空格填充；0x00 结束，0xE5 已删除）
0x0B 1 B  attr（0x01 RO,0x02 HID,0x04 SYS,0x08 VOL,0x10 DIR,0x20 ARCH,0x0F LFN）
0x0C 1 B  NTRes
0x0D 1 B  CrtTimeTenth
0x0E 2 B  CrtTime
0x10 2 B  CrtDate
0x12 2 B  LstAccDate
0x14 2 B  FstClusHI
0x16 2 B  WrtTime
0x18 2 B  WrtDate
0x1A 2 B  FstClusLO
0x1C 4 B  FileSize
```

### 8.3 ext4 根文件系统（p2，LBA 133120..8521727）

```text
分区起始：LBA 133,120 × 512 = 68,157,440 B
Superblock（分区内偏移 1024，绝对 LBA 133122）
字段                     偏移     实际值
─────────────────────────────────────────────────────────────────────────────
s_inodes_count           0x000    262,144（0x40000）
s_blocks_count_lo        0x004    1,048,576（0x100000）
s_r_blocks_count_lo      0x008    52,428（0xCCCC）
s_free_blocks_count_lo   0x00C    845,737（0xCE7A9）
s_free_inodes_count      0x010    251,869（0x3D7DD）
s_first_data_block       0x014    0
s_log_block_size         0x018    2 -> 1024 << 2 = 4096 B
s_log_cluster_size       0x01C    2 -> 4096 B
s_blocks_per_group       0x020    32,768（0x8000）
s_clusters_per_group     0x024    32,768
s_inodes_per_group       0x028    8,192（0x2000）
s_mtime                  0x02C    0
s_wtime                  0x030    1,767,225,600（0x6955B900，2026-01-01 00:00:00 UTC）
s_mnt_count              0x034    0
s_max_mnt_count          0x036    65,535
s_magic                  0x038    0xEF53
s_state                  0x03A    1（clean）
s_errors                 0x03C    1（continue）
s_minor_rev_level        0x03E    0
s_lastcheck              0x040    1,767,225,600
s_checkinterval          0x044    0
s_creator_os             0x048    0（Linux）
s_rev_level              0x04C    1（dynamic）
s_def_resuid             0x050    0
s_def_resgid             0x052    0
s_first_ino              0x054    11
s_inode_size             0x058    256
s_block_group_nr        0x05A    0
s_feature_compat         0x05C    0x0000_103C
  ├── HAS_JOURNAL (0x0004)
  ├── EXT_ATTR (0x0008)
  ├── RESIZE_INODE (0x0010)
  ├── DIR_INDEX (0x0020)
  └── ORPHAN_FILE (0x1000)
s_feature_incompat       0x060    0x0000_22C2
  ├── FILETYPE (0x0002)
  ├── EXTENTS (0x0040)
  ├── 64BIT (0x0080)
  ├── FLEX_BG (0x0200)
  └── CSUM_SEED (0x2000)
s_feature_ro_compat      0x064    0x0000_046B
  ├── SPARSE_SUPER (0x0001)
  ├── LARGE_FILE (0x0002)
  ├── HUGE_FILE (0x0008)
  ├── DIR_NLINK (0x0020)
  ├── EXTRA_ISIZE (0x0040)
  └── METADATA_CSUM (0x0400)
s_uuid                   0x068    5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10
s_volume_name            0x078    "x86_64-lfs"
s_last_mounted           0x088    ""（空）
s_algorithm_usage_bitmap 0x0C8    0
s_prealloc_blocks        0x0CC    0
s_prealloc_dir_blocks    0x0CD    0
s_reserved_gdt_blocks    0x0CE    511（0x01FF）
s_journal_uuid           0x0D0    0
s_journal_inum           0x0E0    8
s_journal_dev            0x0E4    0
s_last_orphan            0x0E8    0
s_hash_seed              0x0EC    5679abb6ec5349f2a0edbcb9b9017a8d
s_def_hash_version       0x0FC    1（half_md4）
s_jnl_backup_type        0x0FD    1（inode blocks）
s_desc_size              0x0FE    64（0x0040）
s_default_mount_opts     0x100    0x0000_000C（user_xattr + acl）
s_first_meta_bg          0x104    0
s_mkfs_time              0x108    1,767,225,600
s_jnl_blocks[17]         0x10C    ...
s_blocks_count_hi        0x150    0
s_r_blocks_count_hi      0x154    0
s_free_blocks_count_hi   0x158    0
s_min_extra_isize        0x15C    32
s_want_extra_isize       0x15E    32
s_flags                  0x160    0x1（signed_directory_hash）
s_checksum_type          0x175    1（crc32c）
s_checksum_seed          0x270    0xF209_FCDF
s_orphan_file_inum       0x278    12
```

```text
ext4 布局与组描述符（实际）
├── 块大小 4096 B；总块数 1,048,576；块组数 32
├── 每组块数 32,768；每组 inode 数 8,192
├── 每组 inode 表块数 512（512 × 256 B = 128 KiB）
├── 日志：inode 8，总大小 64 MiB（16,384 块），journal start=0，sequence=1
├── GDT 位于块 1（64 字节描述符，支持 64bit）
├── Group 0 描述符（块 1 偏移 0）
│   ├── bg_block_bitmap_lo = 0x201（块 513）
│   ├── bg_inode_bitmap_lo = 0x211（块 529）
│   ├── bg_inode_table_lo  = 0x221（块 545）
│   ├── bg_free_blocks_count_lo = 0
│   ├── bg_free_inodes_count_lo = 0
│   ├── bg_used_dirs_count_lo = 363（0x16B）
│   ├── bg_flags = 0x0004（INODE_ZEROED）
│   └── bg_itable_unused_lo = 0
├── Group 1 描述符（块 1 偏移 64）
│   ├── bg_block_bitmap_lo = 0x202（flex_bg 共享块 514）
│   ├── bg_inode_bitmap_lo = 0x212（块 530）
│   ├── bg_inode_table_lo  = 0x421（块 1057）
│   ├── bg_free_blocks_count_lo = 0
│   ├── bg_free_inodes_count_lo = 6109（0x17DD）
│   ├── bg_used_dirs_count_lo = 104（0x68）
│   ├── bg_flags = 0x0004（INODE_ZEROED）
│   └── bg_itable_unused_lo = 6109
├── Group 2 描述符（块 1 偏移 128）
│   ├── bg_block_bitmap_lo = 0x203
│   ├── bg_inode_bitmap_lo = 0x213
│   ├── bg_inode_table_lo  = 0x621
│   ├── bg_free_blocks_count_lo = 0
│   ├── bg_free_inodes_count_lo = 8192
│   ├── bg_used_dirs_count_lo = 0
│   ├── bg_flags = 0x0005（INODE_UNINIT | INODE_ZEROED）
│   └── bg_itable_unused_lo = 8192
└── Group 15/16/31（示例）
    ├── Group 15：free_blocks=16384，free_inodes=8192，flags=0x5
    ├── Group 16：free_blocks=24544，free_inodes=8192，flags=0x5
    └── Group 31：free_blocks=32768，free_inodes=8192，flags=0x5
```

```text
ext4 inode（256 字节；实际根 inode 2 与 /boot/bzImage-7.1.8 inode 10255）
字段                     偏移     根 inode 2             bzImage inode 10255
─────────────────────────────────────────────────────────────────────────────────────
i_mode                   0x000    0o040755（目录）        0o100644（普通文件）
i_uid                    0x002    0                     0
i_size_lo                0x004    4096                  15,565,824
i_atime                  0x008    0                     1,767,225,600
i_ctime                  0x00C    0                     1,767,225,600
i_mtime                  0x010    1,767,225,600         1,767,225,600
i_dtime                  0x014    0                     0
i_gid                    0x018    0                     0
i_links_count            0x01A    17                    1
i_blocks_lo              0x01C    8（4096 B）            30,408（15,568,896 B）
i_flags                  0x020    0x0008_0000（EXTENTS） 0x0008_0000（EXTENTS）
i_osd1                   0x024    0                     0
i_block[15]              0x028    extent header + 1 项   extent header + 1 项
  ├── eh_magic           0x028    0xF30A                0xF30A
  ├── eh_entries         0x02A    1                     1
  ├── eh_max             0x02C    4                     4
  ├── eh_depth           0x02E    0                     0
  └── extent[0]          0x028+12
      ├── ee_block       0                     0
      ├── ee_len         1（4096 B）            3801（15,568,896 B）
      ├── ee_start_hi    0                     0
      └── ee_start_lo    8737（0x2221）        169927（0x297C7）
i_generation             0x064    0                     0
i_file_acl_lo            0x068    0                     0
i_size_high              0x06C    0                     0
i_obso_faddr             0x070    0                     0
i_osd2                   0x074    ...
i_extra_isize            0x080    32                    32
i_checksum_lo            0x07C    0xEE1F                ...
i_ctime_extra            0x084    ...
i_mtime_extra            0x088    ...
i_atime_extra            0x08C    ...
i_crtime                 0x090    1,767,225,600         1,767,225,600
i_crtime_extra           0x094    ...
i_version_hi             0x098    ...
i_projid                 0x09C    0                     0
```

```text
实际目录/文件项（ext4）
├── 根目录（inode 2，数据块 8737）
│   ├── "."（inode 2）、".."（inode 2）
│   ├── lost+found（inode 11）
│   ├── etc（13）、bin（101）、root（102）、sys（103）、lib64（104）
│   ├── tmp（126）、sbin（127）、var（163）、lib（173）、usr（187）
│   ├── boot（inode 10254）、proc（10258）、dev（10259）、home（10260）、run（10275）
├── /boot（inode 10254，目录，数据块 169926）
│   ├── bzImage-7.1.8（inode 10255，15,565,824 B，extent 块 169927/3801 块）
│   ├── System.map-7.1.8（inode 10256，9,732,938 B，extent 块 173728/2377 块）
│   └── config-7.1.8（inode 10257，146,980 B，extent 块 176105/36 块）
├── /etc/fstab（inode 58，192 B，extent 块 9033/1 块）
│   ├── /dev/vda2 / ext4 defaults 0 0
│   ├── proc /proc proc defaults 0 0
│   ├── sysfs /sys sysfs defaults 0 0
│   ├── devpts /dev/pts devpts gid=5,mode=620 0 0
│   ├── tmpfs /tmp tmpfs defaults 0 0
│   └── tmpfs /run tmpfs mode=0755 0 0
├── /sbin/init（inode 133，符号链接，size=26，fast symlink）
│   └── "../usr/lib/systemd/systemd"
└── 说明：所有 inode 时间戳为 1,767,225,600（2026-01-01 00:00:00 UTC），
    与 FAT volume_id 0x6955B900 相同（mke2fs/mkfs.fat 构建时间）。
```

### 8.4 根盘引导数据流（OVMF -> GRUB -> ext4 -> bzImage）

```text
块设备与分区发现
├── QEMU 创建 virtio-blk-pci（00:02.0），后端 lfs-x86_64-disk.img（snapshot=on）
├── OVMF DXE 通过 virtio-blk 读取 GPT
│   ├── 保护 MBR -> GPT Header LBA 1
│   ├── 分区项：p1 EFI System（LBA 2048）、p2 LFS root（LBA 133120）
│   ├── 识别 p1 FAT32 ESP
│   └── 找到 /EFI/BOOT/BOOTX64.EFI（簇 5..8460）
├── GRUB 通过 UEFI Block I/O 读取 p2 ext4
│   ├── search --file /boot/bzImage-7.1.8 -> root=hd0,gpt2
│   ├── 读取 ext4 superblock（UUID 5b1e7a3c-...）
│   ├── 解析 inode 10255（/boot/bzImage-7.1.8）
│   └── 读取 extent 块 169927..173727（3801 × 4096 B）
└── Linux 内核通过 virtio-blk 读取 p2
    ├── virtio_blk capacity=8,525,824 扇区
    ├── 分区解析：vda1（FAT32）、vda2（ext4）
    └── ext4 挂载 vda2（UUID 5b1e7a3c-...），/etc/fstab 使用 /dev/vda2
```

## 9. Linux 启动时各设备编程/消费顺序（贯穿视图）

```text
阶段 0：QEMU 进程创建（qemu-system-x86_64 启动）
├── machine q35 初始化
│   ├── 创建 Q35 MCH（00:00.0）+ PCIe root bus "pcie.0"
│   ├── 创建 ICH9 LPC（00:1F.0），挂接 ISA 总线、RTC、PM、PIRQ
│   ├── 创建 ICH9 AHCI（00:1F.2）、ICH9 SMBus（00:1F.3）
│   ├── 创建 8259 PIC、IOAPIC、PIT、HPET、i8042、8250 UART、并口
│   ├── 创建 fw_cfg（0x510）
│   └── 创建默认 std VGA（00:01.0）
├── 加载 pflash0/pflash1（pc_system_flash_map）
│   ├── pflash0 @0xFFC8_4000（3,653,632 B）
│   ├── pflash1 @0xFFC0_0000（540,672 B）
│   └── 复制 pflash0 最后 128 KiB 到 ISA BIOS @0xF0000
├── 加载 -device virtio-blk-pci（00:02.0）与 virtio-net-pci（00:03.0）
└── CPU 复位：CS:IP=F000:FFF0 -> 0xFFFF_FFF0

阶段 1：OVMF SEC/PEI/DXE/BDS（UEFI 64-bit）
├── 从 pflash0 reset vector 执行
├── 初始化内存、芯片组、PCIe ECAM（MCH 0x60 = 0xE0000001）
├── 通过 fw_cfg 读取 etc/e820、etc/smbios/*、etc/acpi/*
├── 枚举 PCI：读取 00:00.0..00:1F.3 配置空间
├── 分配 BAR：
│   ├── VGA BAR0 0x8000_0000，BAR2 0x8104_3000，ROM 0xFFFF_0000
│   ├── virtio-blk BAR0 0x6000，BAR1 0x8104_2000，BAR4 0xC0_0000_0000
│   ├── virtio-net BAR0 0x60E0，BAR1 0x8104_1000，BAR4 0xC0_0000_4000
│   ├── AHCI BAR4 0x60C0，BAR5 0x8104_0000
│   └── SMBus BAR4 0x6080
├── 初始化 GOP：VGA 1280×800×32 @0x8000_0000
├── 构建 ACPI 表（通过 fw_cfg etc/acpi/tables + etc/table-loader）
│   └── 放置 RSDP/XSDT/FACP/DSDT/FACS/APIC/HPET/MCFG/WAET/BGRT 到 guest RAM
├── 构建 SMBIOS 表（2.8，0x1F58_8000）
├── 建立 EFI System Table（0x1F5E_C018）与 Configuration Table（0x1F5E_CC98）
├── BdsDxe 枚举块设备 -> virtio-blk 00:02.0 识别为 "UEFI Misc Device"
│   └── 生成 Boot0001，设备路径 PciRoot(0x0)/Pci(0x2,0x0)
└── 读取 GPT p1 ESP -> LoadImage/StartImage /EFI/BOOT/BOOTX64.EFI

阶段 2：GRUB standalone x86_64-efi（UEFI 64-bit）
├── 入口 0x1000，运行内嵌 grub.cfg（timeout=0）
├── 加载模块：part_gpt/part_msdos/fat/ext2/normal/linux/boot/search/...
├── echo GRUB_START
├── search --no-floppy --file --set=root /boot/bzImage-7.1.8
│   └── 读 GPT p2 ext4 -> GRUB_ROOT=hd0,gpt2
├── linux /boot/bzImage-7.1.8 root=/dev/vda2 rw console=ttyS0 earlycon
│   loglevel=2 panic=-1 init=/sbin/init
│   ├── 读取 ext4 inode 10255 / extent 169927..173727
│   ├── 解析 PE/COFF 头（e_lfanew=0x40，Machine=0x8664）
│   ├── grub_efi_load_image 加载 bzImage 映像
│   ├── LoadOptions = "BOOT_IMAGE=/boot/bzImage-7.1.8 root=/dev/vda2 ..."
│   └── echo GRUB_LINUX_OK
└── boot -> grub_efi_start_image -> PE 入口 0xED099E（efi_pe_entry）

阶段 3：Linux EFI stub（UEFI 64-bit）
├── efi_pe_entry(handle, systab) -> efi_stub_entry(handle, systab, NULL)
├── efi_allocate_bootparams：
│   ├── 分配 4 KiB boot_params，清零
│   ├── 设置 root_flags=1、vid_mode=0xFFFF、type_of_loader=0x21、
│   │   initrd_addr_max=INT_MAX
│   ├── efi_convert_cmdline(LoadOptions) -> ASCII cmdline @0x1DE4_3B18
│   └── hdr.cmd_line_ptr=0x1DE4_3B18
├── parse_options(cmdline)：解析 root=/dev/vda2、console=ttyS0、earlycon、loglevel=2
├── efi_setup_5level_paging()：qemu64 无 LA57，保持 4-level
├── efi_decompress_kernel：
│   ├── 读 EFI RNG seed -> KASLR 物理地址
│   ├── 实际解压内核物理基址 0x0980_0000（Kernel code）
│   └── 返回 kernel_entry
├── efi_load_initrd：无 initrd（cmdline 无 initrd=）
├── efi_get_secureboot() -> 2（disabled）
├── efi_random_get_seed()（RNG seed）
├── setup_graphics()：GOP -> screen_info（1280×800×32 @0x8000_0000）
├── setup_efi_pci()：保留 VGA/virtio-net option ROM 为 2 个 SETUP_PCI 节点
│   └── hdr.setup_data = 0x1DD4_1018
├── exit_boot：
│   ├── allocate_e820（21 条 < 128，无需 e820ext）
│   ├── efi_exit_boot_services -> ExitBootServices
│   ├── exit_boot_func 填 efi_info（EL64/systab/memmap 108×48B）
│   ├── alt_mem_k=32768
│   └── setup_e820 -> boot_params.e820_table[21]
├── efi_5level_switch()
└── enter_kernel：RSI=boot_params，跳转解压内核入口 0x0980_0000

阶段 4：Linux 解压内核早期（long mode）
├── x86_64_start_kernel：
│   ├── clear_bss / idt_setup_early_handler
│   ├── copy_bootdata -> boot_params（复制 4 KiB）
│   ├── load_ucode_bsp
│   └── x86_64_start_reservations -> start_kernel
├── start_kernel -> setup_arch：
│   ├── parse_boot_params（cmdline、screen_info、e820）
│   ├── e820__memory_setup：读取 21 条 e820，打印 BIOS-provided RAM map
│   ├── efi_init：解析 EFI systab/config table/memmap（108 项）
│   ├── early_acpi_boot_init：扫描 RSDP/XSDT/FACP/DSDT/APIC/HPET/MCFG/WAET/BGRT
│   ├── acpi_boot_init：
│   │   ├── MADT：LAPIC 0xFEE0_0000、IOAPIC 0xFEC0_0000（24 pins）、ISO
│   │   ├── HPET：0xFED0_0000，3 timers，100 MHz
│   │   ├── MCFG：ECAM 0xE000_0000（256 MiB）
│   │   └── FADT：SCI=9、PM1a=0x600、PM1a_CNT=0x604、PM_TMR=0x608、GPE0=0x620
│   ├── init_apic_mappings / setup_local_APIC
│   ├── io_apic_init_mappings / setup_IO_APIC（24 pins，MADT ISO）
│   ├── e820__reserve_resources / e820__setup_pci_gap
│   └── PCI 枚举（ACPI PCI0）：
│       ├── ECAM 0xE000_0000 -> 配置空间读取
│       ├── 00:00.0 MCH、00:01.0 VGA、00:02.0 virtio-blk、00:03.0 virtio-net
│       ├── 00:1F.0 LPC、00:1F.2 AHCI、00:1F.3 SMBus
│       └── ACPI _PRT/_OSC、BAR 分配、MSI/MSI-X 分配

阶段 5：设备驱动初始化（initcall/模块）
├── ACPI 按钮：LNXPWRBN:00 -> input0（Power Button）
├── 8250 UART：ttyS0 @0x3F8 IRQ4，console=ttyS0，earlycon
├── virtio-blk：modern BAR4，MSI-X 2 vectors（IRQ24/25），vda
│   ├── 读 virtio_blk_config：capacity=8,525,824，blk_size=512，num_queues=1
│   ├── 分区：vda1（FAT32）、vda2（ext4）
│   └── 请求队列：queue_size=256，virtqueue split ring
├── AHCI：BAR5 0x8104_0000，MSI IRQ26，6 ports
│   ├── CAP=0xC014_1F05，PI=0x3F，VS=0x0001_0000
│   └── ata3 QEMU DVD-ROM -> sr0
├── i8042：0x60/0x64，IRQ1/12，KBD + MOU
├── RTC：0x70/0x71，IRQ8，rtc0
├── SMBus：BAR4 0x6080，IRQ16，i801_smbus -> i2c-0
├── virtio-net：modern BAR4，MSI-X 4 vectors（IRQ27/28/29），enp0s3
└── ext4：挂载 vda2（UUID 5b1e7a3c-...），根文件系统

阶段 6：用户态 systemd（PID 1）
├── systemd 261.2，hostname x86-64
├── 挂载 /proc /sys /dev /tmp /run
├── systemd-networkd：10-eth0.network（10.0.2.15/24，enp0s3）
├── systemd-resolved：127.0.0.53
├── serial-getty@ttyS0 -> agetty -> login
└── root/linx -> bash-5.3

阶段 7：关机（poweroff）
├── systemctl poweroff -> systemd 请求内核 poweroff
├── 内核 ACPI S5：
│   ├── 写 PM1a_CNT（0x604）SLP_TYP=0（_S5 包）+ SLP_EN=1（0x2000）
│   ├── ICH9 acpi_pm_cnt_write 检测 SLP_EN -> qemu_system_shutdown_request
│   └── QEMU 退出（exit=0）
└── 日志：DISKBOOT_CHECK_DONE -> qemu exit=0
```

## 10. 关键源码位置索引

```text
QEMU（src/targets/linx64/qemu-linx/，工作区 VERSION=10.2.50）
├── hw/i386/pc_q35.c
│   ├── pc_q35_init()（约 131 行）
│   ├── pc_q35_machine_options()（约 355 行）
│   └── default_display/default_nic/no_floppy/max_cpus 等
├── hw/i386/pc.c
│   ├── pc_basic_device_init()（约 1134 行）
│   ├── pc_superio_init()（约 1079 行）
│   ├── pc_memory_init()（约 831 行）
│   ├── pc_pci_hole64_start()（约 1024 行）
│   └── pc_vga_init() / pc_nic_init()
├── hw/i386/pc_sysfw.c
│   ├── pc_system_flash_create() / pc_system_flash_map()
│   ├── pc_isa_bios_init()（最后 128 KiB 复制到 0xF0000）
│   └── FLASH_SECTOR_SIZE=4096
├── hw/i386/fw_cfg.c + hw/i386/fw_cfg.h
│   ├── fw_cfg_arch_create()（0x510/0x514；NB_CPUS/RAM_SIZE/ACPI/HPET/NUMA）
│   ├── fw_cfg_add_e820()（etc/e820）
│   ├── fw_cfg_build_smbios()（etc/smbios/*）
│   ├── fw_cfg_add_acpi_dsdt()（FWCF/QEMU0002）
│   └── FW_CFG_IO_BASE=0x510
├── hw/pci-host/q35.c + include/hw/pci-host/q35.h
│   ├── q35_host_initfn() / q35_host_realize()
│   ├── mch_update_pciexbar()（MCH 0x60）
│   ├── mch_update_pam() / mch_update_smram() / mch_update_ext_tseg_mbytes()
│   ├── mch_reset() / mch_realize()
│   ├── MCH_HOST_BRIDGE_PCIEXBAR=0x60、PAM0=0x90、SMRAM=0x9D、ESMRAMC=0x9E
│   └── Q35_PCI_HOST_HOLE64_SIZE_DEFAULT=1<<35
├── hw/isa/lpc_ich9.c + include/hw/southbridge/ich9.h
│   ├── ich9_lpc_realize() / ich9_lpc_reset()
│   ├── ich9_lpc_pmbase_sci_update()（PMBASE/ACPI_CTRL/SCI）
│   ├── ich9_lpc_rcba_update()（RCBA）
│   ├── ich9_lpc_sci_irq()（SCI_IRQ_SEL -> 9/10/11/20/21）
│   ├── ich9_lpc_machine_ready()（config 0x82 COM1/LPT 标志）
│   ├── build_ich9_isa_aml()（PIRQ/PRQA..PRQH）
│   └── ICH9_LPC_PMBASE=0x40、ACPI_CTRL=0x44、PIRQA=0x60、RCBA=0xF0
├── hw/acpi/ich9.c + hw/acpi/core.c + include/hw/acpi/acpi.h
│   ├── ich9_pm_init() / ich9_pm_add_properties()
│   ├── acpi_pm1_cnt_write()（S5/S3/S4）
│   ├── acpi_pm1_evt_* / acpi_pm_tmr_* / acpi_gpe_*
│   └── PM1_STS/EN/CNT/TMR 位定义
├── hw/timer/hpet.c + include/hw/timer/hpet.h
│   ├── hpet_realize()（capability 0x8086a001 | ...）
│   ├── hpet_reset()（timer config/intcap）
│   ├── hpet_ram_read/write（HPET_ID/CFG/STATUS/COUNTER/TN）
│   └── HPET_BASE=0xfed00000、HPET_CLK_PERIOD=10ns
├── hw/timer/i8254.c + hw/timer/i8254_common.c + include/hw/timer/i8254.h
│   ├── pit_ioport_read/write()
│   ├── pit_load_count() / pit_get_count()
│   └── PIT_FREQ=1193182
├── hw/intc/ioapic.c + hw/intc/ioapic_internal.h + include/hw/intc/ioapic.h
│   ├── ioapic_mem_read/write()（IOREGSEL/IOWIN/REDTBL）
│   ├── ioapic_realize()（IOAPIC_VER_DEF=0x20）
│   └── IOAPIC_NUM_PINS=24
├── hw/intc/apic.c + hw/intc/apic_common.c + include/hw/i386/apic_internal.h
│   ├── apic_register_read/write()
│   ├── apic_timer_update() / apic_local_deliver()
│   ├── APIC_LVT_NB=6、version=0x14
│   └── APIC_DEFAULT_ADDRESS=0xfee00000
├── hw/intc/i8259.c（i8259_init/双片级联）
├── hw/char/serial.c + hw/char/serial-isa.c
│   ├── serial_ioport_read/write()
│   ├── serial_isa_realizefn()
│   └── isa_serial_io[]/isa_serial_irq[]（0x3f8/4 等）
├── hw/rtc/mc146818rtc.c + include/hw/rtc/mc146818rtc_regs.h
│   ├── rtc_ioport_read/write()
│   ├── rtc_build_aml()（RTC_/PNP0B00）
│   └── CMOS 寄存器索引/位定义
├── hw/input/pckbd.c（i8042 命令/状态、i8042_build_aml KBD_/MOU_）
├── hw/char/parallel.c（并口寄存器、parallel_isa_build_aml LPT1）
├── hw/ide/ich.c + hw/ide/ahci.c + hw/ide/ahci-internal.h
│   ├── pci_ich9_ahci_realize()（ports=6、BAR4/BAR5、MSI@0x80、SATA@0xA8）
│   ├── ahci_reg_init()（CAP/PI/VS）
│   ├── ahci_port_read/write()（PxCLB..PxCI）
│   └── AHCI_MEM_BAR_SIZE=0x1000、AHCI_MAX_SG=168
├── hw/i2c/smbus_ich9.c + hw/i2c/pm_smbus.c + hw/i2c/smbus_eeprom.c
│   ├── ich9_smbus_realize() / ich9_smbus_write_config()（HOSTC）
│   ├── pm_smbus_ops（HST_STS/HST_CNT/...）
│   └── smbus_eeprom_init()（0x50..0x57）
├── hw/display/vga-pci.c + hw/display/vga.c + include/hw/display/bochs-vbe.h
│   ├── pci_std_vga_realize()（BAR0 VRAM、BAR2 MMIO）
│   ├── pci_std_vga_mmio_region_init()（EDID/IOPORT/BOCHS/QEXT）
│   ├── vbe_ioport_read/write()
│   └── PCI_VGA_* 偏移定义
├── hw/virtio/virtio-pci.c + include/standard-headers/linux/virtio_pci.h
│   ├── virtio_pci_modern_regions_init()
│   ├── virtio_pci_common_read/write()
│   ├── virtio_pci_notify_write()
│   └── virtio_pci_cap / virtio_pci_common_cfg
├── hw/block/virtio-blk.c + include/standard-headers/linux/virtio_blk.h
├── hw/net/virtio-net.c + include/standard-headers/linux/virtio_net.h
├── hw/nvram/fw_cfg.c + include/hw/nvram/fw_cfg.h + include/standard-headers/linux/qemu_fw_cfg.h
├── hw/smbios/smbios.c（SMBIOS 类型 0/1/2/3/4/8/9/11/16/17/19/32/38/41/127）
├── hw/i386/acpi-build.c
│   ├── build_dsdt()（约 849 行）
│   ├── build_q35_pci0_int()（约 729 行）
│   ├── build_q35_dram_controller()（约 791 行）
│   ├── build_hpet_aml()（约 384 行）
│   ├── build_madt() / build_fadt() / build_mcfg() / build_hpet() / build_waet()
│   └── acpi_build() / acpi_build_update()
├── target/i386/cpu.c
│   ├── builtin_x86_defs["qemu64"]（约 3446 行）
│   ├── x86_cpu_reset_hold()（约 9076 行）
│   └── x86_cpu_realizefn() / feature 处理
├── target/i386/cpu.h（CPUX86State 约 2180-2297 行）
└── include/qemu/hw-version.h（QEMU_HW_VERSION="2.5+"）
```

```text
Linux 7.1.8（src/targets/x86_64/linux-7.1.8/）
├── arch/x86/boot/header.S（PE/COFF 头、setup_header、HdrS、xloadflags）
├── arch/x86/boot/compressed/head_64.S（startup_64、extract_kernel 调用）
├── arch/x86/boot/compressed/misc.c（extract_kernel）
├── arch/x86/include/uapi/asm/bootparam.h（boot_params/setup_header/efi_info）
├── arch/x86/include/uapi/asm/e820.h（e820entry/e820map）
├── arch/x86/include/uapi/asm/setup_data.h（setup_data/SETUP_PCI）
├── arch/x86/include/asm/bootparam_utils.h（sanitize_boot_params）
├── arch/x86/kernel/head64.c（x86_64_start_kernel/copy_bootdata/x86_64_start_reservations）
├── arch/x86/kernel/setup.c（setup_arch，约 884 行）
├── arch/x86/kernel/e820.c（e820__memory_setup，约 1272 行）
├── arch/x86/kernel/acpi/boot.c（acpi_boot_init/MADT/FADT/HPET/MCFG）
├── arch/x86/kernel/apic/apic.c（init_apic_mappings/setup_local_APIC）
├── arch/x86/kernel/apic/io_apic.c（setup_IO_APIC/mp_register_ioapic）
├── arch/x86/kernel/rtc.c（rtc_cmos_read/write）
├── arch/x86/kernel/ksysfs.c（/sys/kernel/boot_params/data、setup_data）
├── arch/x86/pci/common.c（pci_setup_rom/setup_data SETUP_PCI）
├── arch/x86/include/asm/apicdef.h（LAPIC 寄存器偏移）
├── arch/x86/include/asm/io_apic.h（IO_APIC_route_entry/reg_00..03）
├── drivers/firmware/efi/libstub/x86-stub.c
│   ├── efi_pe_entry()（约 1047 行）
│   ├── efi_handover_entry()（约 1054 行）
│   ├── efi_stub_entry()（约 912 行）
│   ├── efi_allocate_bootparams()（约 507 行）
│   ├── setup_e820()（约 572 行）
│   ├── exit_boot()（约 757 行）
│   ├── setup_graphics()（约 487 行）
│   └── setup_efi_pci()（约 115 行）
├── drivers/firmware/efi/libstub/gop.c（efi_setup_graphics）
├── drivers/firmware/efi/libstub/efi-stub.c（efi_exit_boot_services/efi_handle_cmdline）
├── drivers/firmware/efi/（efi_init/efi_config_parse_tables/runtime）
├── drivers/firmware/dmi_scan.c（dmi_scan_machine/dmi_present）
├── drivers/firmware/qemu_fw_cfg.c（fw_cfg sysfs 驱动）
├── drivers/acpi/pci_root.c（acpi_pci_root_add/pci_acpi_scan_root）
├── drivers/acpi/pci_mcfg.c（MCFG 解析）
├── drivers/pci/ecam.c（pci_ecam_map_bus）
├── drivers/tty/serial/8250/8250_core.c / 8250_pnp.c
├── drivers/input/serio/i8042.c
├── drivers/rtc/rtc-cmos.c
├── drivers/ata/ahci.c + drivers/ata/ahci.h
├── drivers/i2c/busses/i2c-i801.c
├── drivers/virtio/virtio_pci_modern.c
├── drivers/block/virtio_blk.c
├── drivers/net/virtio_net.c
├── drivers/pnp/pnpacpi/（PNP ACPI 枚举）
├── include/uapi/linux/virtio_pci.h / virtio_blk.h / virtio_net.h
├── include/uapi/linux/qemu_fw_cfg.h
├── include/uapi/linux/screen_info.h / edd.h
├── include/linux/efi.h（efi_memory_desc_t/efi_system_table/config table）
├── include/acpi/actbl.h / actbl1.h / actbl2.h / actbl3.h
├── fs/ext4/ext4.h（superblock/group_desc/inode/extent）
└── block/partitions/efi.h（GPT）
```

```text
工作区脚本/产物/日志/探针
├── scripts/lfs/stages/chapter11-diskboot-uefi.sh
│   ├── x86_64 分支（GRUB_FORMAT/EFI_NAME/KERNEL_CMD/FW_MARKERS）
│   ├── GRUB standalone + 内嵌 grub.cfg
│   ├── pflash code/vars 准备
│   ├── rootfs 副本 fstab + /boot/bzImage-7.1.8
│   ├── FAT32 ESP + GPT 根盘构建
│   └── QEMU -machine q35 启动 + 串口登录 + L4.done
├── scripts/lfs/stages/chapter10-kernel.sh（x86_64 bzImage 构建）
├── scripts/lfs/stages/chapter10-image.sh（ext4 根镜像）
├── build/targets/x86_64/L4.done（L4 证据/哈希/分区/结果）
├── build/targets/x86_64/lfs/boot/bzImage-7.1.8（15,565,824 B）
├── build/targets/x86_64/lfs-build/chapter11-diskboot/
│   ├── lfs-x86_64-disk.img（4,365,221,888 B）
│   └── rootfs-disk.img（4,294,967,296 B）
├── vendor/firmware/edk2-x86_64-code.fd（3,653,632 B）
├── vendor/firmware/edk2-i386-vars.fd（540,672 B）
├── build/targets/x86_64/host/grub-efi/lib/grub/x86_64-efi/（GRUB 2.14 模块）
├── logs/targets/x86_64/lfs/chapter11-diskboot-boot.log
├── logs/targets/x86_64/lfs/chapter11-diskboot-boot.clean.log
└── logs/targets/x86_64/lfs/chapter11-diskboot-firmware.log
```
