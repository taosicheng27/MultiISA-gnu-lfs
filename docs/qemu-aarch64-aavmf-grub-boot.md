<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU (LFS-aarch64) + EDK2 AAVMF + GRUB + ext4 根盘源码分析与启动全流程

> 版本：V1.1.0（2026-12-26）
> 目标：aarch64（LFS 13.1-systemd，Linux 7.1.8，ARMv8-A）
> 相关脚本：`scripts/lfs/stages/chapter10-kernel.sh`、`chapter10-image.sh`、`chapter11-diskboot.sh`、`chapter11-diskboot-uefi.sh`
> 相关源码：`src/targets/aarch64/linux-7.1.8/`、`drivers/firmware/efi/libstub/`、`scripts/lfs/rootfs-fix.sh`

本文从 **aarch64 配置、arm64 Linux 内核构建、ext4 根镜像、EDK2 AAVMF + GRUB standalone、GPT 磁盘、QEMU virt 启动、客体内核 EFI stub 到 systemd 登录** 等层面，用文本树说明 `QEMU (LFS-aarch64)` 通过 `EDK2 AAVMF + GRUB + ext4 根盘` 启动 LFS-aarch64 的全流程。

## 1. 相关源码与组件总览

```text
$WORKSPACE/
├── config/targets/aarch64/
│   ├── target.env                        # aarch64 目标变量（triplet/arch/Image）
│   ├── components.lock                   # 目标锁
│   └── lfs-stages.tsv                    # 31 阶段清单（全部 done）
├── scripts/lfs/
│   ├── 00-env.sh                         # 目标环境/路径解析
│   ├── rootfs-fix.sh                     # systemd 账号/网络/resolved/ttyAMA0+root/linx
│   ├── rootfs-stage.sh                   # rootfs 裁剪/strip/gdb/hwdb/断言
│   └── stages/
│       ├── chapter10-kernel.sh           # arm64 Image 构建 + initramfs 冒烟
│       ├── chapter10-image.sh            # lfs-aarch64.img ext4 镜像 + -kernel 冒烟
│       ├── chapter11-diskboot.sh         # 非 linx 目标 -> exec chapter11-diskboot-uefi.sh
│       └── chapter11-diskboot-uefi.sh    # EDK2 AAVMF + GRUB standalone GPT 根盘
├── patches/targets/aarch64/              # 目标补丁（工具链等；L4 由共享脚本完成）
├── vendor/lfs13.1sd/grub-2.14.tar.xz     # 官方 GNU GRUB 2.14 纯源码包
├── scripts/build-grub-efi.sh             # 纯源码构建 grub-mkstandalone 与 arm64-efi 模块
├── build/targets/aarch64/host/grub-efi/
│   ├── bin/grub-mkstandalone             # 纯源码编译产出的 GRUB 2.14 工具
│   └── lib/grub/arm64-efi/              # arm64-efi 目标模块（*.mod）
├── vendor/firmware/
│   ├── edk2-aarch64-code.fd              # EDK2 AAVMF aarch64 code（pflash，64 MiB）
│   └── edk2-arm-vars.fd                  # AAVMF vars 模板（64 MiB，清零后使用）
├── src/targets/aarch64/
│   └── linux-7.1.8/                      # Linux 7.1.8 arm64 内核源码树
│       ├── arch/arm64/kernel/head.S      # Image 头 + primary_entry/__primary_switch
│       ├── arch/arm64/kernel/efi-header.S# PE/COFF EFI header（AddressOfEntryPoint）
│       ├── arch/arm64/kernel/efi.c       # arm64 EFI runtime 初始化
│       ├── arch/arm64/kernel/setup.c     # setup_arch / setup_machine_fdt
│       ├── arch/arm64/kernel/image.h     # Image header 魔数/标志宏
│       ├── drivers/firmware/efi/libstub/efi-stub-entry.c  # efi_pe_entry
│       ├── drivers/firmware/efi/libstub/efi-stub.c        # efi_stub_common
│       ├── drivers/firmware/efi/libstub/arm64-stub.c      # handle_kernel_image / primary_entry_offset
│       ├── drivers/firmware/efi/libstub/arm64.c           # efi_enter_kernel
│       ├── drivers/firmware/efi/libstub/fdt.c             # FDT 更新 + ExitBootServices
│       └── init/main.c                   # start_kernel -> kernel_init
├── build/targets/aarch64/
│   ├── lfs/boot/Image-7.1.8              # 内核产物（43,375,104 B）
│   ├── lfs-build/chapter10-image/lfs-aarch64.img     # 4 GiB ext4 根镜像
│   └── lfs-build/chapter11-diskboot/
│       ├── lfs-aarch64-disk.img          # GPT 根盘（p1 ESP + p2 ext4 root）
│       └── rootfs-disk.img               # fstab=/dev/vda2 + /boot/Image-7.1.8
├── build/targets/aarch64/L4.done          # L4 证据（SHA256/分区/结果）
├── logs/targets/aarch64/lfs/
│   ├── chapter11-diskboot-firmware.log
│   ├── chapter11-diskboot-boot.log
│   └── chapter11-diskboot-boot.clean.log
└── images/targets/aarch64/
    ├── lfs-aarch64.img
    └── lfs-aarch64-disk.img
```

> 说明：aarch64 的 QEMU 使用宿主 `qemu-system-aarch64`（Debian QEMU 10.0.13），
> 固件取自工作区 `vendor/firmware/` 纯源码构建的 EDK2 AAVMF pflash 镜像
> （由 `scripts/bootstrap/65-build-firmware.sh` 从 `vendor/src/edk2` 构建），GRUB 由
> `scripts/build-grub-efi.sh` 从官方 `vendor/lfs13.1sd/grub-2.14.tar.xz` 纯源码构建至 `build/targets/aarch64/host/grub-efi/`；工作区未保留 AAVMF/GRUB
> 上游完整源码树，因此本文对它们按“生成脚本 + 固件/GRUB 行为与启动日志 + 客体内核源码”展开。
> `chapter11-diskboot` 阶段运行时的中间产物 `BOOTAA64.EFI`、`fw-code.fd`、`fw-vars.fd`
> 记录在 `L4.done`/日志中；当前构建目录保留最终磁盘与 `rootfs-disk.img`。

