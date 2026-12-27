<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU (LFS-riscv64) + OpenSBI + RISC-V EDK2 UEFI + GRUB + ext4 根盘源码分析与启动全流程

> 版本：V1.1.0（2026-12-26）
> 目标：riscv64（LFS 13.1-systemd，Linux 7.1.8，RV64GC / lp64d）
> 相关脚本：`scripts/lfs/stages/chapter10-kernel.sh`、`chapter10-image.sh`、`chapter11-diskboot.sh`、`chapter11-diskboot-uefi.sh`
> 相关源码：`src/targets/riscv64/linux-7.1.8/`、`drivers/firmware/efi/libstub/`、`src/targets/linx64/qemu-linx/hw/riscv/`、`scripts/lfs/rootfs-fix.sh`

本文从 **riscv64 配置、RISC-V Linux 内核构建、ext4 根镜像、OpenSBI + RISC-V EDK2 UEFI + GRUB standalone、GPT 磁盘、QEMU virt 启动、客体内核 EFI stub 到 systemd 登录** 等层面，用文本树说明 `QEMU (LFS-riscv64)` 通过 `OpenSBI + RISC-V EDK2 UEFI + GRUB + ext4 根盘` 启动 LFS-riscv64 的全流程。

## 1. 相关源码与组件总览

```text
$WORKSPACE/
├── config/targets/riscv64/
│   ├── target.env                        # riscv64 目标变量（triplet/arch/Image，S-mode 说明）
│   ├── components.lock                   # 目标锁
│   └── lfs-stages.tsv                    # 31 阶段清单（全部 done）
├── scripts/lfs/
│   ├── 00-env.sh                         # 目标环境/路径解析
│   ├── rootfs-fix.sh                     # systemd 账号/网络/resolved/ttyS0+ttyAMA0/root
│   ├── rootfs-stage.sh                   # rootfs 裁剪/strip/gdb/hwdb/断言
│   └── stages/
│       ├── chapter10-kernel.sh           # riscv Image 构建 + initramfs 冒烟
│       ├── chapter10-image.sh            # lfs-riscv64.img ext4 镜像 + -kernel 冒烟
│       ├── chapter11-diskboot.sh         # 非 linx 目标 -> exec chapter11-diskboot-uefi.sh
│       └── chapter11-diskboot-uefi.sh    # OpenSBI+EDK2 UEFI+GRUB standalone GPT 根盘
├── patches/targets/riscv64/              # 目标补丁（工具链等；L4 由共享脚本完成）
├── vendor/lfs13.1sd/grub-2.14.tar.xz     # 官方 GNU GRUB 2.14 纯源码包
├── scripts/build-grub-efi.sh             # 纯源码构建 grub-mkstandalone 与 riscv64-efi 模块
├── build/targets/riscv64/host/grub-efi/
│   ├── bin/grub-mkstandalone             # 纯源码编译产出的 GRUB 2.14 工具
│   └── lib/grub/riscv64-efi/            # riscv64-efi 目标模块（*.mod）
├── vendor/firmware/
│   ├── opensbi-riscv64-generic-fw_dynamic.bin # 纯源码构建 OpenSBI v1.6 固件
│   ├── edk2-riscv-code.fd                # RISC-V EDK2 UEFI code（pflash0，32 MiB）
│   └── edk2-riscv-vars.fd                # RISC-V EDK2 vars 模板（pflash1，32 MiB，清零）
├── src/targets/linx64/qemu-linx/hw/riscv/ # patched QEMU riscv virt 源码
│   ├── virt.c                            # virt_memmap / VIRT_FLASH / pflash / BDS 选择
│   ├── boot.c                            # OpenSBI 加载、fw_dynamic_info、reset_vec、FDT
│   └── ...
├── src/targets/riscv64/
│   ├── linux-7.1.8/                      # Linux 7.1.8 riscv 内核源码树
│   │   ├── arch/riscv/kernel/head.S      # Image 头 + _start/_start_kernel/relocate_enable_mmu
│   │   ├── arch/riscv/kernel/efi-header.S# PE/COFF EFI header（AddressOfEntryPoint）
│   │   ├── arch/riscv/include/asm/image.h# RISCV_IMAGE_MAGIC / image header 布局
│   │   ├── arch/riscv/kernel/setup.c     # setup_arch / parse_dtb / sbi_init / efi_init
│   │   ├── arch/riscv/kernel/efi.c       # EFI runtime 页表权限
│   │   ├── arch/riscv/mm/init.c          # setup_vm(dtb_pa) / 早期页表 / dtb_early_va
│   │   ├── drivers/firmware/efi/libstub/efi-stub-entry.c  # efi_pe_entry
│   │   ├── drivers/firmware/efi/libstub/efi-stub.c        # efi_stub_common
│   │   ├── drivers/firmware/efi/libstub/riscv-stub.c      # stext_offset / handle_kernel_image
│   │   ├── drivers/firmware/efi/libstub/riscv.c           # hartid / efi_enter_kernel
│   │   ├── drivers/firmware/efi/libstub/fdt.c             # FDT 更新 + ExitBootServices
│   │   └── init/main.c                   # start_kernel -> kernel_init
│   └── gdb-18.1/                         # 目标 gdb 源码
├── build/targets/riscv64/
│   ├── lfs/boot/Image-7.1.8              # 内核产物（27,460,608 B）
│   ├── lfs-build/chapter10-image/lfs-riscv64.img     # 4 GiB ext4 根镜像
│   └── lfs-build/chapter11-diskboot/
│       ├── lfs-riscv64-disk.img          # GPT 根盘（p1 ESP + p2 ext4 root）
│       └── rootfs-disk.img               # fstab=/dev/vda2 + /boot/Image-7.1.8
├── build/targets/riscv64/L4.done          # L4 证据（SHA256/分区/结果）
├── logs/targets/riscv64/lfs/
│   ├── chapter11-diskboot-firmware.log
│   ├── chapter11-diskboot-boot.log
│   └── chapter11-diskboot-boot.clean.log
└── images/targets/riscv64/
    ├── lfs-riscv64.img
    └── lfs-riscv64-disk.img
```

> 说明：
> - QEMU 使用宿主 `qemu-system-riscv64`（Debian QEMU 10.0.13），`-machine virt`。
> - **OpenSBI 来源**：工作区 `vendor/firmware/opensbi-riscv64-generic-fw_dynamic.bin`（由 `scripts/bootstrap/65-build-firmware.sh` 从 `vendor/src/opensbi` 纯源码构建，`OpenSBI v1.6`），由 QEMU 载入 RAM 基址 `0x80000000` 以 M-mode 运行。
> - **RISC-V EDK2 UEFI 来源**：工作区 `vendor/firmware/edk2-riscv-code.fd`（32 MiB，纯源码构建）与 GRUB 2.14（`scripts/build-grub-efi.sh` 从 `vendor/lfs13.1sd/grub-2.14.tar.xz` 纯源码构建），
>   经 pflash0 映射在 `0x20000000`，作为 S-mode 下一阶段被 OpenSBI 启动；
>   pflash1 为清零的 vars（32 MiB，`0x22000000`）。
> - `L4.done`/`BOOT_SCHEME` 文本写作 “RISC-V EDK2 pflash includes OpenSBI v1.6”，
>   按 QEMU 源码与启动日志实际为 **QEMU 默认 OpenSBI（0x80000000）+ pflash EDK2（0x20000000）**
>   两段式固件链；本文按真实链路展开。
> - 工作区未保留 OpenSBI/EDK2/GRUB 上游完整源码树，因此对它们按“QEMU 源码加载逻辑 +
>   生成脚本 + 固件/GRUB 行为与启动日志 + 客体内核源码”展开。
> - `chapter11-diskboot` 运行时中间产物 `BOOTRISCV64.EFI`、`fw-code.fd`、`fw-vars.fd`
>   记录在 `L4.done`/日志中；当前构建目录保留最终磁盘与 `rootfs-disk.img`。

