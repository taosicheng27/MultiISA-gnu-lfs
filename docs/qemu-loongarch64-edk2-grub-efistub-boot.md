<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU (LFS-loongarch64) + EDK2 LoongArch64 UEFI + GRUB + vmlinux.efi EFI stub 源码分析与启动全流程

> 版本：V1.1.0（2026-12-26）
> 目标：loongarch64（LFS 13.1-systemd，Linux 7.1.8，LoongArch 64 位 / lp64d）
> 相关脚本：`scripts/lfs/stages/chapter10-kernel.sh`、`chapter10-image.sh`、`chapter11-diskboot.sh`、`chapter11-diskboot-uefi.sh`
> 相关源码：`src/targets/loongarch64/linux-7.1.8/`、`drivers/firmware/efi/libstub/`、`src/targets/linx64/qemu-linx/hw/loongarch/`、`src/targets/linx64/qemu-linx/target/loongarch/`、`scripts/lfs/rootfs-fix.sh`

本文从 **loongarch64 配置、LoongArch Linux 内核（vmlinux.elf / vmlinux.efi）构建、ext4 根镜像、EDK2 LoongArch64 UEFI pflash + GRUB standalone + PE/EFI stub、GPT 磁盘、QEMU virt 启动、内核重定位到 systemd 登录** 等层面，用文本树说明 `QEMU (LFS-loongarch64)` 通过 `EDK2 LoongArch64 + GRUB + EFI stub + ext4 根盘` 启动 LFS-loongarch64 的全流程。

## 1. 相关源码与组件总览

```text
$WORKSPACE/
├── config/targets/loongarch64/
│   ├── target.env                        # loongarch64 目标变量（triplet/arch/vmlinux.elf）
│   ├── components.lock                   # 目标锁
│   └── lfs-stages.tsv                    # 31 阶段清单（全部 done）
├── scripts/lfs/
│   ├── 00-env.sh                         # 目标环境/路径解析
│   ├── rootfs-fix.sh                     # systemd 账号/网络/resolved/ttyS0+ttyAMA0/root
│   ├── rootfs-stage.sh                   # rootfs 裁剪/strip/gdb/hwdb/断言
│   └── stages/
│       ├── chapter10-kernel.sh           # vmlinux.elf + vmlinux.efi 构建 + initramfs 冒烟
│       ├── chapter10-image.sh            # lfs-loongarch64.img ext4 镜像 + -kernel 冒烟
│       ├── chapter11-diskboot.sh         # 非 linx 目标 -> exec chapter11-diskboot-uefi.sh
│       └── chapter11-diskboot-uefi.sh    # EDK2 LoongArch64 + GRUB + vmlinux.efi EFI stub GPT 根盘
├── patches/targets/loongarch64/          # 目标补丁（工具链等；L4 由共享脚本完成）
├── vendor/lfs13.1sd/grub-2.14.tar.xz     # 官方 GNU GRUB 2.14 纯源码包
├── scripts/build-grub-efi.sh             # 纯源码构建 grub-mkstandalone 与 loongarch64-efi 模块
├── build/targets/loongarch64/host/grub-efi/
│   ├── bin/grub-mkstandalone             # 纯源码编译产出的 GRUB 2.14 工具
│   └── lib/grub/loongarch64-efi/        # loongarch64-efi 目标模块（*.mod）
├── vendor/firmware/
│   ├── edk2-loongarch64-code.fd          # EDK2 LoongArch64 UEFI code（pflash0，16 MiB）
│   └── edk2-loongarch64-vars.fd          # EDK2 LoongArch64 vars 模板（pflash1，16 MiB，清零）
├── src/targets/linx64/qemu-linx/hw/loongarch/   # patched QEMU loongarch virt 源码
│   ├── virt.c                            # virt_firmware_init / pflash 映射 / fw_cfg / 内存
│   ├── boot.c                            # loongarch_direct_kernel_boot / firmware boot / fw_cfg
│   ├── virt-fdt-build.c                  # QEMU 构建 FDT（FDT_BASE）
│   └── virt-acpi-build.c                 # QEMU 构建 ACPI 表
├── src/targets/linx64/qemu-linx/target/loongarch/
│   └── cpu.c                             # CPU reset PC = 0x1c000000（pflash0）
├── src/targets/loongarch64/
│   ├── linux-7.1.8/                      # Linux 7.1.8 loongarch 内核源码树
│   │   ├── arch/loongarch/kernel/head.S      # Image 头（MZ/LINUX_PE_MAGIC）+ kernel_entry
│   │   ├── arch/loongarch/kernel/efi-header.S# PE/COFF EFI header（LOONGARCH64）
│   │   ├── arch/loongarch/kernel/image-vars.h# __efistub_kernel_entry/asize/fsize 别名
│   │   ├── arch/loongarch/kernel/relocate.c  # relocate_kernel / KASLR / RELA+RELR
│   │   ├── arch/loongarch/kernel/vmlinux.lds.S # VMLINUX_LOAD_ADDRESS / _kernel_entry/asize/fsize
│   │   ├── arch/loongarch/kernel/setup.c     # setup_arch / fdt_setup / platform_init / bootcmdline_init
│   │   ├── arch/loongarch/kernel/efi.c       # efi_init / efi_fdt_pointer / runtime
│   │   ├── arch/loongarch/include/asm/efi.h  # EFI_ALLOC_ALIGN=64K / EFI_KIMG_PREFERRED_ADDRESS
│   │   ├── arch/loongarch/include/asm/stackframe.h # SETUP_TWINS/MODES/DMWINS/JUMP_VIRT_ADDR
│   │   ├── drivers/firmware/efi/libstub/efi-stub-entry.c # efi_pe_entry
│   │   ├── drivers/firmware/efi/libstub/efi-stub.c       # efi_stub_common
│   │   ├── drivers/firmware/efi/libstub/loongarch-stub.c # efi_relocate_kernel / handle_kernel_image / kernel_entry_address
│   │   ├── drivers/firmware/efi/libstub/loongarch.c      # efi_boot_kernel / efi_get_kimg_kaslr_address
│   │   └── init/main.c                   # start_kernel -> kernel_init
│   └── gdb-18.1/                         # 目标 gdb 源码
├── build/targets/loongarch64/
│   ├── lfs/boot/vmlinux-7.1.8.elf        # 直接 -kernel 启动产物（50,206,024 B）
│   ├── lfs/boot/vmlinux-7.1.8.efi        # L4 UEFI stub PE 产物（50,138,112 B）
│   ├── lfs-build/chapter10-image/lfs-loongarch64.img # 4 GiB ext4 根镜像
│   └── lfs-build/chapter11-diskboot/
│       ├── lfs-loongarch64-disk.img      # GPT 根盘（p1 ESP + p2 ext4 root）
│       └── rootfs-disk.img               # fstab=/dev/vda2 + /boot/vmlinux-7.1.8.efi
├── build/targets/loongarch64/L4.done     # L4 证据（SHA256/分区/结果）
├── logs/targets/loongarch64/lfs/
│   ├── chapter11-diskboot-firmware.log
│   ├── chapter11-diskboot-boot.log
│   └── chapter11-diskboot-boot.clean.log
└── images/targets/loongarch64/
    ├── lfs-loongarch64.img
    └── lfs-loongarch64-disk.img
```

> 说明：
> - QEMU 使用宿主 `qemu-system-loongarch64`（Debian QEMU 10.0.13），`-machine virt`（默认 CPU 为 LoongArch LA464）。
> - QEMU loongarch virt **没有内置默认固件**（`-bios default` 报 `Could not find ROM image 'default'`）；
>   L4 通过 `-drive if=pflash` 提供工作区纯源码构建的 `vendor/firmware/edk2-loongarch64-code.fd`
>   （16,777,216 bytes）作为 pflash0，vars 模板 `vendor/firmware/edk2-loongarch64-vars.fd`（16,777,216 bytes）清零作为 pflash1。
> - 固件由 `scripts/bootstrap/65-build-firmware.sh` 从 `vendor/src/edk2`（`OvmfPkg/LoongArchVirt`）纯源码构建，GRUB 由 `scripts/build-grub-efi.sh` 从 `vendor/lfs13.1sd/grub-2.14.tar.xz` 纯源码构建。工作区未保留 EDK2/GRUB 上游完整源码树，
>   因此对它们按“QEMU 源码加载逻辑 + 生成脚本 + 固件/GRUB 行为与启动日志 + 客体内核源码”展开。
> - `chapter11-diskboot` 运行时中间产物 `BOOTLOONGARCH64.EFI`、`fw-code.fd`、`fw-vars.fd`
>   记录在 `L4.done`/日志中；当前构建目录保留最终磁盘与 `rootfs-disk.img`。
> - 注意目标变量 `TARGET_KERNEL_BOOT_IMAGE=boot/vmlinux-7.1.8.elf` 用于 chapter10 直接 `-kernel` 冒烟/测试；
>   L4 UEFI 路径使用 `chapter10-kernel` 额外构建并安装的 `$LFS/boot/vmlinux-7.1.8.efi`（EFI stub PE 镜像）。

## 2. loongarch64 目标配置与阶段入口