## 2. aarch64 目标配置与阶段入口

```text
config/targets/aarch64/target.env
├── TARGET_NAME=aarch64
├── TARGET_ARCH_LABEL=aarch64
├── TARGET_TRIPLET=aarch64-unknown-linux-gnu
├── TARGET_BUILD_TRIPLET=x86_64-pc-linux-gnu
├── TARGET_KERNEL_ARCH=arm64
├── TARGET_KERNEL_ROOT=src/targets/aarch64/linux-7.1.8
├── TARGET_KERNEL_VERSION=7.1.8
├── TARGET_KERNEL_CONFIG=defconfig
├── TARGET_KERNEL_ARTIFACT=Image
├── TARGET_KERNEL_BOOT_IMAGE=boot/Image-7.1.8
├── TARGET_IMAGE_FILE=lfs-aarch64.img
├── TARGET_MESON_CPU_FAMILY=aarch64
├── TARGET_DYNAMIC_LOADER=ld-linux-aarch64.so.1
├── TARGET_DYNAMIC_LOADER_PATH=/lib/ld-linux-aarch64.so.1
├── TARGET_ELF_MACHINE=0xb7
├── TARGET_LIBDIR=/usr/lib
├── TARGET_SLIBDIR=/lib64
├── TARGET_LIBC_SO_PATH=/lib64/libc.so.6
├── TARGET_QEMU_USER=qemu-aarch64
├── TARGET_QEMU_SYSTEM=qemu-system-aarch64
├── TARGET_QEMU_USER_STATIC=qemu-aarch64-static
├── TARGET_HAS_LINX_OVERLAY=0             # 主流架构分支
├── TARGET_CONFORMANCE=L4
├── TARGET_OS_NAME="aarch64 LFS"
├── TARGET_OS_ID=aarch64-lfs
├── TARGET_ROOT=build/targets/aarch64
└── TARGET_IMAGES_ROOT=images/targets/aarch64

make lfs TARGET=aarch64
└── scripts/lfs/run-lfs.sh --target aarch64
    ├── 读取 config/targets/aarch64/lfs-stages.tsv（31 阶段）
    ├── chapter05 × 5  -> $LFS/tools 交叉工具链（aarch64-unknown-linux-gnu-*）
    ├── chapter06 × 21 -> $LFS 基础系统 + 自举 gcc/g++
    ├── chapter07-chroot
    ├── chapter08-system -> chapter08-extra-packages.sh
    ├── chapter10-kernel -> Image-7.1.8
    ├── chapter10-image  -> lfs-aarch64.img
    └── chapter11-diskboot -> exec chapter11-diskboot-uefi.sh
        └── EDK2 AAVMF + GRUB arm64-efi + ext4 root GPT 根盘
```

## 3. 内核构建：Linux 7.1.8 arm64 Image

```text
scripts/lfs/stages/chapter10-kernel.sh（TARGET_HAS_LINX_OVERLAY=0 -> Mainstream 分支）
├── lfs_ensure_kernel_source "$TARGET_KERNEL_ROOT"
│   ├── vendor/lfs13.1sd/linux-7.1.8.tar.xz
│   └── 解包到 src/targets/aarch64/linux-7.1.8
├── BUILD=build/targets/aarch64/lfs-build/kernel-7.1.8
├── MAKE_KERNEL=(make -C $KERNEL_ROOT O=$BUILD ARCH=arm64 HOSTCC=cc HOSTCXX=c++
│               CROSS_COMPILE=$LFS/tools/bin/aarch64-unknown-linux-gnu-)
├── make defconfig
├── scripts/config --file $BUILD/.config --enable ...
│   ├── 通用：DEVTMPFS、DEVTMPFS_MOUNT、TMPFS、PROC_FS、SYSFS、
│   │   BLK_DEV_INITRD、EXT4_FS、BLK_DEV_LOOP、CGROUPS、NAMESPACES、
│   │   EPOLL/SIGNALFD/TIMERFD/EVENTFD/AIO/INOTIFY/FANOTIFY、
│   │   SYSVIPC/POSIX_MQUEUE/SECCOMP、VIRTIO/VIRTIO_PCI/VIRTIO_MMIO/
│   │   VIRTIO_BLK/VIRTIO_NET、SERIAL_EARLYCON 等
│   └── arm64 专属：SERIAL_AMBA_PL011、SERIAL_AMBA_PL011_CONSOLE、
│       ARM_PSCI_FW、PCI、PCI_HOST_GENERIC、EFI、EFI_STUB
├── make olddefconfig
├── 断言：
│   ├── DEVTMPFS/EXT4_FS/CGROUPS/VIRTIO_BLK/VIRTIO_NET 等为 y
│   ├── CONFIG_SERIAL_AMBA_PL011_CONSOLE=y
│   └── CONFIG_EFI=y、CONFIG_EFI_STUB=y（供 AAVMF/GRUB 启动）
├── make -j2 Image
│   └── 产物：$BUILD/arch/arm64/boot/Image
├── 生成静态 initramfs 烟测：
│   ├── $LFS/tools/bin/aarch64-unknown-linux-gnu-gcc -static init.c -> init
│   ├── cpio -> initrd.cpio
│   └── qemu-system-aarch64 -machine virt -cpu max -m 512M -smp 1
│       -nographic -monitor none -no-reboot
│       -kernel arch/arm64/boot/Image -initrd initrd.cpio
│       -append "console=ttyAMA0 panic=-1 rdinit=/init"
│       等待 KERNEL_BOOT_USERSPACE_OK
│       （日志：printk: console [ttyAMA0] enabled -> KERNEL_BOOT_USERSPACE_OK）
└── 安装：
    ├── $LFS/boot/Image-7.1.8     （43,375,104 bytes，sha256 9ba1f805...41bd）
    ├── $LFS/boot/System.map-7.1.8
    ├── $LFS/boot/config-7.1.8
    └── out/targets/aarch64/kernel/{Image,System.map,config}
```

内核最终配置（`build/targets/aarch64/lfs/boot/config-7.1.8`）关键项：