## 2. riscv64 目标配置与阶段入口

```text
config/targets/riscv64/target.env
├── TARGET_NAME=riscv64
├── TARGET_ARCH_LABEL=riscv64
├── TARGET_TRIPLET=riscv64-unknown-linux-gnu
├── TARGET_BUILD_TRIPLET=x86_64-pc-linux-gnu
├── TARGET_KERNEL_ARCH=riscv
├── TARGET_KERNEL_ROOT=src/targets/riscv64/linux-7.1.8
├── TARGET_KERNEL_VERSION=7.1.8
├── TARGET_KERNEL_CONFIG=defconfig
├── TARGET_KERNEL_ARTIFACT=Image
├── TARGET_KERNEL_BOOT_IMAGE=boot/Image-7.1.8
├── TARGET_IMAGE_FILE=lfs-riscv64.img
├── TARGET_MESON_CPU_FAMILY=riscv64
├── TARGET_DYNAMIC_LOADER=ld-linux-riscv64-lp64d.so.1
├── TARGET_DYNAMIC_LOADER_PATH=/lib/ld-linux-riscv64-lp64d.so.1
├── TARGET_ELF_MACHINE=0xf3
├── TARGET_LIBDIR=/usr/lib
├── TARGET_SLIBDIR=/lib64/lp64d
├── TARGET_RTLDDIR=/lib
├── TARGET_LIBC_SO_PATH=/lib64/lp64d/libc.so.6
├── TARGET_QEMU_USER=qemu-riscv64
├── TARGET_QEMU_SYSTEM=qemu-system-riscv64
├── TARGET_QEMU_USER_STATIC=qemu-riscv64-static
├── TARGET_HAS_LINX_OVERLAY=0             # 主流架构分支
├── TARGET_CONFORMANCE=L4
├── TARGET_OS_NAME="riscv64 LFS"
├── TARGET_OS_ID=riscv64-lfs
├── TARGET_ROOT=build/targets/riscv64
└── TARGET_IMAGES_ROOT=images/targets/riscv64

target.env 启动链注释（Phase 1 探针结论）：
├── QEMU riscv64 virt 需要 M 模式 OpenSBI 固件（-bios default 即 opensbi-riscv64-generic-fw_dynamic.bin，
│   实测 OpenSBI v1.6）
├── 内核以 arch/riscv/boot/Image（S 模式）由 -kernel 加载（用于 chapter10 冒烟/测试）
└── L4 改为 pflash + UEFI + GRUB 磁盘根盘（OpenSBI -> EDK2 S-mode -> GRUB -> Image）

make lfs TARGET=riscv64
└── scripts/lfs/run-lfs.sh --target riscv64
    ├── 读取 config/targets/riscv64/lfs-stages.tsv（31 阶段）
    ├── chapter05 × 5  -> $LFS/tools 交叉工具链（riscv64-unknown-linux-gnu-*）
    ├── chapter06 × 21 -> $LFS 基础系统 + 自举 gcc/g++
    ├── chapter07-chroot
    ├── chapter08-system -> chapter08-extra-packages.sh
    ├── chapter10-kernel -> Image-7.1.8
    ├── chapter10-image  -> lfs-riscv64.img
    └── chapter11-diskboot -> exec chapter11-diskboot-uefi.sh
        └── OpenSBI + RISC-V EDK2 UEFI + GRUB riscv64-efi + ext4 root GPT 根盘
```

## 3. 内核构建：Linux 7.1.8 riscv Image

```text
scripts/lfs/stages/chapter10-kernel.sh（TARGET_HAS_LINX_OVERLAY=0 -> Mainstream 分支）
├── lfs_ensure_kernel_source "$TARGET_KERNEL_ROOT"
│   ├── vendor/lfs13.1sd/linux-7.1.8.tar.xz
│   └── 解包到 src/targets/riscv64/linux-7.1.8
├── BUILD=build/targets/riscv64/lfs-build/kernel-7.1.8
├── MAKE_KERNEL=(make -C $KERNEL_ROOT O=$BUILD ARCH=riscv HOSTCC=cc HOSTCXX=c++
│               CROSS_COMPILE=$LFS/tools/bin/riscv64-unknown-linux-gnu-)
├── make defconfig
├── scripts/config --file $BUILD/.config --enable ...
│   ├── 通用：DEVTMPFS、DEVTMPFS_MOUNT、TMPFS、PROC_FS、SYSFS、
│   │   BLK_DEV_INITRD、EXT4_FS、BLK_DEV_LOOP、CGROUPS、NAMESPACES、
│   │   EPOLL/SIGNALFD/TIMERFD/EVENTFD/AIO/INOTIFY/FANOTIFY、
│   │   SYSVIPC/POSIX_MQUEUE/SECCOMP、VIRTIO/VIRTIO_PCI/VIRTIO_MMIO/
│   │   VIRTIO_BLK/VIRTIO_NET、SERIAL_EARLYCON 等
│   └── riscv 专属：SERIAL_8250、SERIAL_8250_CONSOLE、RISCV_SBI、EFI、EFI_STUB
├── make olddefconfig
├── 断言：
│   ├── DEVTMPFS/EXT4_FS/CGROUPS/VIRTIO_BLK/VIRTIO_NET 等为 y
│   ├── CONFIG_SERIAL_8250_CONSOLE=y
│   └── CONFIG_EFI=y、CONFIG_EFI_STUB=y（供 OpenSBI+EDK2/GRUB 启动）
├── make -j2 Image
│   └── 产物：$BUILD/arch/riscv/boot/Image
├── 生成静态 initramfs 烟测：
│   ├── $LFS/tools/bin/riscv64-unknown-linux-gnu-gcc -static init.c -> init
│   ├── cpio -> initrd.cpio
│   └── qemu-system-riscv64 -machine virt -m 512M -smp 1 -nographic -monitor none
│       -no-reboot -bios default -kernel arch/riscv/boot/Image -initrd initrd.cpio
│       -append "console=ttyS0 panic=-1 rdinit=/init"
│       ├── -bios default 加载 QEMU 内置 OpenSBI v1.6（M 模式）进入 S 模式内核
│       └── 日志：OpenSBI v1.6 ... -> printk: legacy console [ttyS0] enabled
│           -> KERNEL_BOOT_USERSPACE_OK
└── 安装：
    ├── $LFS/boot/Image-7.1.8     （27,460,608 bytes，sha256 9c37eb45...1b3a）
    ├── $LFS/boot/System.map-7.1.8
    ├── $LFS/boot/config-7.1.8
    └── out/targets/riscv64/kernel/{Image,System.map,config}
```

内核最终配置（`build/targets/riscv64/lfs/boot/config-7.1.8`）关键项：

```text
CONFIG_64BIT=y                    CONFIG_RISCV=y
CONFIG_MMU=y                      CONFIG_RISCV_SBI=y
# CONFIG_RISCV_BOOT_SPINWAIT is not set
# CONFIG_RELOCATABLE is not set   # CONFIG_RANDOMIZE_BASE is not set
CONFIG_CMDLINE=""                 CONFIG_EFI=y
CONFIG_EFI_STUB=y                 CONFIG_EFI_GENERIC_STUB=y
CONFIG_PCI=y                      CONFIG_VIRTIO_PCI=y
CONFIG_VIRTIO_MMIO=y              CONFIG_VIRTIO_BLK=y
CONFIG_VIRTIO_NET=y               CONFIG_EXT4_FS=y
CONFIG_BLK_DEV_INITRD=y           CONFIG_SERIAL_EARLYCON=y
CONFIG_SERIAL_8250=y              CONFIG_SERIAL_8250_CONSOLE=y
CONFIG_POWER_RESET_SYSCON=y       # syscon-poweroff/reboot
```