```text
config/targets/loongarch64/target.env
├── TARGET_NAME=loongarch64
├── TARGET_ARCH_LABEL=loongarch64
├── TARGET_TRIPLET=loongarch64-unknown-linux-gnu
├── TARGET_BUILD_TRIPLET=x86_64-pc-linux-gnu
├── TARGET_KERNEL_ARCH=loongarch
├── TARGET_KERNEL_ROOT=src/targets/loongarch64/linux-7.1.8
├── TARGET_KERNEL_VERSION=7.1.8
├── TARGET_KERNEL_CONFIG=defconfig
├── TARGET_KERNEL_ARTIFACT=vmlinux.elf
├── TARGET_KERNEL_BOOT_IMAGE=boot/vmlinux-7.1.8.elf
├── TARGET_IMAGE_FILE=lfs-loongarch64.img
├── TARGET_MESON_CPU_FAMILY=loongarch64
├── TARGET_DYNAMIC_LOADER=ld-linux-loongarch-lp64d.so.1
├── TARGET_DYNAMIC_LOADER_PATH=/lib64/ld-linux-loongarch-lp64d.so.1
├── TARGET_ELF_MACHINE=0x102
├── TARGET_LIBDIR=/usr/lib64
├── TARGET_SLIBDIR=/lib64
├── TARGET_RTLDDIR=/lib64
├── TARGET_LIBC_SO_PATH=/lib64/libc.so.6
├── TARGET_GLIBC_LIBDIR=/usr/lib64
├── TARGET_MIN_KERNEL=5.19
├── TARGET_QEMU_USER=qemu-loongarch64
├── TARGET_QEMU_SYSTEM=qemu-system-loongarch64
├── TARGET_QEMU_USER_STATIC=qemu-loongarch64-static
├── TARGET_HAS_LINX_OVERLAY=0             # 主流架构分支
├── TARGET_CONFORMANCE=L4
├── TARGET_OS_NAME="LoongArch64 LFS"
├── TARGET_OS_ID=loongarch64-lfs
├── TARGET_ROOT=build/targets/loongarch64
└── TARGET_IMAGES_ROOT=images/targets/loongarch64

target.env 启动链注释（Phase 2 探针结论）：
├── QEMU loongarch virt 没有内置默认固件（-bios default 失败）
├── 无 -bios 时 -kernel 直接按 Linux LoongArch Image（MZ/PE 头 + linux_pe_magic）或 ELF 装载
└── 或通过外部 EDK2 UEFI 固件（/usr/share/qemu-efi-loongarch64/QEMU_EFI.fd）经 fw_cfg 传 kernel/cmdline/initrd

make lfs TARGET=loongarch64
└── scripts/lfs/run-lfs.sh --target loongarch64
    ├── 读取 config/targets/loongarch64/lfs-stages.tsv（31 阶段）
    ├── chapter05 × 5  -> $LFS/tools 交叉工具链（loongarch64-unknown-linux-gnu-*）
    ├── chapter06 × 21 -> $LFS 基础系统 + 自举 gcc/g++
    ├── chapter07-chroot
    ├── chapter08-system -> chapter08-extra-packages.sh
    ├── chapter10-kernel -> vmlinux-7.1.8.elf + vmlinux-7.1.8.efi
    ├── chapter10-image  -> lfs-loongarch64.img
    └── chapter11-diskboot -> exec chapter11-diskboot-uefi.sh
        └── EDK2 LoongArch64 UEFI + GRUB loongarch64-efi + vmlinux.efi EFI stub + ext4 root GPT 根盘
```

## 3. 内核构建：Linux 7.1.8 loongarch vmlinux.elf / vmlinux.efi

```text
scripts/lfs/stages/chapter10-kernel.sh（TARGET_HAS_LINX_OVERLAY=0 -> Mainstream 分支）
├── lfs_ensure_kernel_source "$TARGET_KERNEL_ROOT"
│   ├── vendor/lfs13.1sd/linux-7.1.8.tar.xz
│   └── 解包到 src/targets/loongarch64/linux-7.1.8
├── BUILD=build/targets/loongarch64/lfs-build/kernel-7.1.8
├── MAKE_KERNEL=(make -C $KERNEL_ROOT O=$BUILD ARCH=loongarch HOSTCC=cc HOSTCXX=c++
│               CROSS_COMPILE=$LFS/tools/bin/loongarch64-unknown-linux-gnu-)
├── make defconfig
├── scripts/config --file $BUILD/.config --enable ...
│   ├── 通用：DEVTMPFS、DEVTMPFS_MOUNT、TMPFS、PROC_FS、SYSFS、
│   │   BLK_DEV_INITRD、EXT4_FS、BLK_DEV_LOOP、CGROUPS、NAMESPACES、
│   │   EPOLL/SIGNALFD/TIMERFD/EVENTFD/AIO/INOTIFY/FANOTIFY、
│   │   SYSVIPC/POSIX_MQUEUE/SECCOMP、VIRTIO/VIRTIO_PCI/VIRTIO_MMIO/
│   │   VIRTIO_BLK/VIRTIO_NET、SERIAL_EARLYCON 等
│   └── loongarch 专属：SERIAL_8250、SERIAL_8250_CONSOLE、EFI、EFI_STUB、EFI_ZBOOT
├── make olddefconfig
├── 断言：
│   ├── DEVTMPFS/EXT4_FS/CGROUPS/VIRTIO_BLK/VIRTIO_NET 等为 y
│   ├── CONFIG_SERIAL_8250_CONSOLE=y
│   └── CONFIG_EFI=y、CONFIG_EFI_STUB=y（供 EDK2/GRUB UEFI 启动）
├── make -j2 vmlinux.elf
│   └── 产物：$BUILD/arch/loongarch/boot/vmlinux.elf
├── 额外构建 EFI stub PE 镜像（LoongArch UEFI+GRUB L4 需要）：
│   ├── make -j2 vmlinux.efi
│   ├── 产物：$BUILD/arch/loongarch/boot/vmlinux.efi
│   └── 注释：GRUB/UEFI 需要 EFI-stub PE 镜像，不是直接 -kernel 用的 stripped ELF
├── 生成静态 initramfs 冒烟：
│   ├── $LFS/tools/bin/loongarch64-unknown-linux-gnu-gcc -static init.c -> init
│   ├── cpio -> initrd.cpio
│   └── qemu-system-loongarch64 -machine virt -m 512M -smp 1
│       -nographic -monitor none -no-reboot
│       -kernel arch/loongarch/boot/vmlinux.elf -initrd initrd.cpio
│       -append "console=ttyS0 panic=-1 rdinit=/init"
│       └── 日志：Linux version 7.1.8 #1 SMP PREEMPT_DYNAMIC
│           -> printk: legacy console [ttyS0] enabled
│           -> KERNEL_BOOT_USERSPACE_OK
└── 安装：
    ├── $LFS/boot/vmlinux-7.1.8.elf   （50,206,024 bytes）
    ├── $LFS/boot/vmlinux-7.1.8.efi   （50,138,112 bytes，sha256 a505acea...826c）
    ├── $LFS/boot/System.map-7.1.8
    ├── $LFS/boot/config-7.1.8
    └── out/targets/loongarch64/kernel/{vmlinux.elf,vmlinux.efi,System.map,config}
```

内核最终配置（`build/targets/loongarch64/lfs/boot/config-7.1.8`）关键项：

```text
CONFIG_LOONGARCH=y                CONFIG_64BIT=y
CONFIG_SMP=y                      CONFIG_NR_CPUS=2048
CONFIG_CMDLINE=""                 CONFIG_CMDLINE_BOOTLOADER=y
CONFIG_EFI=y                      CONFIG_EFI_STUB=y
CONFIG_EFI_GENERIC_STUB=y         CONFIG_EFI_EARLYCON=y
CONFIG_RELOCATABLE=y              CONFIG_RANDOMIZE_BASE=y
CONFIG_RANDOMIZE_BASE_MAX_OFFSET=0x01000000
CONFIG_ACPI=y                     CONFIG_OF=y
CONFIG_OF_EARLY_FLATTREE=y        CONFIG_PCI=y
CONFIG_VIRTIO_PCI=y               CONFIG_VIRTIO_BLK=y
CONFIG_VIRTIO_NET=y               CONFIG_EXT4_FS=y
CONFIG_SERIAL_EARLYCON=y          CONFIG_SERIAL_8250=y
CONFIG_SERIAL_8250_CONSOLE=y      CONFIG_POWER_RESET_SYSCON=y
```

`chapter10-kernel-boot.log` 证据：

```text
[    0.000000] Linux version 7.1.8 (builder@buildhost)
  (loongarch64-unknown-linux-gnu-gcc (GCC) 16.2.0, GNU ld (GNU Binutils) 2.47.20260726)
  #1 SMP PREEMPT_DYNAMIC Fri Dec 25 05:27:16 CST 2026
[    0.897274] printk: legacy console [ttyS0] disabled
[    0.905748] printk: legacy console [ttyS0] enabled
KERNEL_BOOT_USERSPACE_OK[    1.579896] reboot: Power down
```

## 4. ext4 根镜像：chapter10-image.sh