```text
CONFIG_ARM64=y                    CONFIG_ARM64_4K_PAGES=y
CONFIG_RANDOMIZE_BASE=y           CONFIG_CMDLINE=""
CONFIG_EFI=y                      CONFIG_EFI_STUB=y
CONFIG_EFI_GENERIC_STUB=y         CONFIG_ARM_PSCI_FW=y
CONFIG_ARM_GIC_V3=y               CONFIG_ARM_ARCH_TIMER=y
CONFIG_PCI_HOST_GENERIC=y         CONFIG_VIRTIO_BLK=y
CONFIG_VIRTIO_NET=y               CONFIG_EXT4_FS=y
CONFIG_SERIAL_AMBA_PL011=y        CONFIG_SERIAL_AMBA_PL011_CONSOLE=y
```

`chapter10-kernel-boot.log` 证据：

```text
[    0.000000] Linux version 7.1.8 (builder@buildhost)
  (aarch64-unknown-linux-gnu-gcc (GCC) 16.2.0, GNU ld (GNU Binutils) 2.47.20260726)
  #1 SMP PREEMPT Fri Dec 25 03:53:56 CST 2026
[    0.391380] printk: console [ttyAMA0] enabled
KERNEL_BOOT_USERSPACE_OK
```

## 4. ext4 根镜像：chapter10-image.sh

```text
scripts/lfs/stages/chapter10-image.sh
├── require chapter10-kernel.done、$LFS/lib64/libc.so.6、$LFS/usr/lib/systemd/systemd
├── 若目标 gdb 缺失：scripts/build-gdb-target.sh
│   └── out/targets/aarch64/gdb-target/bin/{gdb,aarch64-unknown-linux-gnu-gdb}
├── 若目标 gdbserver 缺失：scripts/build-gdbserver.sh
│   └── out/targets/aarch64/gdbserver/bin/gdbserver
├── 安装目标 gdb/gdbserver 到 $LFS/usr/bin
├── STAGE_DIR=build/targets/aarch64/lfs-build/chapter10-image/root
├── bash scripts/lfs/rootfs-stage.sh
│   ├── tar 裁剪复制 $LFS -> STAGE_DIR（去 tools/docs/locale/.la/plugin 等）
│   ├── strip_one --strip-debug：目标 gcc/g++/ld/cc1/cc1plus/.a/.so
│   ├── 安装 /usr/bin/{gdb,gdbserver}
│   ├── bash scripts/lfs/rootfs-fix.sh "$STAGE_DIR"
│   │   ├── systemd 账号/组、messagebus
│   │   ├── /etc/{fstab,machine-id,hostname,passwd,group,shadow,...}
│   │   ├── 串口 drop-in（ttyS0 与 ttyAMA0 均配置）：
│   │   │   /etc/systemd/system/serial-getty@ttyAMA0.service.d/login.conf
│   │   │   ExecStart=
│   │   │   ExecStart=-/usr/sbin/agetty --noreset --noclear --keep-baud 115200,57600,38400,9600 - ${TERM}
│   │   ├── /etc/securetty 追加 ttyAMA0；/etc/shadow root 口令 "linx"（sha512-crypt）
│   │   ├── systemd-networkd 10-eth0.network（10.0.2.15/24）与 10-lo.network
│   │   ├── systemd-resolved stub 127.0.0.53 + resolved.conf.d
│   │   ├── 标准 /etc 文件、mask journal-flush、刷新 .updated
│   │   └── 说明：同一份 rootfs-fix 同时服务五目标，aarch64 实际使用 ttyAMA0
│   ├── systemd-hwdb --root="$STAGE_DIR" --usr update -> hwdb.bin
│   ├── PTO note normalization：跳过（TARGET_HAS_LINX_OVERLAY=0）
│   └── staging bash smoke -> STAGE_BASH_OK
├── tar --numeric-owner --owner=0 --group=0 -C $STAGE_DIR -cf root.tar .
├── truncate -s 4096M lfs-aarch64.img
├── mke2fs -q -F -t ext4 -L aarch64-lfs -U 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10 -d root.tar lfs-aarch64.img
├── e2fsck -fn lfs-aarch64.img
├── debugfs 断言：
│   ├── /sbin/init -> ../usr/lib/systemd/systemd
│   ├── /usr/lib/systemd/systemd、/usr/bin/bash、/tmp 1777
│   ├── /usr/bin/{gcc,cc,g++,gdb,gdbserver,vim,vi,killall,fuser,pstree}
│   ├── cc1/cc1plus、/usr/include/stdio.h、libc.a、libstdc++.a、libgcc_eh.a
│   └── /etc/{fstab,machine-id}、/usr/lib/udev/hwdb.bin
├── QEMU -kernel 镜像冒烟（arm64 分支）：
│   ├── BOOT_CMD='echo CHAPTER10_IMAGE_BOOT_OK;
│   │   /usr/bin/systemctl --version | head -1; poweroff -f'
│   ├── qemu-system-aarch64 -nographic -monitor none -machine virt -cpu max
│   │   -m 512M -smp 1 -no-reboot
│   │   -kernel $LFS/boot/Image-7.1.8
│   │   -drive if=none,id=vd0,file=lfs-aarch64.img,format=raw,snapshot=on
│   │   -device virtio-blk-device,drive=vd0
│   │   -append 'loglevel=7 console=ttyAMA0 panic=-1 root=/dev/vda rw
│   │             init=/usr/bin/bash -- -c "..."'
│   └── 断言 EXT4-fs (vda) mounted、CHAPTER10_IMAGE_BOOT_OK、
│       systemd 261 (261.2)、reboot: Power down、qemu exit=0
└── 发布软链：images/targets/aarch64/lfs-aarch64.img
```

`chapter10-image-boot.log` 证据：

```text
[    0.000000] Linux version 7.1.8 (builder@buildhost) ... #1 SMP PREEMPT ...
[    1.497295] EXT4-fs (vda): mounted filesystem
  5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10 r/w with ordered data mode.
CHAPTER10_IMAGE_BOOT_OK
systemd 261 (261.2)
[    2.333129] reboot: Power down
```

## 5. UEFI+GRUB 根盘：chapter11-diskboot-uefi.sh（aarch64 分支）