`chapter10-kernel-boot.log` 证据：

```text
OpenSBI v1.6
Platform Name : riscv-virtio,qemu
[    0.000000] Linux version 7.1.8 (builder@buildhost)
  (riscv64-unknown-linux-gnu-gcc (GCC) 16.2.0, GNU ld (GNU Binutils) 2.47.20260726)
  #1 SMP PREEMPT Fri Dec 25 04:37:31 CST 2026
[    0.663760] printk: legacy console [ttyS0] disabled
[    0.678217] printk: legacy console [ttyS0] enabled
KERNEL_BOOT_USERSPACE_OK
```

## 4. ext4 根镜像：chapter10-image.sh

```text
scripts/lfs/stages/chapter10-image.sh
├── require chapter10-kernel.done、$LFS/lib64/lp64d/libc.so.6、$LFS/usr/lib/systemd/systemd
├── 若目标 gdb 缺失：scripts/build-gdb-target.sh
│   └── out/targets/riscv64/gdb-target/bin/{gdb,riscv64-unknown-linux-gnu-gdb}
├── 若目标 gdbserver 缺失：scripts/build-gdbserver.sh
│   └── out/targets/riscv64/gdbserver/bin/gdbserver
├── 安装目标 gdb/gdbserver 到 $LFS/usr/bin
├── STAGE_DIR=build/targets/riscv64/lfs-build/chapter10-image/root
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
│   │   └── riscv64 实际使用 ttyS0（8250 UART）
│   ├── systemd-hwdb --root="$STAGE_DIR" --usr update -> hwdb.bin
│   ├── PTO note normalization：跳过（TARGET_HAS_LINX_OVERLAY=0）
│   └── staging bash smoke -> STAGE_BASH_OK
├── tar --numeric-owner --owner=0 --group=0 -C $STAGE_DIR -cf root.tar .
├── truncate -s 4096M lfs-riscv64.img
├── mke2fs -q -F -t ext4 -L riscv64-lfs -U 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10 -d root.tar lfs-riscv64.img
├── e2fsck -fn lfs-riscv64.img
├── debugfs 断言：
│   ├── /sbin/init -> ../usr/lib/systemd/systemd
│   ├── /usr/lib/systemd/systemd、/usr/bin/bash、/tmp 1777
│   ├── /usr/bin/{gcc,cc,g++,gdb,gdbserver,vim,vi,killall,fuser,pstree}
│   ├── cc1/cc1plus、/usr/include/stdio.h、libc.a、libstdc++.a、libgcc_eh.a
│   └── /etc/{fstab,machine-id}、/usr/lib/udev/hwdb.bin
├── QEMU -kernel 镜像冒烟（riscv 分支）：
│   ├── BOOT_CMD='echo CHAPTER10_IMAGE_BOOT_OK;
│   │   /usr/bin/systemctl --version | head -1; poweroff -f'
│   ├── qemu-system-riscv64 -nographic -monitor none -machine virt
│   │   -m 512M -smp 1 -no-reboot -bios default
│   │   -kernel $LFS/boot/Image-7.1.8
│   │   -drive if=none,id=vd0,file=lfs-riscv64.img,format=raw,snapshot=on
│   │   -device virtio-blk-device,drive=vd0
│   │   -append 'loglevel=7 console=ttyS0 panic=-1 root=/dev/vda rw
│   │             init=/usr/bin/bash -- -c "..."'
│   └── 断言 EXT4-fs (vda) mounted、CHAPTER10_IMAGE_BOOT_OK、
│       systemd 261 (261.2)、reboot: Power down、qemu exit=0
└── 发布软链：images/targets/riscv64/lfs-riscv64.img
```

`chapter10-image-boot.log` 证据：

```text
[    0.000000] Linux version 7.1.8 (builder@buildhost)
  (riscv64-unknown-linux-gnu-gcc (GCC) 16.2.0, GNU ld (GNU Binutils) 2.47.20260726)
  #1 SMP PREEMPT Fri Dec 25 04:37:31 CST 2026
[    0.000000] Kernel command line: loglevel=7 console=ttyS0 panic=-1 root=/dev/vda rw
  init=/usr/bin/bash -- -c "echo CHAPTER10_IMAGE_BOOT_OK; ..."
[    1.875021] EXT4-fs (vda): mounted filesystem
  5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10 r/w with ordered data mode. Quota mode: disabled.
CHAPTER10_IMAGE_BOOT_OK
systemd 261 (261.2)
[    2.379958] reboot: Power down
```

## 5. OpenSBI + UEFI + GRUB 根盘：chapter11-diskboot-uefi.sh（riscv64 分支）