```text
scripts/lfs/stages/chapter10-image.sh
├── require chapter10-kernel.done、$LFS/lib64/libc.so.6、$LFS/usr/lib/systemd/systemd
├── 若目标 gdb 缺失：scripts/build-gdb-target.sh
│   └── out/targets/loongarch64/gdb-target/bin/{gdb,loongarch64-unknown-linux-gnu-gdb}
├── 若目标 gdbserver 缺失：scripts/build-gdbserver.sh
│   └── out/targets/loongarch64/gdbserver/bin/gdbserver
├── 安装目标 gdb/gdbserver 到 $LFS/usr/bin
├── STAGE_DIR=build/targets/loongarch64/lfs-build/chapter10-image/root
├── bash scripts/lfs/rootfs-stage.sh
│   ├── tar 裁剪复制 $LFS -> STAGE_DIR（去 tools/docs/locale/.la/plugin 等）
│   ├── strip_one --strip-debug：目标 gcc/g++/ld/cc1/cc1plus/.a/.so
│   ├── 安装 /usr/bin/{gdb,gdbserver}
│   ├── bash scripts/lfs/rootfs-fix.sh "$STAGE_DIR"
│   │   ├── systemd 账号/组、messagebus
│   │   ├── /etc/{fstab,machine-id,hostname,passwd,group,shadow,...}
│   │   ├── 串口 drop-in（同一份配置同时写 ttyS0 与 ttyAMA0）：
│   │   │   /etc/systemd/system/serial-getty@ttyS0.service.d/login.conf
│   │   │   ExecStart=
│   │   │   ExecStart=-/usr/sbin/agetty --noreset --noclear --keep-baud 115200,57600,38400,9600 - ${TERM}
│   │   ├── /etc/securetty 含 ttyS0；/etc/shadow root 口令 "linx"（sha512-crypt）
│   │   ├── systemd-networkd 10-eth0.network（10.0.2.15/24）与 10-lo.network
│   │   ├── systemd-resolved stub 127.0.0.53 + resolved.conf.d
│   │   ├── 标准 /etc 文件、mask journal-flush、刷新 .updated
│   │   └── loongarch64 实际使用 ttyS0（virt 8250 UART @0x1fe001e0）
│   ├── systemd-hwdb --root="$STAGE_DIR" --usr update -> hwdb.bin
│   ├── PTO note normalization：跳过（TARGET_HAS_LINX_OVERLAY=0）
│   └── staging bash smoke -> STAGE_BASH_OK
├── tar --numeric-owner --owner=0 --group=0 -C $STAGE_DIR -cf root.tar .
├── truncate -s 4096M lfs-loongarch64.img
├── mke2fs -q -F -t ext4 -L loongarch64-lfs -U 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10 -d root.tar lfs-loongarch64.img
├── e2fsck -fn lfs-loongarch64.img
├── debugfs 断言：
│   ├── /sbin/init -> ../usr/lib/systemd/systemd
│   ├── /usr/lib/systemd/systemd、/usr/bin/bash、/tmp 1777
│   ├── /usr/bin/{gcc,cc,g++,gdb,gdbserver,vim,vi,killall,fuser,pstree}
│   ├── cc1/cc1plus、/usr/include/stdio.h、libc.a、libstdc++.a、libgcc_eh.a
│   └── /etc/{fstab,machine-id}、/usr/lib/udev/hwdb.bin
├── QEMU -kernel 镜像冒烟（loongarch 分支）：
│   ├── BOOT_CMD='echo CHAPTER10_IMAGE_BOOT_OK;
│   │   /usr/bin/systemctl --version | head -1; poweroff -f'
│   ├── qemu-system-loongarch64 -nographic -monitor none -machine virt
│   │   -m 512M -smp 1 -no-reboot
│   │   -kernel $LFS/boot/vmlinux-7.1.8.elf    # 直接装载 ELF
│   │   -drive if=none,id=vd0,file=lfs-loongarch64.img,format=raw,snapshot=on
│   │   -device virtio-blk-pci,drive=vd0
│   │   -append 'loglevel=7 console=ttyS0 panic=-1 root=/dev/vda rw
│   │             init=/usr/bin/bash -- -c "..."'
│   └── 断言 EXT4-fs (vda) mounted、CHAPTER10_IMAGE_BOOT_OK、
│       systemd 261 (261.2)、reboot: Power down、qemu exit=0
└── 发布软链：images/targets/loongarch64/lfs-loongarch64.img
```

`chapter10-image-boot.log` 证据（QEMU 直接 `-kernel` 路径）：

```text
[    0.000000] Linux version 7.1.8 (builder@buildhost)
  (loongarch64-unknown-linux-gnu-gcc (GCC) 16.2.0, GNU ld (GNU Binutils) 2.47.20260726)
  #2 SMP PREEMPT_DYNAMIC Fri Dec 25 05:51:30 CST 2026
[    0.000000] Loongson-64bit Processor probed (LA464 Core)
[    0.000000] CPU0 revision is: 0014c010 (Loongson-64bit)
[    0.000000] efi: INITRD=0x20200 FDTPTR=0x100000
[    0.000000] ACPI: OSL: System description tables not found
[    0.000000] Kernel command line: loglevel=7 console=ttyS0 panic=-1 root=/dev/vda rw
  init=/usr/bin/bash -- -c "echo CHAPTER10_IMAGE_BOOT_OK; ..."
[    1.341859] EXT4-fs (vda): mounted filesystem
  5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10 r/w with ordered data mode. Quota mode: none.
CHAPTER10_IMAGE_BOOT_OK
systemd 261 (261.2)
[    1.971810] reboot: Power down
```

> QEMU loongarch 的 `-kernel` 直接启动路径会在低内存放置 `loongarch_boot_info`
> （`loongarch_direct_kernel_boot`：cmdline + 合成 EFI system table 放在 `[0, 1 MiB)`，
> 并在 pflash0 写入 `aux_boot_code` 作为从核唤醒/跳转桩），因此日志出现 `fdTPTR=0x100000`
> 与 ACPI not found（FDT 在 `0x100000`）。L4 路径不使用该合成 ROM，而由真实 EDK2 UEFI
> 提供 EFI system table、ACPI 与 FDT 配置表。

## 5. EDK2 LoongArch64 + GRUB + EFI stub 根盘：chapter11-diskboot-uefi.sh（loongarch64 分支）