```text
scripts/lfs/stages/chapter11-diskboot.sh
├── TARGET_HAS_LINX_OVERLAY=0
└── exec scripts/lfs/stages/chapter11-diskboot-uefi.sh
    ├── 前置：
    │   ├── require chapter10-kernel.done、chapter10-image.done
    │   ├── ROOTFS_IMG=$LFS_BUILD/chapter10-image/lfs-aarch64.img
    │   ├── require_exec $QEMU_SYSTEM（qemu-system-aarch64）
    │   └── host tools：mke2fs/debugfs/e2fsck/mkfs.vfat/mmd/mcopy/
    │       sfdisk/python3/sha256sum/dd/truncate/cp/file
    ├── aarch64 case 配置：
    │   ├── GRUB_FORMAT=arm64-efi
    │   ├── EFI_NAME=BOOTAA64.EFI
    │   ├── KERNEL_SRC=$LFS/boot/Image-7.1.8
    │   ├── KERNEL_NAME=Image-7.1.8
    │   ├── KERNEL_CMDLINE="root=/dev/vda2 rw console=ttyAMA0 loglevel=2 panic=-1 init=/sbin/init"
    │   ├── QEMU_MACHINE_ARGS=(-machine virt -cpu max)
    │   ├── FW_CODE_FD=edk2-aarch64-code.fd
    │   ├── FW_VARS_FD=edk2-arm-vars.fd
    │   ├── FW_MARKERS=("UEFI firmware" "GRUB_START")
    │   └── BOOT_SCHEME="UEFI+GRUB (EDK2 AAVMF aarch64 pflash + GRUB standalone arm64-efi; ESP p1 + ext4 root p2)"
    ├── 纯源码 GRUB 2.14 工具构建（scripts/build-grub-efi.sh --target aarch64）：
    │   ├── 解包官方源码 vendor/lfs13.1sd/grub-2.14.tar.xz
    │   ├── GRUB_PREFIX=build/targets/aarch64/host/grub-efi
    │   ├── GRUB_MKSTANDALONE=$GRUB_PREFIX/bin/grub-mkstandalone
    │   └── GRUB_MODDIR=$GRUB_PREFIX/lib/grub/arm64-efi
    ├── 固件准备（EDK2 AAVMF）：
    │   ├── cp vendor/firmware/edk2-aarch64-code.fd -> fw-code.fd
    │   │   └── 67,108,864 bytes（64 MiB），sha256 47765fe344818cbc464b1c14ae658fb4b854f5c2ceffa982411731eb4865594d
    │   ├── cp vendor/firmware/edk2-arm-vars.fd -> fw-vars.tmpl（67,108,864 bytes）
    │   ├── VARS_SIZE=67108864
    │   └── truncate -s $VARS_SIZE fw-vars.fd（清零 vars，避免默认 BootOrder）
    ├── rootfs 副本：
    │   ├── cp --sparse=always lfs-aarch64.img -> rootfs-disk.img（4,294,967,296 bytes）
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
    │   └── 校验 fstab 与 /boot/Image-7.1.8 大小（43,375,104 bytes）
    ├── 生成内嵌 grub.cfg：
    │   ├── set timeout=0
    │   ├── set default=0
    │   ├── echo GRUB_START
    │   ├── search --no-floppy --file --set=root /boot/Image-7.1.8
    │   ├── echo GRUB_ROOT=$root
    │   ├── linux /boot/Image-7.1.8 root=/dev/vda2 rw console=ttyAMA0 loglevel=2 panic=-1 init=/sbin/init
    │   ├── echo GRUB_LINUX_OK
    │   └── boot
    ├── 生成 GRUB standalone EFI：
    │   ├── GRUB_MODULES="part_gpt part_msdos fat ext2 normal linux boot
    │   │   search search_fs_file search_fs_uuid search_label echo serial terminal
    │   │   test configfile"
    │   ├── grub-mkstandalone -O arm64-efi -d build/targets/aarch64/host/grub-efi/lib/grub/arm64-efi
    │   │   --modules="$GRUB_MODULES" --locales="" --fonts="" --themes=""
    │   │   -o BOOTAA64.EFI "boot/grub/grub.cfg=$GRUB_CFG"
    │   ├── 产物 BOOTAA64.EFI：4,358,144 bytes，sha256 00d106a641e1ca345edd0070326c27b5ba93d7d608253fb7e0ca061bf407de32
    │   └── file BOOTAA64.EFI -> 校验 PE32+ EFI 应用
    ├── 生成 64 MiB FAT32 ESP：
    │   ├── truncate -s 64M esp.img
    │   ├── mkfs.vfat -F 32 -n LFSESP esp.img
    │   ├── mmd -i esp.img ::/EFI ::/EFI/BOOT
    │   └── mcopy -i esp.img BOOTAA64.EFI ::/EFI/BOOT/BOOTAA64.EFI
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
    ├── L4 QEMU 启动（无 -kernel/-append）：
    │   ├── qemu_test_lock（flock $TMP_ROOT/qemu-system-test.lock）
    │   ├── timeout 300 qemu-system-aarch64 -machine virt -cpu max -m 512M -smp 1
    │   │   -no-reboot -display none -serial stdio -monitor none
    │   │   -drive if=pflash,format=raw,readonly=on,file=fw-code.fd
    │   │   -drive if=pflash,format=raw,file=fw-vars.fd
    │   │   -drive if=none,id=vd0,file=lfs-aarch64-disk.img,format=raw,snapshot=on
    │   │   -device virtio-blk-pci,drive=vd0
    │   │   -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    │   ├── FIFO 串口注入：
    │   │   ├── 等待 login: -> 发送 root -> 等待 Password: -> 发送 linx
    │   │   ├── 等待 bash-5.3#
    │   │   ├── 发送 CMDLINE / ROOT_SRC / ROOT_FSTYPE / SYSTEM_STATE /
    │   │   │   VDA2_PART / DISKBOOT_CHECK_DONE
    │   │   └── systemctl poweroff -> 等待 QEMU 退出
    │   └── 断言：
    │       ├── FW_MARKERS：UEFI firmware、GRUB_START
    │       ├── GRUB_ROOT=hd0,gpt2
    │       ├── GRUB_LINUX_OK
    │       ├── CMDLINE=... root=/dev/vda2
    │       ├── ROOT_SRC=/dev/vda2、ROOT_FSTYPE=ext4
    │       ├── SYSTEM_STATE=running、VDA2_PART=1、DISKBOOT_CHECK_DONE
    │       ├── 无 Oops/LINX_DIE/Unable to handle kernel/Kernel panic
    │       └── qemu exit=0
    ├── 写日志：
    │   ├── logs/targets/aarch64/lfs/chapter11-diskboot-firmware.log
    │   ├── logs/targets/aarch64/lfs/chapter11-diskboot-boot.log
    │   └── logs/targets/aarch64/lfs/chapter11-diskboot-boot.clean.log
    ├── 写 build/targets/aarch64/L4.done
    ├── touch build/targets/aarch64/lfs-stamps/chapter11-diskboot.done
    └── 发布软链：images/targets/aarch64/lfs-aarch64-disk.img
```