```text
scripts/lfs/stages/chapter11-diskboot.sh
├── TARGET_HAS_LINX_OVERLAY=0
└── exec scripts/lfs/stages/chapter11-diskboot-uefi.sh
    ├── 前置：
    │   ├── require chapter10-kernel.done、chapter10-image.done
    │   ├── ROOTFS_IMG=$LFS_BUILD/chapter10-image/lfs-riscv64.img
    │   ├── require_exec $QEMU_SYSTEM（qemu-system-riscv64）
    │   └── host tools：mke2fs/debugfs/e2fsck/mkfs.vfat/mmd/mcopy/
    │       sfdisk/python3/sha256sum/dd/truncate/cp/file
    ├── riscv64 case 配置：
    │   ├── GRUB_FORMAT=riscv64-efi
    │   ├── EFI_NAME=BOOTRISCV64.EFI
    │   ├── KERNEL_SRC=$LFS/boot/Image-7.1.8
    │   ├── KERNEL_NAME=Image-7.1.8
    │   ├── KERNEL_CMDLINE="root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init"
    │   ├── QEMU_MACHINE_ARGS=(-machine virt)       # 不传 -cpu max，不传 -bios
    │   ├── FW_CODE_FD=edk2-riscv-code.fd
    │   ├── FW_VARS_FD=edk2-riscv-vars.fd
    │   ├── FW_MARKERS=("OpenSBI v" "RISC-V EDK2 firmware" "GRUB_START")
    │   └── BOOT_SCHEME="OpenSBI+UEFI+GRUB (RISC-V EDK2 pflash includes OpenSBI v1.6 + GRUB standalone riscv64-efi; ESP p1 + ext4 root p2)"
    ├── 纯源码 GRUB 2.14 工具构建（scripts/build-grub-efi.sh --target riscv64）：
    │   ├── 解包官方源码 vendor/lfs13.1sd/grub-2.14.tar.xz
    │   ├── GRUB_PREFIX=build/targets/riscv64/host/grub-efi
    │   ├── GRUB_MKSTANDALONE=$GRUB_PREFIX/bin/grub-mkstandalone
    │   └── GRUB_MODDIR=$GRUB_PREFIX/lib/grub/riscv64-efi
    ├── 固件准备（RISC-V EDK2 pflash）：
    │   ├── cp vendor/firmware/edk2-riscv-code.fd -> fw-code.fd
    │   │   └── 33,554,432 bytes（32 MiB），sha256 c3b779f86671c0cadf9cbdb274917a20210aeceb6f58b42d68406cdddfa48869
    │   ├── cp vendor/firmware/edk2-riscv-vars.fd -> fw-vars.tmpl（33,554,432 bytes）
    │   ├── VARS_SIZE=33554432
    │   └── truncate -s $VARS_SIZE fw-vars.fd（清零 vars，避免默认 BootOrder）
    ├── rootfs 副本：
    │   ├── cp --sparse=always lfs-riscv64.img -> rootfs-disk.img（4,294,967,296 bytes）
    │   ├── 写临时 fstab：
    │   │   /dev/vda2 / ext4 defaults 0 0
    │   │   proc /proc proc defaults 0 0
    │   │   sysfs /sys sysfs defaults 0 0
    │   │   devpts /dev/pts devpts gid=5,mode=620 0 0
    │   │   tmpfs /tmp tmpfs defaults 0 0
    │   │   tmpfs /run tmpfs mode=0755 0 0
    │   ├── debugfs -w -R "rm /etc/fstab"；write fstab；设置 mode/uid/gid
    │   ├── debugfs -w -R "write $KERNEL_SRC /boot/Image-7.1.8"
    │   ├── e2fsck -fn rootfs-disk.img
    │   └── 校验 fstab 与 /boot/Image-7.1.8 大小（27,460,608 bytes）
    ├── 生成内嵌 grub.cfg：
    │   ├── set timeout=0
    │   ├── set default=0
    │   ├── echo GRUB_START
    │   ├── search --no-floppy --file --set=root /boot/Image-7.1.8
    │   ├── echo GRUB_ROOT=$root
    │   ├── linux /boot/Image-7.1.8 root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
    │   ├── echo GRUB_LINUX_OK
    │   └── boot
    ├── 生成 GRUB standalone EFI：
    │   ├── GRUB_MODULES="part_gpt part_msdos fat ext2 normal linux boot
    │   │   search search_fs_file search_fs_uuid search_label echo serial terminal
    │   │   test configfile"
    │   ├── grub-mkstandalone -O riscv64-efi -d build/targets/riscv64/host/grub-efi/lib/grub/riscv64-efi
    │   │   --modules="$GRUB_MODULES" --locales="" --fonts="" --themes=""
    │   │   -o BOOTRISCV64.EFI "boot/grub/grub.cfg=$GRUB_CFG"
    │   ├── 产物 BOOTRISCV64.EFI：4,009,984 bytes，sha256 cf5af77dd9907544c2da86aa96feac078d27971b7f3cc02d4bece3ac02a2a6d1
    │   └── file BOOTRISCV64.EFI -> 校验 PE32+ EFI 应用
    ├── 生成 64 MiB FAT32 ESP：
    │   ├── truncate -s 64M esp.img
    │   ├── mkfs.vfat -F 32 -n LFSESP esp.img
    │   ├── mmd -i esp.img ::/EFI ::/EFI/BOOT
    │   └── mcopy -i esp.img BOOTRISCV64.EFI ::/EFI/BOOT/BOOTRISCV64.EFI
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
    │   ├── timeout 300 qemu-system-riscv64 -machine virt -m 512M -smp 1
    │   │   -no-reboot -display none -serial stdio -monitor none
    │   │   -drive if=pflash,format=raw,readonly=on,file=fw-code.fd
    │   │   -drive if=pflash,format=raw,file=fw-vars.fd
    │   │   -drive if=none,id=vd0,file=lfs-riscv64-disk.img,format=raw,snapshot=on
    │   │   -device virtio-blk-pci,drive=vd0
    │   │   -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    │   │   └── 未指定 -bios => QEMU 默认 OpenSBI fw_dynamic 载入 0x80000000；
    │   │       pflash0/1 映射 0x20000000/0x22000000
    │   ├── FIFO 串口注入：
    │   │   ├── 等待 login: -> 发送 root -> 等待 Password: -> 发送 linx
    │   │   ├── 等待 bash-5.3#
    │   │   ├── 发送 CMDLINE / ROOT_SRC / ROOT_FSTYPE / SYSTEM_STATE /
    │   │   │   VDA2_PART / DISKBOOT_CHECK_DONE
    │   │   └── systemctl poweroff -> 等待 QEMU 退出
    │   └── 断言：
    │       ├── FW_MARKERS：OpenSBI v、RISC-V EDK2 firmware、GRUB_START
    │       ├── GRUB_ROOT=hd0,gpt2
    │       ├── GRUB_LINUX_OK
    │       ├── CMDLINE=... root=/dev/vda2
    │       ├── ROOT_SRC=/dev/vda2、ROOT_FSTYPE=ext4
    │       ├── SYSTEM_STATE=running、VDA2_PART=1、DISKBOOT_CHECK_DONE
    │       ├── 无 Oops/LINX_DIE/Unable to handle kernel/Kernel panic
    │       └── qemu exit=0
    ├── 写日志：
    │   ├── logs/targets/riscv64/lfs/chapter11-diskboot-firmware.log
    │   ├── logs/targets/riscv64/lfs/chapter11-diskboot-boot.log
    │   └── logs/targets/riscv64/lfs/chapter11-diskboot-boot.clean.log
    ├── 写 build/targets/riscv64/L4.done
    ├── touch build/targets/riscv64/lfs-stamps/chapter11-diskboot.done
    └── 发布软链：images/targets/riscv64/lfs-riscv64-disk.img
```

## 6. 启动全流程：从 QEMU virt reset 到登录