```text
scripts/lfs/stages/chapter11-diskboot.sh
├── TARGET_HAS_LINX_OVERLAY=0
└── exec scripts/lfs/stages/chapter11-diskboot-uefi.sh
    ├── 前置：
    │   ├── require chapter10-kernel.done、chapter10-image.done
    │   ├── ROOTFS_IMG=$LFS_BUILD/chapter10-image/lfs-loongarch64.img
    │   ├── require_exec $QEMU_SYSTEM（qemu-system-loongarch64）
    │   └── host tools：mke2fs/debugfs/e2fsck/mkfs.vfat/mmd/mcopy/
    │       sfdisk/python3/sha256sum/dd/truncate/cp/file
    ├── loongarch64 case 配置：
    │   ├── GRUB_FORMAT=loongarch64-efi
    │   ├── EFI_NAME=BOOTLOONGARCH64.EFI
    │   ├── KERNEL_SRC=$LFS/boot/vmlinux-7.1.8.efi
    │   │   └── 若缺失则从 $LFS_BUILD/kernel-7.1.8/arch/loongarch/boot/vmlinux.efi 复制
    │   ├── KERNEL_NAME=vmlinux-7.1.8.efi
    │   ├── KERNEL_CMDLINE="root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init"
    │   ├── QEMU_MACHINE_ARGS=(-machine virt)       # 不传 -bios，不传 -cpu
    │   ├── FW_CODE_FD=edk2-loongarch64-code.fd
    │   ├── FW_VARS_FD=edk2-loongarch64-vars.fd
    │   ├── FW_MARKERS=("BdsDxe" "GRUB_START")
    │   └── BOOT_SCHEME="UEFI+GRUB (EDK2 LoongArch64 pflash + GRUB standalone loongarch64-efi + vmlinux.efi EFI stub; ESP p1 + ext4 root p2)"
    ├── 纯源码 GRUB 2.14 工具构建（scripts/build-grub-efi.sh --target loongarch64）：
    │   ├── 解包官方源码 vendor/lfs13.1sd/grub-2.14.tar.xz
    │   ├── GRUB_PREFIX=build/targets/loongarch64/host/grub-efi
    │   ├── GRUB_MKSTANDALONE=$GRUB_PREFIX/bin/grub-mkstandalone
    │   └── GRUB_MODDIR=$GRUB_PREFIX/lib/grub/loongarch64-efi
    ├── 固件准备（EDK2 LoongArch64 pflash）：
    │   ├── cp vendor/firmware/edk2-loongarch64-code.fd -> fw-code.fd
    │   │   └── 16,777,216 bytes（16 MiB），sha256 edd5a67fe50f7597faecb2fe67c5733b9a31b0b345a2127c3c358a5737446ef7
    │   ├── cp vendor/firmware/edk2-loongarch64-vars.fd -> fw-vars.tmpl（16,777,216 bytes）
    │   ├── VARS_SIZE=16777216
    │   └── truncate -s $VARS_SIZE fw-vars.fd（清零 vars，避免默认 BootOrder）
    ├── rootfs 副本：
    │   ├── cp --sparse=always lfs-loongarch64.img -> rootfs-disk.img（4,294,967,296 bytes）
    │   ├── 写临时 fstab：
    │   │   /dev/vda2 / ext4 defaults 0 0
    │   │   proc /proc proc defaults 0 0
    │   │   sysfs /sys sysfs defaults 0 0
    │   │   devpts /dev/pts devpts gid=5,mode=620 0 0
    │   │   tmpfs /tmp tmpfs defaults 0 0
    │   │   tmpfs /run tmpfs mode=0755 0 0
    │   ├── debugfs -w -R "rm /etc/fstab"；write fstab；设置 mode/uid/gid
    │   ├── debugfs -w -R "write $KERNEL_SRC /boot/vmlinux-7.1.8.efi"
    │   ├── e2fsck -fn rootfs-disk.img
    │   └── 校验 fstab 与 /boot/vmlinux-7.1.8.efi 大小（50,138,112 bytes）
    ├── 生成内嵌 grub.cfg：
    │   ├── set timeout=0
    │   ├── set default=0
    │   ├── echo GRUB_START
    │   ├── search --no-floppy --file --set=root /boot/vmlinux-7.1.8.efi
    │   ├── echo GRUB_ROOT=$root
    │   ├── linux /boot/vmlinux-7.1.8.efi root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
    │   ├── echo GRUB_LINUX_OK
    │   └── boot
    ├── 生成 GRUB standalone EFI：
    │   ├── GRUB_MODULES="part_gpt part_msdos fat ext2 normal linux boot
    │   │   search search_fs_file search_fs_uuid search_label echo serial terminal
    │   │   test configfile"
    │   ├── grub-mkstandalone -O loongarch64-efi -d build/targets/loongarch64/host/grub-efi/lib/grub/loongarch64-efi
    │   │   --modules="$GRUB_MODULES" --locales="" --fonts="" --themes=""
    │   │   -o BOOTLOONGARCH64.EFI "boot/grub/grub.cfg=$GRUB_CFG"
    │   ├── 产物 BOOTLOONGARCH64.EFI：6,045,696 bytes，sha256 18541eab30ddf2f84e81fb14bd16587242bb70946242ca46a0f5554e9d712649
    │   └── file BOOTLOONGARCH64.EFI -> 校验 PE32+ EFI 应用
    ├── 生成 64 MiB FAT32 ESP：
    │   ├── truncate -s 64M esp.img
    │   ├── mkfs.vfat -F 32 -n LFSESP esp.img
    │   ├── mmd -i esp.img ::/EFI ::/EFI/BOOT
    │   ├── mcopy -i esp.img BOOTLOONGARCH64.EFI ::/EFI/BOOT/BOOTLOONGARCH64.EFI
    │   └── 另复制别名 ::/EFI/BOOT/BOOTLOONG64.EFI（兼容旧命名）
    ├── 构建 GPT 根盘：
    │   ├── p1：start LBA 2048，size 131072 sectors（64 MiB）
    │   │   type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B，name="EFI System"
    │   ├── p2：start LBA 133120，size 8388608 sectors（4 GiB）
    │   │   type=0FC63DAF-8483-4772-8E79-3D69D8477DE4，name="LFS root"
    │   ├── sfdisk 写 GPT（label-id 11111111-2222-3333-4444-555555555555）
    │   ├── dd esp.img -> p1（seek=1MiB，即 LBA 2048）
    │   ├── dd rootfs-disk.img -> p2（seek=133120*512）
    │   └── python 校验：
    │       ├── protective MBR（mbr[446+4]==0xee）
    │       ├── GPT header "EFI PART" @512
    │       ├── p1 FAT32 签名 @esp_start*512+82
    │       └── p2 ext4 magic 0xef53 @root_start*512+1024+56
    ├── L4 QEMU 启动（无 -kernel/-append/-bios）：
    │   ├── qemu_test_lock（flock $TMP_ROOT/qemu-system-test.lock）
    │   ├── timeout 300 qemu-system-loongarch64 -machine virt -m 512M -smp 1
    │   │   -no-reboot -display none -serial stdio -monitor none
    │   │   -drive if=pflash,format=raw,readonly=on,file=fw-code.fd
    │   │   -drive if=pflash,format=raw,file=fw-vars.fd
    │   │   -drive if=none,id=vd0,file=lfs-loongarch64-disk.img,format=raw,snapshot=on
    │   │   -device virtio-blk-pci,drive=vd0
    │   │   -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    │   │   └── pflash0 @0x1c000000（16 MiB，EDK2 code），pflash1 @0x1d000000（16 MiB，vars）
    │   ├── FIFO 串口注入：
    │   │   ├── 等待 login: -> 发送 root -> 等待 Password: -> 发送 linx
    │   │   ├── 等待 bash-5.3#
    │   │   ├── 发送 CMDLINE / ROOT_SRC / ROOT_FSTYPE / SYSTEM_STATE /
    │   │   │   VDA2_PART / DISKBOOT_CHECK_DONE
    │   │   └── systemctl poweroff -> 等待 QEMU 退出
    │   └── 断言：
    │       ├── FW_MARKERS：BdsDxe、GRUB_START
    │       ├── GRUB_ROOT=hd0,gpt2
    │       ├── GRUB_LINUX_OK
    │       ├── CMDLINE=... root=/dev/vda2
    │       ├── ROOT_SRC=/dev/vda2、ROOT_FSTYPE=ext4
    │       ├── SYSTEM_STATE=running、VDA2_PART=1、DISKBOOT_CHECK_DONE
    │       ├── 无 Oops/LINX_DIE/Unable to handle kernel/Kernel panic
    │       └── qemu exit=0
    ├── 写日志：
    │   ├── logs/targets/loongarch64/lfs/chapter11-diskboot-firmware.log
    │   ├── logs/targets/loongarch64/lfs/chapter11-diskboot-boot.log
    │   └── logs/targets/loongarch64/lfs/chapter11-diskboot-boot.clean.log
    ├── 写 build/targets/loongarch64/L4.done
    ├── touch build/targets/loongarch64/lfs-stamps/chapter11-diskboot.done
    └── 发布软链：images/targets/loongarch64/lfs-loongarch64-disk.img
```

## 6. 启动全流程：从 QEMU virt reset 到登录