## 6. 启动全流程：从 QEMU virt + AAVMF 到登录

```text
QEMU (LFS-aarch64) 进程
└── qemu-system-aarch64 -machine virt -cpu max -m 512M -smp 1 -no-reboot
    ├── -drive if=pflash,format=raw,readonly=on,file=fw-code.fd
    │   └── EDK2 AAVMF aarch64 code（64 MiB UEFI 固件，映射为 pflash 只读）
    ├── -drive if=pflash,format=raw,file=fw-vars.fd
    │   └── 清零 AAVMF vars（64 MiB NVRAM 变量存储）
    ├── -drive if=none,id=vd0,file=lfs-aarch64-disk.img,format=raw,snapshot=on
    │   └── -device virtio-blk-pci,drive=vd0
    │       └── QEMU virt PCIe 根复合体上的 virtio-blk（AAVMF 识别为 UEFI Misc Device）
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    │   └── 客体内 eth0（10.0.2.15/24，systemd-networkd）
    └── -serial stdio（L4 验证）/ -display gtk -serial chardev:serhub（窗口模式）
        │   平台设备（-machine virt -cpu max）：GICv3、ARM generic timer、
        │   PSCI（EL2/EL1 切换与关机）、PL011 UART（ttyAMA0）、PCIe host generic
        ▼
阶段 A：EDK2 AAVMF UEFI 固件
├── QEMU 从 pflash 加载 AAVMF code + vars
├── 固件启动（日志）：
│   ├── UEFI firmware (version edk2-stable202408-prebuilt.qemu.org built at 16:28:50 on Sep 12 2024)
│   ├── 非致命日志：ArmTrngLib / TPM2（Tcg2）未提供、若干可选驱动 start failed
│   └── "Image type X64 can't be loaded on AARCH64 UEFI system."（固件跳过 x64 选项 ROM）
├── BdsDxe 启动管理器枚举 PCIe 设备：
│   ├── 日志：BdsDxe: loading Boot0001 "UEFI Misc Device" from PciRoot(0x0)/Pci(0x1,0x0)
│   └── 日志：BdsDxe: starting Boot0001 "UEFI Misc Device" from PciRoot(0x0)/Pci(0x1,0x0)
├── UEFI 读取 virtio-blk 磁盘 GPT：
│   ├── p1：FAT32 ESP（64 MiB）
│   ├── p2：ext4 root（4 GiB）
│   └── 识别 ESP 的 arm64 EFI 启动文件：
│       └── /EFI/BOOT/BOOTAA64.EFI（GRUB standalone arm64-efi）
└── 以 UEFI 应用方式执行 BOOTAA64.EFI（PE32+ AArch64 EFI application）
    │
    ▼
阶段 B：GRUB standalone arm64-efi
├── 内嵌 grub.cfg：
│   ├── set timeout=0 / set default=0
│   ├── echo GRUB_START
│   ├── search --no-floppy --file --set=root /boot/Image-7.1.8
│   │   └── 定位到 GPT p2（日志 GRUB_ROOT=hd0,gpt2）
│   ├── linux /boot/Image-7.1.8 root=/dev/vda2 rw console=ttyAMA0 loglevel=2
│   │   panic=-1 init=/sbin/init
│   │   └── 从 ext4 p2 读取 Image-7.1.8；准备 cmdline/initrd 信息
│   ├── echo GRUB_LINUX_OK
│   └── boot
└── 启动 arm64 Linux Image：
    └── Image 是 PE/COFF + EFI stub 镜像，UEFI 通过 PE 头 AddressOfEntryPoint
        进入 __efistub_efi_pe_entry（不是直接跳 ARM64 Image 裸头）
    │
    ▼
阶段 C：Linux 7.1.8 arm64 Image（EFI stub -> 解压/重定位 -> 内核启动）
├── Image 头部（arch/arm64/kernel/head.S __HEAD 与 efi-header.S）：
│   ├── efi_signature_nop：ccmp x18,#0,#0xd,pl（opcode 形成 PE 魔数 "MZ"）
│   ├── b primary_entry（偏移 4，裸 Image 启动入口）
│   ├── .quad 0（load offset）、_kernel_size_le、_kernel_flags_le、reserved×3
│   ├── .ascii "ARM\x64"（ARM64_IMAGE_MAGIC，偏移 0x38）
│   └── .long .Lpe_header_offset -> __EFI_PE_HEADER：
│       ├── IMAGE_NT_SIGNATURE、IMAGE_FILE_MACHINE_ARM64、PE32+
│       ├── AddressOfEntryPoint = __efistub_efi_pe_entry - .L_head
│       └── Subsystem=EFI_APPLICATION、SizeOfImage=_end-.L_head
├── EFI stub（drivers/firmware/efi/libstub/）：
│   ├── efi_pe_entry()                      [efi-stub-entry.c:35]
│   │   ├── 校验 EFI_SYSTEM_TABLE_SIGNATURE；取 LOADED_IMAGE_PROTOCOL
│   │   ├── efi_handle_cmdline()            [efi-stub.c:115]
│   │   │   └── 读取 GRUB 传入的 "root=/dev/vda2 rw console=ttyAMA0 ..."
│   │   ├── handle_kernel_image()           [arm64-stub.c:17]
│   │   │   ├── 校验 image_base==_text、SEGMENT_ALIGN 对齐
│   │   │   ├── 计算 kernel_size=_edata-_text、codesize、memsize
│   │   │   └── efi_kaslr_relocate_kernel(..., efi_kaslr_get_phys_seed())
│   │   │       └── CONFIG_RANDOMIZE_BASE=y：按种子选择物理重定位基址
│   │   └── efi_stub_common()               [efi-stub.c:153]
│   │       └── efi_boot_kernel()           [fdt.c:344]
│   │           ├── allocate_new_fdt_and_exit_boot()  [fdt.c:223]
│   │           │   ├── 取固件 FDT（EFI config table DEVICE_TREE_GUID）
│   │           │   ├── 写入 /chosen bootargs = 内核 cmdline
│   │           │   ├── 重定位/更新 FDT（内存保留表 memreserve）
│   │           │   └── ExitBootServices()（此后由内核接管，无 UEFI 服务）
│   │           └── efi_enter_kernel(kernel_addr, fdt_addr, fdt_size) [arm64.c:131]
│   │               ├── enter_kernel = kernel_addr + primary_entry_offset()
│   │               │   └── primary_entry_offset() = primary_entry - _text [arm64-stub.c:48]
│   │               └── enter_kernel(fdt_addr, 0, 0, 0)
│   └── 此时 CPU：x0=FDT 物理地址，MMU=off，进入内核 primary_entry
├── arm64 内核入口（arch/arm64/kernel/head.S）：
│   ├── primary_entry()                     [head.S:85]
│   │   ├── record_mmu_state()              # 记录进入时 CurrentEL / MMU 状态（x19）
│   │   ├── preserve_boot_args()            # 保存 x0..x3；x0=FDT 存入 x21
│   │   ├── 切到 early_init_stack，__pi_create_init_idmap() 建立初始恒等映射页表
│   │   ├── init_kernel_el()                [head.S:270]  # 处理 EL2/VHE 或 EL1 入口
│   │   ├── __cpu_setup()                   # 处理器/TCR/MAIR 等初始化
│   │   └── __primary_switch()              [head.S:508]
│   │       ├── __enable_mmu()              # 打开 MMU
│   │       ├── __pi_early_map_kernel()     # 建立内核映射并重定位内核
│   │       └── br __primary_switched
│   ├── __primary_switched()                [head.S:220]
│   │   ├── 初始化 init_task、VBAR_EL1 = vectors
│   │   ├── __fdt_pointer = x21（FDT 物理地址）
│   │   ├── kimage_voffset = _text - x0（虚实偏移）
│   │   ├── set_cpu_boot_mode_flag() / finalise_el2()
│   │   └── bl start_kernel              [head.S:246]
│   └── start_kernel()                      [init/main.c:972]
│       ├── setup_arch(&command_line)       [arch/arm64/kernel/setup.c:281]
│       │   ├── setup_initial_init_mm(_text,_etext,_edata,_end)；kaslr_init()
│       │   ├── early_fixmap_init() / early_ioremap_init()
│       │   ├── setup_machine_fdt(__fdt_pointer)  [setup.c:170]
│       │   │   ├── fixmap_remap_fdt() + memblock_reserve(FDT)
│       │   │   ├── early_init_dt_scan()：从 DTB 解析 /
│       │   │   │   （QEMU virt 的 CPU、内存、GICv3、PL011、PSCI、PCIe 节点）
│       │   │   └── pr_info("Machine model: ...")；后续可读 /proc/device-tree
│       │   ├── jump_label_init()、parse_early_param()（解析 console=ttyAMA0 等）
│       │   ├── local_daif_restore()、cpu_uninstall_idmap()
│       │   ├── efi_init()                  # 建立 EFI runtime/内存映射
│       │   ├── arm64_memblock_init()       # 内存限制/保留区
│       │   ├── paging_init()               # 完整页表、线性映射
│       │   ├── acpi_boot_table_init()；acpi_disabled -> unflatten_device_tree()
│       │   ├── bootmem_init()、kasan_init()、request_standard_resources()
│       │   ├── psci_dt_init()              # 使用 DTB PSCI 节点（关机/CPU 启动）
│       │   ├── init_bootcpu_ops()、smp_init_cpus()、smp_build_mpidr_hash()
│       │   └── 警告检查 boot_args[1..3] 必须为 0（EFI stub 已传 0）
│       ├── 驱动/子系统初始化：
│       │   ├── PL011 UART -> ttyAMA0（console=ttyAMA0）
│       │   ├── GICv3 / arch timer / PSCI
│       │   ├── PCIe host generic -> virtio-blk-pci（vda/vda2）、virtio-net-pci（eth0）
│       │   ├── ext4 挂载 /dev/vda2 为根（fstab 同为 /dev/vda2）
│       │   └── devtmpfs /proc /sys /run 初始化
│       ├── mm_init / sched_init / rest_init
│       └── kernel_init()                    [init/main.c:1539]
│           └── run_init_process("/sbin/init")  [init/main.c:1604]
│               └── /sbin/init -> ../usr/lib/systemd/systemd
│
▼
阶段 D：systemd（PID 1）
├── 输出：Welcome to aarch64 LFS 13.1-systemd (aarch64)!
├── 挂载根分区 /dev/vda2（ext4，virtio-blk-pci）并切换 root
├── 加载 systemd 单元：
│   ├── systemd-networkd（10-eth0.network 10.0.2.15/24、10-lo.network）
│   ├── systemd-resolved（stub 127.0.0.53）
│   ├── systemd-logind / D-Bus
│   └── serial-getty@ttyAMA0.service
│       ├── 启动前期：Expecting device /dev/ttyAMA0...（等待设备节点出现约 11s）
│       ├── 设备就绪：Found device /dev/ttyAMA0. -> Started Serial Getty on ttyAMA0.
│       └── ExecStart=-/usr/sbin/agetty --noreset --noclear --keep-baud
│           115200,57600,38400,9600 - ${TERM} -> /bin/login
├── 串口控制台 ttyAMA0：
│   ├── 输出：aarch64 LFS 13.1-systemd (aarch64)
│   ├── 输出：Kernel 7.1.8 on an aarch64 (ttyAMA0)
│   └── 输出：aarch64 login:
└── 登录：
    └── root / linx -> -bash-5.3#
        ├── CMDLINE=BOOT_IMAGE=/boot/Image-7.1.8 root=/dev/vda2 rw
        │   console=ttyAMA0 loglevel=2 panic=-1 init=/sbin/init
        ├── ROOT_SRC=/dev/vda2
        ├── ROOT_FSTYPE=ext4
        ├── SYSTEM_STATE=running
        ├── VDA2_PART=1
        └── DISKBOOT_CHECK_DONE
```