```text
QEMU (LFS-riscv64) 进程
└── qemu-system-riscv64 -machine virt -m 512M -smp 1 -no-reboot
    ├── virt_memmap（hw/riscv/virt.c）：
    │   ├── VIRT_MROM   0x1000    + 0xf000      # reset vector + fw_dynamic_info
    │   ├── VIRT_FLASH  0x20000000 + 0x4000000  # 2 × 32 MiB pflash
    │   │   ├── pflash0 0x20000000：fw-code.fd（EDK2 code，只读）
    │   │   └── pflash1 0x22000000：fw-vars.fd（清零 vars）
    │   ├── VIRT_DRAM   0x80000000 + 512 MiB    # -m 512M -> 0x80000000..0x9FFFFFFF
    │   ├── VIRT_UART0  0x10000000              # ns16550a（内核 ttyS0）
    │   ├── VIRT_CLINT  0x2000000               # mswi/mtimer
    │   ├── VIRT_PLIC   0x0c000000              # 中断控制器
    │   ├── VIRT_PCIE_ECAM 0x30000000 / VIRT_PCIE_MMIO 0x40000000
    │   └── VIRT_FW_CFG 0x10100000
    ├── -drive if=pflash ... fw-code.fd/fw-vars.fd
    │   ├── pflash0 = RISC-V EDK2 UEFI code（32 MiB，只读）
    │   ├── pflash1 = 清零 vars（32 MiB）
    │   └── 注意：不含 OpenSBI；OpenSBI 由 QEMU 默认 -bios 路径加载
    ├── -drive if=none,id=vd0,file=lfs-riscv64-disk.img,format=raw,snapshot=on
    │   └── -device virtio-blk-pci,drive=vd0
    │       └── virt machine PCIe 根复合体上的 virtio-blk（UEFI Misc Device）
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    │   └── 客体内 eth0（10.0.2.15/24，systemd-networkd）
    └── -serial stdio（L4 验证）/ -display gtk -serial chardev:serhub（窗口模式）
        │
        ▼
阶段 0：QEMU 机器初始化（hw/riscv/virt.c + boot.c）
├── virt_machine_done()：
│   ├── firmware_name = riscv_default_firmware_name() -> opensbi-riscv64-generic-fw_dynamic.bin
│   ├── start_addr = VIRT_DRAM base = 0x80000000
│   ├── riscv_find_and_load_firmware():
│   │   ├── riscv_find_firmware(NULL, default) -> "opensbi-riscv64-generic-fw_dynamic.bin"
│   │   └── riscv_load_firmware() -> 载入 0x80000000（M-mode OpenSBI v1.6）
│   ├── pflash_blk0 存在且 firmware != "none"：
│   │   ├── riscv_setup_firmware_boot(machine)：无 -kernel 时不写 fw_cfg
│   │   └── kernel_entry = VIRT_FLASH base = 0x20000000（S-mode 下一阶段 = EDK2）
│   ├── fdt_load_addr = riscv_compute_fdt_addr(...) -> 0x9FE00000
│   │   └── riscv_load_fdt(0x9FE00000, machine->fdt)
│   └── riscv_setup_rom_reset_vec(..., start_addr=0x80000000, kernel_entry=0x20000000):
│       ├── MROM reset_vec @0x1000：
│       │   auipc t0, %pcrel_hi(fw_dyn)   # 取 fw_dynamic_info 地址
│       │   addi  a2, t0, %pcrel_lo
│       │   csrr  a0, mhartid
│       │   ld    a1, 32(t0)              # a1 = FDT = 0x9FE00000
│       │   ld    t0, 24(t0)              # t0 = 0x80000000（OpenSBI 入口）
│       │   jr    t0
│       └── riscv_rom_copy_firmware_info()：写入 fw_dynamic_info64：
│           ├── magic/version、boot_hart=0
│           ├── next_mode = FW_DYNAMIC_INFO_NEXT_MODE_S
│           └── next_addr = kernel_entry = 0x20000000
│
▼
阶段 A：OpenSBI v1.6（M 模式，0x80000000）
├── 启动日志：
│   ├── OpenSBI v1.6
│   ├── Platform Name: riscv-virtio,qemu；Platform Features: medeleg
│   ├── Platform HART Count: 1
│   ├── IPI Device: aclint-mswi；Timer Device: aclint-mtimer @ 10000000Hz
│   ├── Console Device: uart8250；Reboot: syscon-reboot；Shutdown: syscon-poweroff
│   ├── Firmware Base: 0x80000000；Firmware Size: 325 KB
│   ├── RW Offset: 0x40000；RW Size: 69 KB；Heap/Scratch 区域信息
│   ├── Runtime SBI Version: 2.0
│   ├── Standard SBI Extensions: ipi,pmu,srst,hsm,rfnc,time,base,legacy,dbcn
│   ├── Experimental: sse,fwft,dbtr
│   ├── Domain0 Name: root；Boot HART: 0；Region00..07 权限表
│   └── Boot HART Priv Version: v1.12；Base ISA: rv64imafdch；
│       ISA Extensions: sstc,zicntr,zihpm,zicboz,zicbom,sdtrig,svadu
├── OpenSBI 建立 M-mode 运行时（SBI v2.0 服务：timer/IPI/RFENCE/HSM/SRST 等）
└── 移交 Domain0（S-mode）：
    ├── Domain0 Next Address : 0x0000000020000000  # pflash0 EDK2 入口
    ├── Domain0 Next Arg1    : 0x000000009fe00000  # FDT
    ├── Domain0 Next Mode    : S-mode
    └── mret -> 0x20000000（a0=hartid 0, a1=FDT, a2=fw_dynamic_info）
    │
    ▼
阶段 B：RISC-V EDK2 UEFI 固件（S 模式，pflash0 @0x20000000）
├── 固件入口：SecStartup() BootHartId: 0x0, DeviceTreeAddress=0x9FE00000
├── MemoryPeimInitialization:
│   ├── System RAM @ 0x80000000 - 0x9FFFFFFF（512 MiB）
│   ├── Reserved Memory: 0x80000000 + 0x40000（OpenSBI code）
│   └── Reserved Memory: 0x80040000 + 0x20000（OpenSBI RW）
├── PlatformPeimInitialization: Build FDT HOB - FDT at address: 0x9FE00000
├── 加载 DxeCore @ 0x8315A000（EntryPoint 0x8315A240）
│   ├── DXE 驱动：DevicePathDxe、PcdDxe、ReportStatusCodeRouterRuntimeDxe、
│   │   StatusCodeHandlerRuntimeDxe、FdtClientDxe、CpuDxeRiscV64 等
│   ├── CpuDxeRiscV64: InitializeCpu (Firmware Context @0x83FFFFA8, mBootHartId=0)
│   │   └── RiscVConfigureMmu: SATP mode 10 successfully configured
│   ├── BdsDxe.efi @ 0x9FCFF000（EntryPoint 0x9FCFF28A）
│   └── 安全策略：EndOfDxe 后允许 3rd party image 加载
├── BDS 阶段：
│   ├── 版本横幅：RISC-V EDK2 firmware version edk2-stable202408-prebuilt.qemu.org
│   ├── VirtioBlkInit：
│   │   ├── LbaSize=0x200[B] NumBlocks=0x821800[Lba]（8,525,824 sectors = 4,365,221,888 B）
│   │   └── FirstAligned=0x0[Lba] PhysBlkSize=0x1[Lba] ...
│   ├── 解析 GPT 分区：
│   │   ├── Index 0: Start LBA 0x800 (2048) End 0x207FF，size 0x20000（64 MiB，ESP）
│   │   ├── Index 1: Start LBA 0x20800 (133120) End 0x8207FF，size 0x800000（4 GiB，root）
│   │   └── "Valid efi partition table header" / "Installed Fat filesystem"（ESP）
│   ├── Boot 选项：
│   │   ├── Boot0000: UiApp
│   │   ├── Boot0001: UEFI Misc Device（virtio-blk-pci 上的 GPT 磁盘）
│   │   └── Boot0002: EFI Internal Shell
│   ├── [Bds]BdsWait 5s -> [Bds]Booting UEFI Misc Device
│   ├── 打开 ESP 启动文件：
│   │   ├── FSOpen: Open '\EFI\BOOT\BOOTRISCV64.EFI' Success
│   │   ├── DevicePath: PciRoot(0x0)/Pci(0x1,0x0)/HD(1,GPT,22222222-3333-4444-5555-666666666666,0x800,0x20000)/\EFI\BOOT\BOOTRISCV64.EFI
│   │   └── LoadImage -> 0x9DED5000（EntryPoint 0x9DED6000，镜像 0x3D3000 = 4,009,984 B）
│   └── 启动 GRUB standalone riscv64-efi（PE32+ EFI application）
    │
    ▼
阶段 C：GRUB standalone riscv64-efi
├── 内嵌 grub.cfg：
│   ├── set timeout=0 / set default=0
│   ├── echo GRUB_START
│   ├── search --no-floppy --file --set=root /boot/Image-7.1.8
│   │   └── 定位到 GPT p2（日志 GRUB_ROOT=hd0,gpt2）
│   ├── linux /boot/Image-7.1.8 root=/dev/vda2 rw console=ttyS0 loglevel=2
│   │   panic=-1 init=/sbin/init
│   │   └── 从 ext4 p2 读取 Image-7.1.8；准备 cmdline
│   ├── echo GRUB_LINUX_OK
│   └── boot
├── GRUB 通过 UEFI LoadImage/StartImage 加载 Image 的 PE/COFF 入口：
│   └── 日志：Loading driver at 0x00098A08000 EntryPoint=0x00099651FDA
│       （Image 被载入 ~0x98A08000；PE 入口 = __efistub_efi_pe_entry）
│   └── 日志：[Security] 3rd party image[0] can be loaded after EndOfDxe:
│       MemoryMapped(0x2,0x9A4A4000,0x9BED4400).
    │
    ▼
阶段 D：Linux 7.1.8 riscv Image（Image 头 + EFI stub -> _start_kernel）
├── Image 头部（arch/riscv/kernel/head.S __HEAD / _start:19 + efi-header.S + image.h）：
│   ├── CONFIG_EFI：
│   │   ├── c.li s4,-13        # 压缩指令 opcode 形成 PE 魔数 "MZ"
│   │   └── j _start_kernel    # 裸 Image 启动入口（无 UEFI 时）
│   ├── .dword 0x200000        # Image load offset（S-mode RV64：2 MiB）
│   ├── .dword _end - _start   # Effective size of kernel image
│   ├── .dword __HEAD_FLAGS    # LE 标志
│   ├── .word RISCV_HEADER_VERSION (0x00000002) / .word 0 / .dword 0
│   ├── .ascii "RISCV\0\0\0"   # RISCV_IMAGE_MAGIC
│   ├── .balign 4; .ascii "RSC\x05"   # RISCV_IMAGE_MAGIC2
│   ├── .word pe_head_start - _start
│   └── __EFI_PE_HEADER：
│       ├── IMAGE_NT_SIGNATURE、IMAGE_FILE_MACHINE_RISCV64
│       ├── PE32+、AddressOfEntryPoint = __efistub_efi_pe_entry - _start
│       ├── Subsystem=EFI_APPLICATION、SizeOfImage=_end-_start
│       └── SectionAlignment=PECOFF_SECTION_ALIGNMENT、NX_COMPAT
├── EFI stub（drivers/firmware/efi/libstub/）：
│   ├── efi_pe_entry()                      [efi-stub-entry.c:35]
│   │   ├── 取 LOADED_IMAGE_PROTOCOL
│   │   ├── efi_handle_cmdline()            [efi-stub.c:115]
│   │   │   └── 读取 GRUB 传入的 "root=/dev/vda2 rw console=ttyS0 ..."
│   │   ├── check_platform_features()       [riscv.c:59]
│   │   │   ├── get_boot_hartid_from_efi()  [riscv.c:46]
│   │   │   │   └── RISCV_EFI_BOOT_PROTOCOL.get_boot_hartid()
│   │   │   └── 失败则 get_boot_hartid_from_fdt() [riscv.c:18]
│   │   │       └── 取 FDT /chosen/boot-hartid（EDK2 提供）
│   │   ├── handle_kernel_image()           [riscv-stub.c:26]
│   │   │   ├── kernel_size=_edata-_start、codesize、memsize
│   │   │   ├── image_addr=_start、image_size=reserve_size=kernel_memsize
│   │   │   └── efi_kaslr_relocate_kernel(..., efi_kaslr_get_phys_seed())
│   │   │       （CONFIG_RANDOMIZE_BASE/RELOCATABLE 未启用：不随机化）
│   │   └── efi_stub_common()               [efi-stub.c:153]
│   │       └── efi_boot_kernel()           [fdt.c:344]
│   │           ├── allocate_new_fdt_and_exit_boot()  [fdt.c:223]
│   │           │   ├── 取固件 FDT（EFI config table DEVICE_TREE_GUID）
│   │           │   ├── 写入 /chosen bootargs = 内核 cmdline
│   │           │   ├── 重定位/更新 FDT、memreserve
│   │           │   └── ExitBootServices()
│   │           └── efi_enter_kernel(kernel_addr, fdt_addr, fdt_size) [riscv.c:84]
│   │               ├── kernel_entry = entrypoint + stext_offset()
│   │               │   └── stext_offset() = _start_kernel - _start [riscv-stub.c:14]
│   │               ├── csr_write(CSR_SATP, 0)   # 关闭 MMU
│   │               └── jump_kernel(hartid, fdt) # a0=hartid, a1=FDT
│   └── 此时 CPU：S-mode，a0=hartid 0，a1=FDT（0x9FE00000），MMU=off
├── riscv 内核入口（arch/riscv/kernel/head.S）：
│   ├── _start_kernel()                     [head.S:210]
│   │   ├── csrw CSR_IE, zero / CSR_IP, zero     # 屏蔽中断
│   │   ├── S-mode 分支（CONFIG_RISCV_M_MODE 未开）：
│   │   │   └── li t0,0x2; csrw CSR_SCOUNTEREN,t0  # 允许读 time CSR
│   │   ├── load_global_pointer
│   │   ├── csrc CSR_STATUS, SR_FS_VS            # 禁用 FPU/Vector
│   │   ├── 清 BSS；boot_cpu_hartid = a0（hartid）
│   │   ├── 初始化 tp=init_task、sp=init_thread_union 栈
│   │   ├── mv a0, a1                            # setup_vm(dtb_pa)
│   │   ├── call setup_vm                        # arch/riscv/mm/init.c:1032
│   │   │   ├── dtb_early_pa = dtb_pa（0x9FE00000）
│   │   │   ├── 建立 FDT fixmap 映射（dtb_early_va）
│   │   │   ├── 建立早期内核页表（early_pg_dir）
│   │   │   └── 记录内核虚实偏移（CONFIG_MMU）
│   │   ├── call relocate_enable_mmu             # head.S
│   │   │   ├── 计算 satp（mode + early_pg_dir>>PAGE_SHIFT）
│   │   │   └── csrw CSR_SATP; sfence.vma -> 启用 MMU 并重定位 PC
│   │   ├── .Lsetup_trap_vector、恢复 C 环境（tp/sp）
│   │   ├── scs_load_current / kasan_early_init
│   │   ├── call soc_early_init
│   │   └── tail start_kernel                   [head.S:328]
│   └── start_kernel()                            [init/main.c:972]
│       ├── setup_arch(&command_line)             [arch/riscv/kernel/setup.c:312]
│       │   ├── parse_dtb()                       [setup.c:258]
│       │   │   ├── early_init_dt_scan(dtb_early_va, dtb_early_pa)
│       │   │   ├── 解析 QEMU virt 设备树：CPU(1 hart)、memory@80000000、
│       │   │   │   CPU 中断控制器/PLIC、CLINT/ACLINT、8250 UART、
│       │   │   │   virtio-mmio、PCIe host、syscon-poweroff/reboot
│       │   │   └── pr_info("Machine model: ...")
│       │   ├── setup_initial_init_mm(_stext, _etext, _edata, _end)
│       │   ├── early_ioremap_setup()
│       │   ├── sbi_init()                        # 建立 SBI v2.0 调用（time/IPI/RFENCE/HSM 等）
│       │   ├── jump_label_init()、parse_early_param()
│       │   ├── efi_init()                        # EFI runtime/内存映射
│       │   ├── paging_init()                     # 完整页表、线性映射
│       │   ├── acpi_boot_table_init()；acpi_disabled -> unflatten_device_tree()
│       │   ├── misc_mem_init()、init_resources()、kasan_init()
│       │   ├── setup_smp()
│       │   └── riscv_init_cbo_blocksizes()、riscv_fill_hwcap()、
│       │       apply_boot_alternatives()、init_rt_signal_env()
│       ├── 驱动/子系统初始化：
│       │   ├── 8250 UART @0x10000000 -> ttyS0（console=ttyS0）
│       │   ├── PLIC、CLINT/ACLINT timer、SBI
│       │   ├── PCIe host generic -> virtio-blk-pci（vda/vda2）、virtio-net-pci（eth0）
│       │   ├── ext4 挂载 /dev/vda2 为根（fstab 同为 /dev/vda2）
│       │   └── devtmpfs /proc /sys /run 初始化
│       ├── mm_init / sched_init / rest_init
│       └── kernel_init()                         [init/main.c:1539]
│           └── run_init_process("/sbin/init")   [init/main.c:1604]
│               └── /sbin/init -> ../usr/lib/systemd/systemd
│
▼
阶段 E：systemd（PID 1）
├── 输出：Welcome to riscv64 LFS 13.1-systemd (riscv64)!
├── 挂载根分区 /dev/vda2（ext4，virtio-blk-pci）并切换 root
├── 加载 systemd 单元：
│   ├── systemd-networkd（10-eth0.network 10.0.2.15/24、10-lo.network）
│   ├── systemd-resolved（stub 127.0.0.53）
│   ├── systemd-logind / D-Bus
│   └── serial-getty@ttyS0.service
│       ├── 早期：Expecting device /dev/ttyS0...；
│       │   A start job is running for /dev/ttyS0 (11s / 1min 30s)
│       ├── 设备就绪：Found device /dev/ttyS0. -> Started Serial Getty on ttyS0.
│       └── ExecStart=-/usr/sbin/agetty --noreset --noclear --keep-baud
│           115200,57600,38400,9600 - ${TERM} -> /bin/login
├── 串口控制台 ttyS0：
│   ├── 输出：riscv64 LFS 13.1-systemd (riscv64)
│   ├── 输出：Kernel 7.1.8 on an riscv64 (ttyS0)
│   └── 输出：riscv64 login:
└── 登录：
    └── root / linx -> -bash-5.3#
        ├── CMDLINE=BOOT_IMAGE=/boot/Image-7.1.8 root=/dev/vda2 rw
        │   console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
        ├── ROOT_SRC=/dev/vda2
        ├── ROOT_FSTYPE=ext4
        ├── SYSTEM_STATE=running
        ├── VDA2_PART=1
        └── DISKBOOT_CHECK_DONE
```