```text
QEMU (LFS-loongarch64) 进程
└── qemu-system-loongarch64 -machine virt -m 512M -smp 1 -no-reboot
    ├── virt 内存/外设（hw/loongarch/virt.h + virt.c）：
    │   ├── VIRT_LOWMEM_BASE 0x0        / VIRT_LOWMEM_SIZE 0x10000000（256 MiB）
    │   ├── VIRT_HIGHMEM_BASE 0x80000000（高 256 MiB，构成 512 MiB 总内存）
    │   ├── VIRT_BIOS_BASE 0x1c000000   / VIRT_BIOS_SIZE 0x01000000（16 MiB）
    │   │   ├── flash0 @0x1c000000：fw-code.fd（EDK2 code，16 MiB，只读）
    │   │   └── flash1 @0x1d000000：fw-vars.fd（EDK2 vars，16 MiB，清零）
    │   ├── VIRT_FWCFG_BASE 0x1e020000  # fw_cfg（16 字节寄存器）
    │   ├── VIRT_UART_BASE 0x1fe001e0   # 16550 兼容 UART -> 内核 ttyS0
    │   ├── VIRT_PCI_CFG_BASE 0x20000000 / VIRT_PCI_MEM_BASE 0x40000000
    │   ├── VIRT_DINTC_BASE 0x2FE00000  # 中断控制器
    │   ├── FDT_BASE 0x100000           # QEMU 生成并写入的设备树
    │   └── CPU 复位 PC = 0x1c000000（target/loongarch/cpu.c:494）
    ├── -drive if=pflash ... fw-code.fd/fw-vars.fd
    │   └── virt_firmware_init()：pflash0 blk 存在 -> bios_loaded=true；
    │       QEMU loongarch 无内置默认固件；L4 不传 -bios、不传 -kernel，
    │       走真实 EDK2 固件启动（direct boot 的 aux_boot_code/fw_cfg kernel 路径不启用）
    ├── -drive if=none,id=vd0,file=lfs-loongarch64-disk.img,format=raw,snapshot=on
    │   └── -device virtio-blk-pci,drive=vd0
    │       └── virt PCIe 上的 virtio-blk（UEFI Misc Device）
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    │   └── 客体内 eth0（10.0.2.15/24，systemd-networkd）
    └── -serial stdio（L4 验证）/ -display gtk -serial chardev:serhub（窗口模式）
        │
        ▼
阶段 A：EDK2 LoongArch64 UEFI 固件（pflash0 @0x1c000000，S-mode）
├── QEMU 复位后从 0x1c000000 执行 EDK2 SEC（固件内路径 OvmfPkg/LoongArchVirt/Sec/SecMain.c）：
│   ├── Entering C environment
│   ├── SecCoreStartupWithStack (0x1C000000, 0x90000)
│   ├── Find Pei EntryPoint=1C00D240
│   ├── The 0th FV start address is 0x0001C000000, size is 0x003A0000, handle is 0x1C000000
│   ├── PEI 模块：PcdPeim.efi（@0x1C020FC0）、PlatformPei.efi（@0x1C029FA0）
│   ├── PlatformPei:
│   │   ├── Found FwCfg @ 0x1E020008/0x1E020000；Found FwCfg DMA @ 0x1E020010
│   │   ├── ReportSystemMemorySize: QEMU reports 512M system memory
│   │   ├── PeiInstallPeiMemory MemoryBegin 0x90000, MemoryLength 0xFF70000
│   │   ├── MemmapEntry Base 0 length 10000000 type 1      # 低 256 MiB
│   │   ├── MemmapEntry Base 80000000 length 10000000 type 1 # 高 256 MiB
│   │   ├── GetRtcAddress Len 16 RtcBase 100D0100
│   │   ├── DecidePageWalkConfiguration: DIR shift 12/21/30/39
│   │   └── ConfigureMemoryManagementUnit VirtualBase 10000000 VirtualEnd 20000000
│   └── DXE 阶段（DxeCore 与驱动加载）：
│       ├── 关键驱动：DevicePathDxe、PcdDxe、RuntimeDxe、CpuDxe、SecurityStubDxe、
│       │   ResetSystemRuntimeDxe、FdtClientDxe、SerialDxe、AcpiTableDxe、
│       │   VirtNorFlashDxe、QemuFwCfgAcpiPlatform、VariableRuntimeDxe、
│       │   PciHostBridgeDxe、VirtioPciDeviceDxe、VirtioBlkDxe、VirtioNetDxe、
│       │   Fat、PartitionDxe、DiskIoDxe、PlatformDxe、BdsDxe 等
│       ├── SMBIOS：
│       │   ├── SmbiosAdd: type 0/3/4/16/17/32 等（32-bit/64-bit 表）
│       │   ├── FirmwareVendor: "EDK II"
│       │   ├── FirmwareVersionString: "edk2-stable202408-prebuilt.qemu.org"
│       │   └── FirmwareReleaseDateString: "08/13/2024"
│       ├── QEMU 经 fw_cfg 提供 ACPI 表（QemuFwCfgAcpiPlatform + AcpiTableDxe）；
│       │   QEMU 同时生成 FDT 写入 FDT_BASE=0x100000（virt-fdt-build.c）；
│       │   EDK2 FdtClientDxe 日志：InitializeFdtClientDxe: DTB @ 0xFEFE000
│       │   （EDK2 处理的 FDT/DTB），并经 EFI 配置表 DEVICE_TREE_GUID 向内核
│       │   提供 FDT 指针（内核 efi.c arch_tables: FDTPTR）
│       └── BdsDxe: Locate Variable Policy protocol - Success
├── BDS 阶段：
│   ├── VirtioBlkInit：
│   │   ├── LbaSize=0x200[B] NumBlocks=0x821800[Lba]（8,525,824 sectors = 4,365,221,888 B）
│   │   └── FirstAligned=0x0[Lba] PhysBlkSize=0x1[Lba] ...
│   ├── 解析 GPT 分区：
│   │   ├── Index 0: Start LBA 0x800 (2048) End 0x207FF，size 0x20000（64 MiB，ESP）
│   │   ├── Index 1: Start LBA 0x20800 (133120) End 0x8207FF，size 0x800000（4 GiB，root）
│   │   └── Valid efi partition table header / Installed Fat filesystem（ESP）
│   ├── Boot 选项：
│   │   ├── Boot0000: UiApp
│   │   ├── Boot0001: UEFI Misc Device（virtio-blk-pci 上的 GPT 磁盘）
│   │   └── Boot0002: EFI Internal Shell
│   ├── [Bds]BdsWait ... -> [Bds]Booting UEFI Misc Device
│   ├── 打开 ESP 启动文件：
│   │   ├── FSOpen: Open '\EFI\BOOT\BOOTLOONGARCH64.EFI' Success
│   │   ├── DevicePath: PciRoot(0x0)/Pci(0x1,0x0)/HD(1,GPT,22222222-3333-4444-5555-666666666666,0x800,0x20000)/\EFI\BOOT\BOOTLOONGARCH64.EFI
│   │   └── LoadImage -> 0x0CB2A000（EntryPoint 0x0CB2B000，大小 0x5C4000 = 6,045,696 B）
│   └── 启动 GRUB standalone loongarch64-efi（PE32+ EFI application）
    │
    ▼
阶段 B：GRUB standalone loongarch64-efi
├── 内嵌 grub.cfg：
│   ├── set timeout=0 / set default=0
│   ├── echo GRUB_START
│   ├── search --no-floppy --file --set=root /boot/vmlinux-7.1.8.efi
│   │   └── 定位到 GPT p2（日志 GRUB_ROOT=hd0,gpt2）
│   ├── linux /boot/vmlinux-7.1.8.efi root=/dev/vda2 rw console=ttyS0 loglevel=2
│   │   panic=-1 init=/sbin/init
│   │   └── 从 ext4 p2 读取 vmlinux-7.1.8.efi；准备 cmdline
│   ├── echo GRUB_LINUX_OK
│   └── boot
├── GRUB 通过 UEFI LoadImage/StartImage 加载 Linux PE/COFF 镜像：
│   ├── 日志：[Security] 3rd party image[0] can be loaded after EndOfDxe:
│   │       MemoryMapped(0x2,0x9B59000,0xCB29C00).
│   ├── 日志：Loading driver at 0x00006A10000 EntryPoint=0x0000817AE74
│   └── 日志：ProtectUefiImageCommon - 0x0000000006A10000 - 0x0000000003140000
│       （PE SizeOfImage = _end - _head = 0x3140000；文件 50,138,112 B，含 .bss 对齐）
    │
    ▼
阶段 C：vmlinux-7.1.8.efi Image 头 + EFI stub
├── Image 头（arch/loongarch/kernel/head.S __HEAD _head + efi-header.S + image-vars.h）：
│   ├── .word IMAGE_DOS_SIGNATURE        # "MZ"
│   ├── .org 0x8
│   ├── .dword _kernel_entry             # 物理入口（kernel_entry & PHYSADDR_MASK）
│   ├── .dword _kernel_asize             # _end - _text（含 .bss，vmlinux.lds.S:161）
│   ├── .quad PHYS_LINK_KADDR            # PHYSADDR(VMLINUX_LOAD_ADDRESS)=0x200000（加载偏移 2 MiB）
│   ├── .org 0x38
│   ├── .long LINUX_PE_MAGIC (0x818223cd)
│   ├── .long pe_header - _head          # PE 头偏移
│   ├── pe_header: __EFI_PE_HEADER：
│   │   ├── IMAGE_NT_SIGNATURE、IMAGE_FILE_MACHINE_LOONGARCH64
│   │   ├── PE32+、AddressOfEntryPoint = __efistub_efi_pe_entry - _head
│   │   ├── Subsystem=EFI_APPLICATION、SizeOfImage=_end-_head
│   │   ├── SectionAlignment=PECOFF_SEGMENT_ALIGN(0x10000)、FileAlignment=PECOFF_FILE_ALIGN
│   │   └── 段表 .text / .data
│   ├── SYM_DATA(kernel_asize, .long _kernel_asize)
│   ├── SYM_DATA(kernel_fsize, .long _kernel_fsize)   # _edata - _text（文件有效载荷）
│   └── image-vars.h 导出：__efistub_kernel_entry / kernel_asize / kernel_fsize
├── EFI stub（drivers/firmware/efi/libstub/）：
│   ├── efi_pe_entry()                      [efi-stub-entry.c:35]
│   │   ├── 取 LOADED_IMAGE_PROTOCOL
│   │   ├── efi_handle_cmdline()            [efi-stub.c:115]
│   │   │   └── 读取 GRUB 传入的 "root=/dev/vda2 rw console=ttyS0 ..."
│   │   ├── handle_kernel_image()           [loongarch-stub.c:97]
│   │   │   ├── kernel_addr = image->image_base
│   │   │   ├── efi_relocate_kernel(&kernel_addr, kernel_fsize, kernel_asize,
│   │   │   │     EFI_KIMG_PREFERRED_ADDRESS, efi_get_kimg_min_align()=2MiB, min_addr=0)
│   │   │   │   [loongarch-stub.c:39]
│   │   │   │   ├── preferred = EFI_KIMG_PREFERRED_ADDRESS
│   │   │   │   │   = efi_get_kimg_kaslr_address()  [loongarch.c:26]
│   │   │   │   │   = PHYSADDR(VMLINUX_LOAD_ADDRESS) + random_offset
│   │   │   │   │   │  random_offset：efi_get_random_bytes()+random_get_entropy(),
│   │   │   │   │   │  mask (CONFIG_RANDOMIZE_BASE_MAX_OFFSET-1)=0xFFFFFF，64K 对齐
│   │   │   │   ├── allocate_pages(EFI_ALLOCATE_ADDRESS, EFI_LOADER_DATA, nr_pages)
│   │   │   │   │   失败则 efi_low_alloc_above(alloc_size, alignment, min_addr=0)
│   │   │   │   ├── memcpy(new_addr, cur_image_addr, image_size=kernel_fsize)
│   │   │   │   ├── efi_cache_sync_image() -> asm "ibar 0"
│   │   │   │   └── *image_addr = new_addr
│   │   │   └── *image_size = kernel_asize
│   │   └── efi_stub_common()               [efi-stub.c:153]
│   │       ├── check_platform_features()   [loongarch.c:16] -> EFI_SUCCESS
│   │       ├── setup_primary_display()/efi_retrieve_eventlog()/
│   │       │   efi_enable_reset_attack_mitigation()/efi_load_initrd()/
│   │       │   efi_random_get_seed()/install_memreserve_table()
│   │       └── efi_boot_kernel()           [loongarch.c:68]
│   │           ├── efi_alloc_virtmap() + efi_exit_boot_services(exit_boot_func)
│   │           │   └── exit_boot_func: efi_get_virtmap -> runtime_map
│   │           ├── efi_rt_call(set_virtual_address_map, ...)
│   │           ├── 配置直接映射窗口 CSRs：
│   │           │   csr_write(CSR_DMW0_INIT, LOONGARCH_CSR_DMWIN0)
│   │           │   csr_write(CSR_DMW1_INIT, LOONGARCH_CSR_DMWIN1)
│   │           │   csr_write(CSR_DMW2_INIT, LOONGARCH_CSR_DMWIN2)
│   │           │   csr_write(CSR_DMW3_INIT, LOONGARCH_CSR_DMWIN3)
│   │           ├── real_kernel_entry =
│   │           │   kernel_entry_address(kernel_addr, image)  [loongarch-stub.c:118]
│   │           │   = (unsigned long)&kernel_entry - image->image_base + kernel_addr
│   │           └── real_kernel_entry(true, (unsigned long)cmdline_ptr,
│   │                                        (unsigned long)efi_system_table)
│   │               └── a0=efi=true, a1=cmdline, a2=EFI system table
│   └── 此时进入内核 kernel_entry，MMU 尚未按内核页表接管，先搭直接映射窗口
    │
    ▼
阶段 D：内核 kernel_entry -> relocate_kernel -> start_kernel -> init
├── kernel_entry()（arch/loongarch/kernel/head.S:44）
│   ├── SETUP_TWINS：设置 DMW0（SUC/uncached）与 DMW1（CAC/cached）直接映射
│   ├── SETUP_MODES t0：CSR_CRMD=0xb0（PLV=0, IE=0, PG=1）；PRMD=0x04；EUEN=0
│   ├── JUMP_VIRT_ADDR t0,t1：跳到 CACHE_BASE（DMW1_BASE = 0x9000...）虚拟地址执行
│   ├── SETUP_DMWINS：写入 DMW0..3 初值（SUC/CAC/WUC/unused）
│   ├── 清 .bss；保存固件参数：
│   │   ├── fw_arg0 = a0（efi 标志）
│   │   ├── fw_arg1 = a1（cmdline 物理指针）
│   │   └── fw_arg2 = a2（EFI system table 物理指针）
│   ├── PAGE_SIZE_4KB：设置 IMPCTL1 STFILL 位
│   ├── KSave3=0（percpu base）、u0=0；tp=init_thread_union；sp=线程栈
│   ├── CONFIG_RELOCATABLE=y -> bl relocate_kernel   [relocate.c:282]
│   │   ├── 从 fw_arg1 读取 cmdline（early_memremap_ro）：
│   │   │   strscpy(boot_command_line, cmdline, COMMAND_LINE_SIZE)
│   │   ├── reloc_offset = _text - VMLINUX_LOAD_ADDRESS
│   │   │   （VMLINUX_LOAD_ADDRESS=0x9000000000200000；PHYSADDR=0x200000）
│   │   ├── CONFIG_RANDOMIZE_BASE=y:
│   │   │   determine_relocation_address()
│   │   │   ├── kaslr_offset() = &_text - VMLINUX_LOAD_ADDRESS
│   │   │   │   若非 0（EFI stub 已重定位到 KASLR 物理地址）-> 不再二次随机
│   │   │   └── 否则 get_random_boot()<<16 & (MAX_OFFSET-1)，按对齐/大小校正，
│   │   │       必要时 memcpy 内核到新位置并 ibar/dbar、更新 __current_thread_info
│   │   ├── relocate_relative()：处理 R_LARCH_RELATIVE 与 RELR 表
│   │   ├── relocate_absolute(random_offset)：处理 LA abs 重定位
│   │   └── 返回 random_offset
│   ├── CONFIG_RANDOMIZE_BASE：重设 sp，按返回偏移跳转到最终内核地址
│   ├── KASAN early init（若开）
│   └── bl start_kernel                        [head.S:105]
├── start_kernel()                                [init/main.c:972]
│   ├── setup_arch(&command_line)                 [arch/loongarch/kernel/setup.c:594]
│   │   ├── cpu_probe()                           # Loongson-64bit LA464（直启日志）
│   │   ├── unwind_init()、init_environ()
│   │   ├── efi_init()                            [arch/loongarch/kernel/efi.c:102]
│   │   │   ├── early_memremap_ro(efi_system_table)
│   │   │   ├── 报告 EFI 头/厂商；解析 config tables（arch_tables[]）：
│   │   │   │   ├── LINUX_EFI_BOOT_MEMMAP_GUID -> boot_memmap
│   │   │   │   └── DEVICE_TREE_GUID -> fdt_pointer（EDK2 报告的 DTB @0xFEFE000；
│   │   │   │       直接 -kernel 路径为 QEMU FDT @0x100000，日志 FDTPTR=0x100000）
│   │   │   └── efi_fdt_pointer()  [efi.c:41] -> early_memremap_ro(fdt_pointer, 64K)
│   │   ├── fdt_setup()                           [setup.c:283]
│   │   │   ├── 若 acpi_os_get_root_pointer() 非 0 -> ACPI 系统，跳过 FDT
│   │   │   └── 否则取 efi_fdt_pointer()（或 CONFIG_BUILTIN_DTB），
│   │   │       early_init_dt_scan(fdt_pointer, __pa(fdt_pointer))；
│   │   │       early_init_fdt_reserve_self()
│   │   ├── memblock_init()                       # 从 EFI memory map / fw_cfg memmap 建立内存
│   │   ├── pagetable_init()                      # 内核页表、直接映射窗口
│   │   ├── bootcmdline_init(cmdline_p)           [setup.c:306,604]
│   │   │   └── 以 relocate_kernel 写入的 boot_command_line 为准（CMDLINE_BOOTLOADER=y）
│   │   ├── jump_label_init()、parse_early_param()
│   │   ├── reserve_initrd_mem()
│   │   ├── platform_init()                       [setup.c:355]
│   │   │   ├── acpi_table_upgrade()、acpi_boot_table_init()   # QEMU fw_cfg ACPI 表
│   │   │   ├── early_init_fdt_scan_reserved_mem()
│   │   │   ├── unflatten_and_copy_device_tree()
│   │   │   ├── dmi_setup()、smbios_parse()       # "The BIOS Version: ..."
│   │   │   └── efi_runtime_init()
│   │   ├── arch_mem_init()、resource_init()
│   │   ├── plat_smp_setup()、prefill_possible_map()（SMP=y, NR_CPUS=2048）
│   │   └── kasan_init()（若开）
│   ├── 驱动/子系统初始化：
│   │   ├── 8250 UART @0x1fe001e0 -> ttyS0（console=ttyS0）
│   │   ├── PCIe host -> virtio-blk-pci（vda/vda2）、virtio-net-pci（eth0）
│   │   ├── ext4 挂载 /dev/vda2 为根（fstab 同为 /dev/vda2）
│   │   └── devtmpfs /proc /sys /run 初始化
│   ├── mm_init / sched_init / rest_init
│   └── kernel_init()                             [init/main.c:1539]
│       └── run_init_process("/sbin/init")       [init/main.c:1604]
│           └── /sbin/init -> ../usr/lib/systemd/systemd
│
▼
阶段 E：systemd（PID 1）
├── 输出：Welcome to LoongArch64 LFS 13.1-systemd (loongarch64)!
├── 挂载根分区 /dev/vda2（ext4，virtio-blk-pci）并切换 root
├── 加载 systemd 单元：
│   ├── systemd-networkd（10-eth0.network 10.0.2.15/24、10-lo.network）
│   ├── systemd-resolved（stub 127.0.0.53）
│   ├── systemd-logind / D-Bus
│   └── serial-getty@ttyS0.service
│       ├── 早期：Expecting device /dev/ttyS0...；
│       │   A start job is running for /dev/ttyS0 (30s / 1min 30s)
│       ├── 设备就绪：Found device /dev/ttyS0. -> Started Serial Getty on ttyS0.
│       └── ExecStart=-/usr/sbin/agetty --noreset --noclear --keep-baud
│           115200,57600,38400,9600 - ${TERM} -> /bin/login
├── 串口控制台 ttyS0：
│   ├── 输出：LoongArch64 LFS 13.1-systemd (loongarch64)
│   ├── 输出：Kernel 7.1.8 on an loongarch64 (ttyS0)
│   └── 输出：loongarch64 login:
└── 登录：
    └── root / linx -> -bash-5.3#
        ├── CMDLINE=BOOT_IMAGE=/boot/vmlinux-7.1.8.efi root=/dev/vda2 rw
        │   console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
        ├── ROOT_SRC=/dev/vda2
        ├── ROOT_FSTYPE=ext4
        ├── SYSTEM_STATE=running
        ├── VDA2_PART=1
        └── DISKBOOT_CHECK_DONE
```