## 7. 磁盘与根盘布局、L4 证据

```text
build/targets/aarch64/lfs-build/chapter11-diskboot/lfs-aarch64-disk.img
├── 总大小：4,365,221,888 bytes（8,525,824 sectors × 512）
├── GPT：
│   ├── label-id：11111111-2222-3333-4444-555555555555
│   ├── protective MBR（mbr[446+4]==0xee）
│   ├── p1 EFI System（FAT32 ESP，LBA 2048，131072 sectors = 64 MiB）
│   │   ├── type C12A7328-F81F-11D2-BA4B-00A0C93EC93B
│   │   ├── uuid 22222222-3333-4444-5555-666666666666，name "EFI System"
│   │   └── /EFI/BOOT/BOOTAA64.EFI（GRUB standalone arm64-efi，4,358,144 B）
│   └── p2 LFS root（ext4，LBA 133120，8388608 sectors = 4 GiB）
│       ├── type 0FC63DAF-8483-4772-8E79-3D69D8477DE4
│       ├── uuid 33333333-4444-5555-6666-777777777777，name "LFS root"
│       ├── /etc/fstab -> /dev/vda2 / ext4 defaults 0 0
│       ├── /boot/Image-7.1.8（43,375,104 bytes）
│       ├── /sbin/init -> /usr/lib/systemd/systemd
│       ├── /etc/systemd/system/serial-getty@ttyAMA0.service.d/login.conf
│       ├── /etc/systemd/network/10-eth0.network、10-lo.network
│       └── 目标 gcc/g++、gdb/gdbserver、vim、psmisc、网络工具
└── 分区几何与验证：
    ├── python 校验 MBR/GPT/FAT32/ext4 magic
    ├── e2fsck -fn rootfs-disk.img（fstab 与 /boot/Image-7.1.8 大小校验）
    └── 启动日志检查 UEFI firmware / GRUB_START / GRUB_ROOT=hd0,gpt2 /
        GRUB_LINUX_OK / CMDLINE / ROOT_SRC / ROOT_FSTYPE / SYSTEM_STATE /
        VDA2_PART / DISKBOOT_CHECK_DONE / 无 Oops/panic / qemu exit=0
```