## 7. 磁盘与根盘布局、L4 证据

```text
build/targets/riscv64/lfs-build/chapter11-diskboot/lfs-riscv64-disk.img
├── 总大小：4,365,221,888 bytes（8,525,824 sectors = 0x821800，512 B/sector）
├── GPT：
│   ├── label-id：11111111-2222-3333-4444-555555555555
│   ├── protective MBR（mbr[446+4]==0xee）
│   ├── p1 EFI System（FAT32 ESP，LBA 2048，131072 sectors = 64 MiB）
│   │   ├── type C12A7328-F81F-11D2-BA4B-00A0C93EC93B
│   │   ├── uuid 22222222-3333-4444-5555-666666666666，name "EFI System"
│   │   └── /EFI/BOOT/BOOTRISCV64.EFI（GRUB standalone riscv64-efi，4,009,984 B）
│   └── p2 LFS root（ext4，LBA 133120，8388608 sectors = 4 GiB）
│       ├── type 0FC63DAF-8483-4772-8E79-3D69D8477DE4
│       ├── uuid 33333333-4444-5555-6666-777777777777，name "LFS root"
│       ├── /etc/fstab -> /dev/vda2 / ext4 defaults 0 0
│       ├── /boot/Image-7.1.8（27,460,608 bytes）
│       ├── /sbin/init -> /usr/lib/systemd/systemd
│       ├── /etc/systemd/system/serial-getty@ttyS0.service.d/login.conf
│       ├── /etc/systemd/network/10-eth0.network、10-lo.network
│       └── 目标 gcc/g++、gdb/gdbserver、vim、psmisc、网络工具
└── 分区几何与验证：
    ├── python 校验 MBR/GPT/FAT32/ext4 magic
    ├── e2fsck -fn rootfs-disk.img（fstab 与 /boot/Image-7.1.8 大小校验）
    └── UEFI 日志：Start LBA 0x800..0x207FF（ESP）、0x20800..0x8207FF（root）

QEMU 启动时固件/内存布局：
├── MROM     0x1000       reset_vec + fw_dynamic_info（next_addr=0x20000000）
├── pflash0  0x20000000   EDK2 UEFI code（32 MiB，只读）
├── pflash1  0x22000000   EDK2 vars（32 MiB，清零）
├── DRAM     0x80000000   OpenSBI v1.6 驻留（325 KB；code 0x80000000+0x40000、RW 0x80040000+0x20000）
├── FDT      0x9FE00000   QEMU 生成设备树，传给 OpenSBI 与 EDK2
└── DRAM     0x80000000..0x9FFFFFFF（512 MiB，其中 0x8005FFFF 以上供 EDK2/内核使用）
```