## 7. 磁盘与根盘布局、固件/内存布局、L4 证据

```text
build/targets/loongarch64/lfs-build/chapter11-diskboot/lfs-loongarch64-disk.img
├── 总大小：4,365,221,888 bytes（8,525,824 sectors = 0x821800，512 B/sector）
├── GPT：
│   ├── label-id：11111111-2222-3333-4444-555555555555
│   ├── protective MBR（mbr[446+4]==0xee）
│   ├── p1 EFI System（FAT32 ESP，LBA 2048，131072 sectors = 64 MiB）
│   │   ├── type C12A7328-F81F-11D2-BA4B-00A0C93EC93B
│   │   ├── uuid 22222222-3333-4444-5555-666666666666，name "EFI System"
│   │   └── /EFI/BOOT/BOOTLOONGARCH64.EFI（GRUB standalone loongarch64-efi，6,045,696 B）
│   │       + /EFI/BOOT/BOOTLOONGARCH64.EFI（兼容别名，同一 EFI 内容）
│   └── p2 LFS root（ext4，LBA 133120，8388608 sectors = 4 GiB）
│       ├── type 0FC63DAF-8483-4772-8E79-3D69D8477DE4
│       ├── uuid 33333333-4444-5555-6666-777777777777，name "LFS root"
│       ├── /etc/fstab -> /dev/vda2 / ext4 defaults 0 0
│       ├── /boot/vmlinux-7.1.8.efi（50,138,112 bytes，EFI stub PE 镜像）
│       ├── /sbin/init -> /usr/lib/systemd/systemd
│       ├── /etc/systemd/system/serial-getty@ttyS0.service.d/login.conf
│       ├── /etc/systemd/network/10-eth0.network、10-lo.network
│       └── 目标 gcc/g++、gdb/gdbserver、vim、psmisc、网络工具
└── 分区几何与验证：
    ├── python 校验 MBR/GPT/FAT32/ext4 magic
    ├── e2fsck -fn rootfs-disk.img（fstab 与 /boot/vmlinux-7.1.8.efi 大小校验）
    └── UEFI 日志：Start LBA 0x800..0x207FF（ESP）、0x20800..0x8207FF（root）

QEMU 启动时固件/内存布局（hw/loongarch/virt.h + boot 日志）：
├── DRAM 低窗  0x00000000..0x0FFFFFFF（256 MiB）
│   ├── 0x00000000..0x000FFFFF：QEMU direct boot 才放 boot_info（L4 无 -kernel，不启用）
│   ├── 0x00010000..0x0008FFFF：EDK2 PEI 可用/保留
│   ├── 0x00090000..0x0FFFFFFF：PeiInstallPeiMemory MemoryBegin 0x90000 Length 0xFF70000
│   ├── 0x00100000：FDT_BASE（QEMU virt_fdt_setup 写入的初始 FDT）
│   └── 0x0FEFE000：EDK2 FdtClientDxe 日志报告的 DTB 地址（InitializeFdtClientDxe: DTB @ 0xFEFE000）
├── DRAM 高窗  0x80000000..0x8FFFFFFF（256 MiB，与低窗合计 512 MiB）
├── pflash0    0x1C000000..0x1CFFFFFF（16 MiB，EDK2 code，只读）
│   └── 0x1C000000 起为 SEC 入口；首个 FV 0x1C000000..0x1C39FFFF（0x3A0000）
├── pflash1    0x1D000000..0x1DFFFFFF（16 MiB，EDK2 vars，清零）
├── fw_cfg     0x1E020000..（0x1E020008 数据/0x1E020010 DMA）
├── UART       0x1FE001E0（16550 -> ttyS0）
├── PCIe CFG   0x20000000 / PCIe MMIO 0x40000000
└── DINTC      0x2FE00000
```