当前 `build/targets/aarch64/L4.done` 记录：

```text
target: aarch64
level: L4 (independent UEFI+GRUB disk boot)
boot_scheme: UEFI+GRUB (EDK2 AAVMF aarch64 pflash + GRUB standalone arm64-efi; ESP p1 + ext4 root p2)
disk_image_sha256:       bdc76b2156af05ed7b6a0abb18362e71103bf7948fed88112691aae34c593784
rootfs_image_sha256:     ca91be407e78697e6274b24d0397faced0633ff8580c0761809609ac805a28db
disk_rootfs_copy_sha256: 86c1e06c0b6e4463a922ed84f138768e04d9c522e12b383ed35e85acf18b439a
kernel:                 $LFS/boot/Image-7.1.8
kernel_sha256:          9ba1f8059a99bf55e084b8fc9df7fb262c99d6f65f72af464d35db73337541bd
grub:                   GRUB 2.14（纯源码构建） (arm64-efi)
grub_efi:               BOOTAA64.EFI
grub_efi_sha256:        00d106a641e1ca345edd0070326c27b5ba93d7d608253fb7e0ca061bf407de32
firmware_code:          edk2-aarch64-code.fd
firmware_code_sha256:   47765fe344818cbc464b1c14ae658fb4b854f5c2ceffa982411731eb4865594d
firmware_vars:          zeroed 67108864 bytes (template edk2-arm-vars.fd)
partitions:             p1=FAT32 ESP LBA=2048 sectors=131072 ; p2=ext4 root LBA=133120 sectors=8388608
cmdline:                root=/dev/vda2 rw console=ttyAMA0 loglevel=2 panic=-1 init=/sbin/init
result: PASS
```

`chapter11-diskboot-firmware.log` 固件链标记：

```text
UEFI firmware (version edk2-stable202408-prebuilt.qemu.org built at 16:28:50 on Sep 12 2024)
BdsDxe: loading Boot0001 "UEFI Misc Device" from PciRoot(0x0)/Pci(0x1,0x0)
BdsDxe: starting Boot0001 "UEFI Misc Device" from PciRoot(0x0)/Pci(0x1,0x0)
GRUB_START
GRUB_ROOT=hd0,gpt2
GRUB_LINUX_OK
```

`chapter11-diskboot-boot.clean.log` 登录后自检：