当前 `build/targets/riscv64/L4.done` 记录：

```text
target: riscv64
level: L4 (independent UEFI+GRUB disk boot)
boot_scheme: OpenSBI+UEFI+GRUB (RISC-V EDK2 pflash includes OpenSBI v1.6 + GRUB standalone riscv64-efi; ESP p1 + ext4 root p2)
disk_image_sha256:       73f826a568c01d5393aaf07e46f4899af25209ab2f0f5e0ac09380f27ffe41b6
rootfs_image_sha256:     0eacda1a6c06fb59f0b8abbeea8f821d63a0468774164ed9391bc98a2abd34dc
disk_rootfs_copy_sha256: b7c01297ba63d7c09b481daec915ca78c56f34657764827e54bd90a097f2ed21
kernel:                  $LFS/boot/Image-7.1.8
kernel_sha256:           9c37eb45459cf762c2a0ff2b7f2d373b90d3fd750e1b41658ce9f2e3d8b91b3a
grub:                    GRUB 2.14（纯源码构建） (riscv64-efi)
grub_efi:                BOOTRISCV64.EFI
grub_efi_sha256:         cf5af77dd9907544c2da86aa96feac078d27971b7f3cc02d4bece3ac02a2a6d1
firmware_code:           edk2-riscv-code.fd
firmware_code_sha256:    c3b779f86671c0cadf9cbdb274917a20210aeceb6f58b42d68406cdddfa48869
firmware_vars:           zeroed 33554432 bytes (template edk2-riscv-vars.fd)
partitions:              p1=FAT32 ESP LBA=2048 sectors=131072 ; p2=ext4 root LBA=133120 sectors=8388608
cmdline:                 root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
result: PASS
```

`chapter11-diskboot-firmware.log` 固件链标记：

```text
OpenSBI v1.6
Loading driver at 0x0009FCFF000 EntryPoint=0x0009FCFF28A BdsDxe.efi
[BdsDxe] Locate Variable Policy protocol - Success
RISC-V EDK2 firmware version edk2-stable202408-prebuilt.qemu.org
    Boot0001: UEFI Misc Device 		 0x0001
[Bds]Booting UEFI Misc Device
GRUB_START
GRUB_ROOT=hd0,gpt2
GRUB_LINUX_OK
```

`chapter11-diskboot-boot.clean.log` 登录后自检：

```text
riscv64 LFS 13.1-systemd (riscv64)
Kernel 7.1.8 on an riscv64 (ttyS0)

riscv64 login: root
Password:
-bash-5.3# echo CMDLINE=$(cat /proc/cmdline)
CMDLINE=BOOT_IMAGE=/boot/Image-7.1.8 root=/dev/vda2 rw console=ttyS0 loglevel=2 panic=-1 init=/sbin/init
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
  cp vendor/firmware/edk2-riscv-vars.fd "$TMP_ROOT/riscv64-efivars.fd"
  qemu-system-riscv64
    ├── -name "LFS-riscv64"
    ├── -machine virt
    ├── -m 512M -smp 1 -no-reboot
    ├── -drive if=pflash,format=raw,readonly=on,file=vendor/firmware/edk2-riscv-code.fd
    ├── -drive if=pflash,format=raw,file=$TMP_ROOT/riscv64-efivars.fd
    ├── -drive if=none,id=vd0,file=images/targets/riscv64/lfs-riscv64-disk.img,format=raw,snapshot=on
    ├── -device virtio-blk-pci,drive=vd0
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    ├── -display gtk
    ├── -parallel none
    ├── -chardev vc,id=vcs0,cols=100,rows=40,logfile=$TMP_ROOT/riscv64-serial.log
    ├── -chardev socket,id=cons0,path=$TMP_ROOT/riscv64-console.sock,server=on,wait=off
    ├── -chardev hub,id=serhub,chardevs.0=vcs0,chardevs.1=cons0
    ├── -serial chardev:serhub
    └── -monitor unix=$TMP_ROOT/riscv64-monitor.sock,server=on,wait=off
    # 注意：不传 -bios（QEMU 默认加载 OpenSBI fw_dynamic）、不传 -kernel/-append

窗口内看到的串口链：
  OpenSBI v1.6 -> RISC-V EDK2 firmware -> [Bds]Booting UEFI Misc Device
  -> GRUB_START / GRUB_ROOT=hd0,gpt2 / GRUB_LINUX_OK
  -> Linux 7.1.8 riscv64 (Image EFI stub)
  -> systemd -> serial-getty@ttyS0
  -> riscv64 login: root / linx
  -> -bash-5.3# -> echo SHELL_READY_$(uname -m) -> SHELL_READY_riscv64

标准 L4 启动证据日志：
  logs/targets/riscv64/lfs/chapter11-diskboot-*.log
```