当前 `build/targets/loongarch64/L4.done` 记录：

```text
target: loongarch64
level: L4 (independent UEFI+GRUB disk boot)
boot_scheme: UEFI+GRUB (EDK2 LoongArch64 pflash + GRUB standalone loongarch64-efi + vmlinux.efi EFI stub; ESP p1 + ext4 root p2)
disk_image_sha256:       dbf74f0ba68532063551bcf768d016ee1e8d745142658dc09c0abc8ee6530b03
rootfs_image_sha256:     0b4d1d8e3bc970518f320b968ed0e9d78772c83bfd751023b8e3180479619941
disk_rootfs_copy_sha256: f759c8d926d2e5f09e7c0ef3f41ae04e8af0739c669c1af23cb89e3700576410
kernel:                  $LFS/boot/vmlinux-7.1.8.efi
kernel_sha256:           a505acea069adecd4201a58f13f43afeca5b0b003aab735a4cb2dae98ed4826c
grub:                    GRUB 2.14（纯源码构建） (loongarch64-efi)
grub_efi:                BOOTLOONGARCH64.EFI
grub_efi_sha256:         18541eab30ddf2f84e81fb14bd16587242bb70946242ca46a0f5554e9d712649
firmware_code:           edk2-loongarch64-code.fd
firmware_code_sha256:    edd5a67fe50f7597faecb2fe67c5733b9a31b0b345a2127c3c358a5737446ef7
firmware_vars:           zeroed 16777216 bytes (template edk2-loongarch64-vars.fd)
partitions:              p1=FAT32 ESP LBA=2048 sectors=131072 ; p2=ext4 root LBA=133120 sectors=8388608
cmdline:                 root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
result: PASS
```

`chapter11-diskboot-firmware.log` 固件链标记：

```text
Loading driver at 0x0000DB34000 EntryPoint=0x0000DB3804C BdsDxe.efi
[BdsDxe] Locate Variable Policy protocol - Success
    Boot0001: UEFI Misc Device 		 0x0001
[Bds]Booting UEFI Misc Device
BdsDxe: loading Boot0001 "UEFI Misc Device" from PciRoot(0x0)/Pci(0x1,0x0)
BdsDxe: starting Boot0001 "UEFI Misc Device" from PciRoot(0x0)/Pci(0x1,0x0)
GRUB_START
GRUB_ROOT=hd0,gpt2
GRUB_LINUX_OK
```

`chapter11-diskboot-boot.clean.log` 登录后自检：

```text
LoongArch64 LFS 13.1-systemd (loongarch64)
Kernel 7.1.8 on an loongarch64 (ttyS0)

loongarch64 login: root
Password:
-bash-5.3# echo CMDLINE=$(cat /proc/cmdline)
CMDLINE=BOOT_IMAGE=/boot/vmlinux-7.1.8.efi root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
-bash-5.3# echo ROOT_SRC=$(findmnt -n -o SOURCE /)
ROOT_SRC=/dev/vda2
-bash-5.3# echo ROOT_FSTYPE=$(findmnt -n -o FSTYPE /)
ROOT_FSTYPE=ext4
-bash-5.3# echo SYSTEM_STATE=$(/usr/bin/systemctl is-system-running)
SYSTEM_STATE=running
-bash-5.3# echo VDA2_PART=$(cat /proc/partitions | grep -w vda2 | wc -l)
VDA2_PART=1
-bash-5.3# echo DISKBOOT_CHECK_DONE
DISKBOOT_CHECK_DONE
```

## 8. GTK 图形窗口交互启动参考命令与串口路径

```text
GTK 窗口模式交互启动参考（与 L4 无头验证同底座，另加 GTK 串口 VC 与 hub）：
  cp vendor/firmware/edk2-loongarch64-vars.fd "$TMP_ROOT/loongarch64-efivars.fd"
  qemu-system-loongarch64
    ├── -name "LFS-loongarch64"
    ├── -machine virt
    ├── -m 512M -smp 1 -no-reboot
    ├── -drive if=pflash,format=raw,readonly=on,file=vendor/firmware/edk2-loongarch64-code.fd
    ├── -drive if=pflash,format=raw,file=$TMP_ROOT/loongarch64-efivars.fd
    ├── -drive if=none,id=vd0,file=images/targets/loongarch64/lfs-loongarch64-disk.img,format=raw,snapshot=on
    ├── -device virtio-blk-pci,drive=vd0
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    ├── -display gtk
    ├── -parallel none
    ├── -chardev vc,id=vcs0,cols=100,rows=40,logfile=$TMP_ROOT/loongarch64-serial.log
    ├── -chardev socket,id=cons0,path=$TMP_ROOT/loongarch64-console.sock,server=on,wait=off
    ├── -chardev hub,id=serhub,chardevs.0=vcs0,chardevs.1=cons0
    ├── -serial chardev:serhub
    └── -monitor unix=$TMP_ROOT/loongarch64-monitor.sock,server=on,wait=off
    # 注意：不传 -bios（pflash 即固件）、不传 -kernel/-append、不传 -cpu（默认 LA464）

窗口内看到的串口链：
  EDK2 SEC/PEI/DXE -> BdsDxe -> [Bds]Booting UEFI Misc Device
  -> FSOpen \EFI\BOOT\BOOTLOONGARCH64.EFI -> GRUB
  -> GRUB_START / GRUB_ROOT=hd0,gpt2 / GRUB_LINUX_OK
  -> Linux 7.1.8 loongarch64 (vmlinux.efi EFI stub)
  -> systemd -> serial-getty@ttyS0
  -> loongarch64 login: root / linx
  -> -bash-5.3# -> echo SHELL_READY_$(uname -m) -> SHELL_READY_loongarch64

标准 L4 启动证据日志：
  logs/targets/loongarch64/lfs/chapter11-diskboot-*.log
```