```text
aarch64 LFS 13.1-systemd (aarch64)
Kernel 7.1.8 on an aarch64 (ttyAMA0)

aarch64 login: root
Password:
-bash-5.3# echo CMDLINE=$(cat /proc/cmdline)
CMDLINE=BOOT_IMAGE=/boot/Image-7.1.8 root=/dev/vda2 rw console=ttyAMA0 loglevel=2 panic=-1 init=/sbin/init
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
  cp vendor/firmware/edk2-arm-vars.fd "$TMP_ROOT/aarch64-efivars.fd"
  qemu-system-aarch64
    ├── -name "LFS-aarch64"
    ├── -machine virt -cpu max
    ├── -m 512M -smp 1 -no-reboot
    ├── -drive if=pflash,format=raw,readonly=on,file=vendor/firmware/edk2-aarch64-code.fd
    ├── -drive if=pflash,format=raw,file=$TMP_ROOT/aarch64-efivars.fd
    ├── -drive if=none,id=vd0,file=images/targets/aarch64/lfs-aarch64-disk.img,format=raw,snapshot=on
    ├── -device virtio-blk-pci,drive=vd0
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    ├── -display gtk
    ├── -parallel none
    ├── -chardev vc,id=vcs0,cols=100,rows=40,logfile=$TMP_ROOT/aarch64-serial.log
    ├── -chardev socket,id=cons0,path=$TMP_ROOT/aarch64-console.sock,server=on,wait=off
    ├── -chardev hub,id=serhub,chardevs.0=vcs0,chardevs.1=cons0
    ├── -serial chardev:serhub
    └── -monitor unix=$TMP_ROOT/aarch64-monitor.sock,server=on,wait=off

窗口内看到的串口链：
  UEFI firmware -> BdsDxe "UEFI Misc Device"
  -> GRUB_START / GRUB_ROOT=hd0,gpt2 / GRUB_LINUX_OK
  -> Linux 7.1.8 arm64 (Image EFI stub)
  -> systemd -> serial-getty@ttyAMA0
  -> aarch64 login: root / linx
  -> -bash-5.3# -> echo SHELL_READY_$(uname -m) -> SHELL_READY_aarch64

标准 L4 启动证据日志：
  logs/targets/aarch64/lfs/chapter11-diskboot-*.log
```

## 9. 相关测试与证据脚本

```text
aarch64 全量测试/CI：
├── make lfs TARGET=aarch64（31 阶段）
├── make ci-quick TARGETS="aarch64 ..." / make ci-matrix
│   ├── scripts/lfs/target-ch05-smoke.sh aarch64（L0 证据）
│   ├── tests/test-systemd-boot.sh（arm64 分支）
│   │   ├── qemu-system-aarch64 -machine virt -cpu max
│   │   │   -kernel $LFS/boot/Image-7.1.8
│   │   │   -drive if=none,id=vd0,file=lfs-aarch64.img,format=raw,snapshot=on
│   │   │   -device virtio-blk-device,drive=vd0
│   │   │   -netdev user,id=n0 -device virtio-net-device,netdev=n0
│   │   │   -append 'loglevel=2 console=ttyAMA0 panic=-1 root=/dev/vda rw init=/sbin/init'
│   │   └── 20 项检查（login/systemd/logind/resolved/networkd/gcc/vim/psmisc）
│   │       └── logs/targets/aarch64/tests/test-systemd-boot.log: 20 passed, 0 failed
│   └── tests/test-gdbserver.sh -> tests/test-gdbserver-mainstream.sh（arm64 -machine virt）
├── scripts/verify-evidence.py --targets aarch64
│   ├── build/targets/aarch64/L4.done（result: PASS）
│   ├── 磁盘/内核/rootfs/rootfs-disk.img SHA256
│   ├── images/targets/aarch64/lfs-aarch64-disk.img 软链
│   ├── 31 个 lfs-stamps/*.done
│   ├── logs/targets/aarch64/lfs/chapter11-diskboot-*.log
│   └── logs/targets/aarch64/tests/{test-systemd-boot,test-gdbserver}.log
└── scripts/conformance-matrix.sh
    └── aarch64 判定 L4：ch5 smoke + ch6/ch7/ch8/ch10/ch11 stamps + 启动/调试证据
```

## 10. 关键源码/脚本位置索引

```text
scripts/lfs/stages/chapter11-diskboot.sh
  └── TARGET_HAS_LINX_OVERLAY=0 -> exec chapter11-diskboot-uefi.sh
scripts/lfs/stages/chapter11-diskboot-uefi.sh
  ├── aarch64 case（GRUB_FORMAT/EFI_NAME/KERNEL_CMDLINE/QEMU_MACHINE_ARGS/FW_MARKERS）
  ├── 纯源码 GRUB 构建（grub-efi-arm64-bin）+ grub-mkstandalone + 内嵌 grub.cfg
  ├── 固件 pflash code/vars 准备（edk2-aarch64-code.fd / edk2-arm-vars.fd）
  ├── rootfs 副本 fstab + /boot/Image-7.1.8 注入
  ├── FAT32 ESP 与 GPT 磁盘构建 + python 校验
  └── qemu-system-aarch64 -machine virt -cpu max 启动 + 串口登录/断言 + L4.done
scripts/lfs/stages/chapter10-kernel.sh
  └── arm64 defconfig + PL011/PSCI/PCI_HOST_GENERIC/EFI/EFI_STUB + Image + initramfs 冒烟
scripts/lfs/stages/chapter10-image.sh
  └── rootfs-stage.sh + mke2fs ext4 + QEMU -kernel 冒烟
scripts/lfs/rootfs-fix.sh
  └── serial-getty@ttyAMA0/login drop-in、securetty ttyAMA0、networkd/resolved、root/linx
src/targets/aarch64/linux-7.1.8/
  ├── arch/arm64/kernel/head.S               # __HEAD Image 头 + primary_entry/__primary_switch/__primary_switched
  ├── arch/arm64/kernel/efi-header.S         # __EFI_PE_HEADER（ARM64 PE32+，AddressOfEntryPoint）
  ├── arch/arm64/kernel/efi.c                # arm64 EFI runtime 初始化
  ├── arch/arm64/kernel/image.h              # ARM64_IMAGE_MAGIC "ARM\x64" / HEAD_SYMBOLS
  ├── arch/arm64/kernel/setup.c              # setup_machine_fdt / setup_arch / efi_init / psci_dt_init
  ├── drivers/firmware/efi/libstub/efi-stub-entry.c  # efi_pe_entry
  ├── drivers/firmware/efi/libstub/efi-stub.c        # efi_handle_cmdline / efi_stub_common
  ├── drivers/firmware/efi/libstub/arm64-stub.c      # handle_kernel_image / primary_entry_offset
  ├── drivers/firmware/efi/libstub/arm64.c           # efi_enter_kernel
  ├── drivers/firmware/efi/libstub/fdt.c             # allocate_new_fdt_and_exit_boot / efi_boot_kernel
  └── init/main.c                            # start_kernel / kernel_init / run_init_process
build/targets/aarch64/L4.done
logs/targets/aarch64/lfs/chapter11-diskboot-{firmware,boot,boot.clean}.log
```