## 9. 相关测试与证据脚本

```text
riscv64 全量测试/CI：
├── make lfs TARGET=riscv64（31 阶段）
├── make ci-quick TARGETS="riscv64 ..." / make ci-matrix
│   ├── scripts/lfs/target-riscv64-opensbi-probe.sh（OpenSBI 探针）
│   │   └── logs/targets/riscv64/tests/opensbi-probe.log：3 passed
│   │       ├── QEMU OpenSBI firmware present:
│   │       │   /usr/share/qemu/opensbi-riscv64-generic-fw_dynamic.bin
│   │       │   -> /usr/lib/riscv64-linux-gnu/opensbi/generic/fw_dynamic.bin
│   │       ├── -bios default -> OpenSBI v1.6 banner（M 模式固件先于内核运行）
│   │       └── -bios none -> 无 OpenSBI banner（无 M 模式固件；Linux 需要 SBI）
│   ├── scripts/lfs/target-ch05-smoke.sh riscv64（L0 证据）
│   │   └── test-ch05-smoke.log：ELF 64-bit LSB UCB RISC-V, RVC, lp64d；
│   │       PASS: riscv64 chapter05 static hello
│   ├── tests/test-systemd-boot.sh（riscv 分支）
│   │   ├── qemu-system-riscv64 -machine virt -bios default
│   │   │   -kernel $LFS/boot/Image-7.1.8
│   │   │   -drive if=none,id=vd0,file=lfs-riscv64.img,format=raw,snapshot=on
│   │   │   -device virtio-blk-device,drive=vd0
│   │   │   -netdev user,id=n0 -device virtio-net-device,netdev=n0
│   │   │   -append 'loglevel=2 console=ttyS0 panic=-1 root=/dev/vda rw init=/sbin/init'
│   │   └── 20 项检查（login/systemd/logind/resolved/networkd/gcc/vim/psmisc）
│   │       └── logs/targets/riscv64/tests/test-systemd-boot.log: 20 passed, 0 failed
│   └── tests/test-gdbserver.sh -> tests/test-gdbserver-mainstream.sh（riscv 分支）
│       ├── qemu-system-riscv64 -machine virt -bios default
│       │   -device virtio-blk-device -device virtio-net-device（hostfwd）
│       └── logs/targets/riscv64/tests/test-gdbserver.log: 13 passed, 0 failed
├── scripts/verify-evidence.py --targets riscv64
│   ├── build/targets/riscv64/L4.done（result: PASS）
│   ├── 磁盘/内核/rootfs/rootfs-disk.img SHA256
│   ├── images/targets/riscv64/lfs-riscv64-disk.img 软链
│   ├── 31 个 lfs-stamps/*.done
│   ├── logs/targets/riscv64/lfs/chapter11-diskboot-*.log
│   └── logs/targets/riscv64/tests/{opensbi-probe,test-ch05-smoke,test-systemd-boot,test-gdbserver}.log
└── scripts/conformance-matrix.sh
    └── riscv64 判定 L4：ch5 smoke + ch6/ch7/ch8/ch10/ch11 stamps + 启动/调试证据
```

## 10. 关键源码/脚本位置索引

```text
scripts/lfs/stages/chapter11-diskboot.sh
  └── TARGET_HAS_LINX_OVERLAY=0 -> exec chapter11-diskboot-uefi.sh
scripts/lfs/stages/chapter11-diskboot-uefi.sh
  ├── riscv64 case（GRUB_FORMAT/EFI_NAME/KERNEL_CMDLINE/QEMU_MACHINE_ARGS/FW_MARKERS）
  ├── 纯源码 GRUB 构建（grub-efi-riscv64-bin）+ grub-mkstandalone + 内嵌 grub.cfg
  ├── 固件 pflash code/vars 准备（edk2-riscv-code.fd / edk2-riscv-vars.fd）
  ├── rootfs 副本 fstab + /boot/Image-7.1.8 注入
  ├── FAT32 ESP 与 GPT 磁盘构建 + python 校验
  └── qemu-system-riscv64 -machine virt 启动（无 -bios/-kernel）+ 串口登录/断言 + L4.done
scripts/lfs/stages/chapter10-kernel.sh
  └── riscv defconfig + SERIAL_8250/RISCV_SBI/EFI/EFI_STUB + Image + -bios default initramfs 冒烟
scripts/lfs/stages/chapter10-image.sh
  └── rootfs-stage.sh + mke2fs ext4 + QEMU -bios default -kernel 冒烟
scripts/lfs/rootfs-fix.sh
  └── serial-getty@ttyS0/ttyAMA0 drop-in、securetty、networkd/resolved、root/linx
src/targets/linx64/qemu-linx/hw/riscv/virt.c
  ├── virt_memmap（VIRT_MROM/VIRT_FLASH/VIRT_DRAM/VIRT_UART0/VIRT_CLINT/VIRT_PLIC/...）
  ├── virt_flash_create()/virt_flash_map()：pflash0@0x20000000 + pflash1@0x22000000（各 32 MiB）
  └── virt_machine_done()：OpenSBI 加载、pflash 检测、kernel_entry=0x20000000、FDT/reset_vec
src/targets/linx64/qemu-linx/hw/riscv/boot.c
  ├── riscv_default_firmware_name() -> opensbi-riscv64-generic-fw_dynamic.bin
  ├── riscv_find_and_load_firmware()/riscv_load_firmware()：OpenSBI 载入 0x80000000
  ├── riscv_setup_firmware_boot()/riscv_find_firmware()
  ├── riscv_setup_rom_reset_vec()：MROM reset_vec（a0=mhartid,a1=FDT,a2=fw_dyn）
  └── riscv_rom_copy_firmware_info()：fw_dynamic_info64 next_addr=0x20000000, next_mode=S
src/targets/riscv64/linux-7.1.8/
  ├── arch/riscv/kernel/head.S               # _start Image 头 + _start_kernel + relocate_enable_mmu
  ├── arch/riscv/kernel/efi-header.S         # __EFI_PE_HEADER（RISCV64 PE32+，AddressOfEntryPoint）
  ├── arch/riscv/include/asm/image.h         # RISCV_IMAGE_MAGIC "RISCV\0\0\0" / "RSC\x05"
  ├── arch/riscv/kernel/setup.c              # parse_dtb / setup_arch / sbi_init / efi_init
  ├── arch/riscv/kernel/efi.c                # EFI runtime 页表权限
  ├── arch/riscv/mm/init.c                   # setup_vm(dtb_pa) / dtb_early_va / 早期页表
  ├── drivers/firmware/efi/libstub/efi-stub-entry.c  # efi_pe_entry
  ├── drivers/firmware/efi/libstub/efi-stub.c        # efi_handle_cmdline / efi_stub_common
  ├── drivers/firmware/efi/libstub/riscv-stub.c      # stext_offset / handle_kernel_image / efi_icache_sync
  ├── drivers/firmware/efi/libstub/riscv.c           # boot hartid / check_platform_features / efi_enter_kernel
  ├── drivers/firmware/efi/libstub/fdt.c             # allocate_new_fdt_and_exit_boot / efi_boot_kernel
  └── init/main.c                            # start_kernel / kernel_init / run_init_process
build/targets/riscv64/L4.done
logs/targets/riscv64/lfs/chapter11-diskboot-{firmware,boot,boot.clean}.log
```