## 9. 相关测试与证据脚本

```text
loongarch64 全量测试/CI：
├── make lfs TARGET=loongarch64（31 阶段）
├── make ci-quick TARGETS="loongarch64 ..." / make ci-matrix
│   ├── scripts/lfs/target-loongarch64-firmware-probe.sh（固件探针）
│   │   └── logs/targets/loongarch64/tests/firmware-probe.log：5 passed
│   │       ├── loongarch virt -bios default -> no built-in firmware（不像 riscv64 OpenSBI）
│   │       ├── EDK2 LoongArch UEFI firmware present:
│   │       │   /usr/share/qemu-efi-loongarch64/QEMU_EFI.fd（16,777,216 bytes）
│   │       ├── EDK2 vars template present: /usr/share/qemu-efi-loongarch64/QEMU_VARS.fd
│   │       ├── -bios QEMU_EFI.fd -> EDK2 UEFI firmware runs（fw_cfg -> EFI stub path）
│   │       └── -kernel <non-image> rejected（直接启动要求 MZ/PE + linux_pe_magic 或 ELF）
│   ├── scripts/lfs/target-ch05-smoke.sh loongarch64（L0 证据）
│   │   └── test-ch05-smoke.log：ELF 64-bit LSB LoongArch，static hello rc=42；
│   │       PASS: loongarch64 chapter05 static hello
│   ├── tests/test-systemd-boot.sh（loongarch 分支）
│   │   ├── qemu-system-loongarch64 -machine virt
│   │   │   -kernel $LFS/boot/vmlinux-7.1.8.elf
│   │   │   -drive if=none,id=vd0,file=lfs-loongarch64.img,format=raw,snapshot=on
│   │   │   -device virtio-blk-pci,drive=vd0
│   │   │   -netdev user,id=n0 -device virtio-net-pci,netdev=n0
│   │   │   -append 'loglevel=2 console=ttyS0 panic=-1 root=/dev/vda rw init=/sbin/init'
│   │   └── 20 项检查（login/systemd/logind/resolved/networkd/gcc/vim/psmisc）
│   │       └── logs/targets/loongarch64/tests/test-systemd-boot.log: 20 passed, 0 failed
│   └── tests/test-gdbserver.sh -> tests/test-gdbserver-mainstream.sh（loongarch 分支）
│       ├── qemu-system-loongarch64 -machine virt
│       │   -device virtio-blk-pci -device virtio-net-pci（hostfwd）
│       └── logs/targets/loongarch64/tests/test-gdbserver.log: 13 passed, 0 failed
├── scripts/verify-evidence.py --targets loongarch64
│   ├── build/targets/loongarch64/L4.done（result: PASS）
│   ├── 磁盘/内核/rootfs/rootfs-disk.img SHA256
│   ├── images/targets/loongarch64/lfs-loongarch64-disk.img 软链
│   ├── 31 个 lfs-stamps/*.done
│   ├── logs/targets/loongarch64/lfs/chapter11-diskboot-*.log
│   └── logs/targets/loongarch64/tests/{firmware-probe,test-ch05-smoke,test-systemd-boot,test-gdbserver}.log
└── scripts/conformance-matrix.sh
    └── loongarch64 判定 L4：ch5 smoke + ch6/ch7/ch8/ch10/ch11 stamps + 启动/调试证据
```

## 10. 关键源码/脚本位置索引

```text
scripts/lfs/stages/chapter11-diskboot.sh
  └── TARGET_HAS_LINX_OVERLAY=0 -> exec chapter11-diskboot-uefi.sh
scripts/lfs/stages/chapter11-diskboot-uefi.sh
  ├── loongarch64 case（GRUB_FORMAT/EFI_NAME/KERNEL_SRC/QEMU_MACHINE_ARGS/FW_MARKERS）
  ├── 纯源码 GRUB 构建（grub-efi-loong64-bin）+ grub-mkstandalone + 内嵌 grub.cfg
  ├── 固件 pflash code/vars 准备（edk2-loongarch64-code.fd / edk2-loongarch64-vars.fd）
  ├── rootfs 副本 fstab + /boot/vmlinux-7.1.8.efi 注入
  ├── FAT32 ESP（BOOTLOONGARCH64.EFI + BOOTLOONG64.EFI 别名）与 GPT 磁盘构建 + python 校验
  └── qemu-system-loongarch64 -machine virt 启动（无 -bios/-kernel）+ 串口登录/断言 + L4.done
scripts/lfs/stages/chapter10-kernel.sh
  └── loongarch defconfig + SERIAL_8250/EFI/EFI_STUB/EFI_ZBOOT + vmlinux.elf + vmlinux.efi + initramfs 冒烟
scripts/lfs/stages/chapter10-image.sh
  └── rootfs-stage.sh + mke2fs ext4 + QEMU -kernel vmlinux-7.1.8.elf 冒烟
scripts/lfs/rootfs-fix.sh
  └── serial-getty@ttyS0/ttyAMA0 drop-in、securetty、networkd/resolved、root/linx
src/targets/linx64/qemu-linx/hw/loongarch/virt.c
  ├── virt_flash_create()/virt_flash_map()：pflash0@0x1c000000 + pflash1@0x1d000000（各 16 MiB）
  ├── virt_firmware_init()：pflash0 存在 -> bios_loaded=true；无内置默认固件
  ├── virt_machine_done()/virt_done：virt_firmware_init + fw_cfg + loongarch_load_kernel
  └── virt-acpi-build.c / virt-fdt-build.c：FDT_BASE=0x100000、fw_cfg memmap
src/targets/linx64/qemu-linx/hw/loongarch/boot.c
  ├── loongarch_direct_kernel_boot()：aux_boot_code + boot_info [0,1MiB)（仅 -kernel 直启）
  ├── loongarch_firmware_boot()：把 kernel/cmdline/initrd 加入 fw_cfg（仅 -kernel + 固件时）
  └── loongarch_load_kernel()：bios_loaded ? firmware_boot : direct_kernel_boot
src/targets/linx64/qemu-linx/target/loongarch/cpu.c:494
  └── env->pc = 0x1c000000   # 复位入口 = pflash0 = EDK2 SEC
src/targets/loongarch64/linux-7.1.8/
  ├── arch/loongarch/kernel/head.S               # _head Image 头 + kernel_entry + smpboot_entry
  ├── arch/loongarch/kernel/efi-header.S         # __EFI_PE_HEADER（LOONGARCH64 PE32+）
  ├── arch/loongarch/kernel/image-vars.h         # __efistub_kernel_entry/kernel_asize/kernel_fsize
  ├── arch/loongarch/kernel/relocate.c           # relocate_kernel / determine_relocation_address / RELA+RELR
  ├── arch/loongarch/kernel/vmlinux.lds.S        # _kernel_entry/_kernel_asize/_kernel_fsize
  ├── arch/loongarch/kernel/setup.c              # setup_arch / fdt_setup / bootcmdline_init / platform_init
  ├── arch/loongarch/kernel/efi.c                # efi_init / efi_fdt_pointer / efi_runtime_init
  ├── arch/loongarch/include/asm/efi.h           # EFI_KIMG_PREFERRED_ADDRESS / 2MiB align / 64K alloc
  ├── arch/loongarch/include/asm/stackframe.h    # SETUP_TWINS/SETUP_MODES/JUMP_VIRT_ADDR/SETUP_DMWINS
  ├── drivers/firmware/efi/libstub/efi-stub-entry.c  # efi_pe_entry
  ├── drivers/firmware/efi/libstub/efi-stub.c        # efi_handle_cmdline / efi_stub_common
  ├── drivers/firmware/efi/libstub/loongarch-stub.c  # efi_relocate_kernel / handle_kernel_image / kernel_entry_address
  ├── drivers/firmware/efi/libstub/loongarch.c       # efi_get_kimg_kaslr_address / efi_boot_kernel / enter kernel
  └── init/main.c                                # start_kernel / kernel_init / run_init_process
build/targets/loongarch64/L4.done
logs/targets/loongarch64/lfs/chapter11-diskboot-{firmware,boot,boot.clean}.log
```
