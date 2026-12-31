<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU (LFS-x86_64) + EDK2 OVMF + GRUB + ext4 根盘源码分析与启动全流程

> 版本：V1.2.0（2026-12-29）
> 目标：x86_64（LFS 13.1-systemd，Linux 7.1.8）
> 相关脚本：`scripts/lfs/stages/chapter10-kernel.sh`、`chapter10-image.sh`、`chapter11-diskboot.sh`、`chapter11-diskboot-uefi.sh`
> 相关源码：`src/targets/x86_64/linux-7.1.8/`、`scripts/lfs/rootfs-fix.sh`

本文从 **x86_64 配置、Linux 内核构建、ext4 根镜像、EDK2 OVMF + GRUB standalone、GPT 磁盘、QEMU q35 启动、客体内核到 systemd 登录** 等层面，用文本树说明 `QEMU (LFS-x86_64)` 通过 `EDK2 OVMF + GRUB + ext4 根盘` 启动 LFS-x86_64 的全流程。

## 1. 相关源码与组件总览

```text
$WORKSPACE/
├── config/targets/x86_64/
│   ├── target.env                        # x86_64 目标变量
│   ├── components.lock                   # 目标锁
│   └── lfs-stages.tsv                    # 31 阶段清单（全部 done）
├── scripts/lfs/
│   ├── 00-env.sh                         # 目标环境/路径解析
│   ├── rootfs-fix.sh                     # systemd 账号/网络/resolved/login drop-in
│   ├── rootfs-stage.sh                   # rootfs 裁剪/strip/gdb/hwdb/断言
│   └── stages/
│       ├── chapter10-kernel.sh           # x86_64 内核 bzImage 构建 + initramfs 冒烟
│       ├── chapter10-image.sh            # lfs-x86_64.img ext4 镜像
│       ├── chapter11-diskboot.sh         # 非 linx 目标 -> exec chapter11-diskboot-uefi.sh
│       └── chapter11-diskboot-uefi.sh    # EDK2 OVMF + GRUB standalone GPT 根盘
├── patches/targets/x86_64/               # 目标补丁（内核/工具链等；L4 由共享脚本完成）
├── vendor/lfs13.1sd/grub-2.14.tar.xz     # 官方 GNU GRUB 2.14 纯源码包
├── scripts/build-grub-efi.sh             # 纯源码构建 grub-mkstandalone 与 x86_64-efi 模块
├── build/targets/x86_64/host/grub-efi/
│   ├── bin/grub-mkstandalone             # 纯源码编译产出的 GRUB 2.14 工具
│   └── lib/grub/x86_64-efi/              # x86_64-efi 目标模块（*.mod）
├── vendor/firmware/
│   ├── edk2-x86_64-code.fd           # EDK2 OVMF x86_64 code（pflash）
│   └── edk2-i386-vars.fd             # OVMF vars 模板（清零后使用）
├── src/targets/x86_64/
│   └── linux-7.1.8/                      # Linux 7.1.8 x86_64 内核源码树
│       ├── arch/x86/boot/header.S        # bzImage/PE/EFI stub 头
│       ├── arch/x86/boot/compressed/head_64.S  # 压缩内核 startup_64
│       ├── arch/x86/boot/compressed/misc.c     # extract_kernel
│       ├── arch/x86/kernel/head_64.S     # 解压后内核 startup_64
│       ├── arch/x86/kernel/setup.c       # setup_arch
│       └── init/main.c                   # start_kernel -> kernel_init
├── build/targets/x86_64/
│   ├── lfs/boot/bzImage-7.1.8            # 内核产物
│   ├── lfs-build/chapter10-image/lfs-x86_64.img      # 4G ext4 根镜像
│   └── lfs-build/chapter11-diskboot/
│       ├── lfs-x86_64-disk.img           # GPT 根盘（p1 ESP + p2 ext4 root）
│       └── rootfs-disk.img               # fstab=/dev/vda2 + /boot/bzImage-7.1.8
├── build/targets/x86_64/L4.done          # L4 证据（SHA256/分区/结果）
├── logs/targets/x86_64/lfs/
│   ├── chapter11-diskboot-firmware.log
│   ├── chapter11-diskboot-boot.log
│   └── chapter11-diskboot-boot.clean.log
└── images/targets/x86_64/
    ├── lfs-x86_64.img
    └── lfs-x86_64-disk.img
```

> 说明：x86_64 的 QEMU 使用宿主 `qemu-system-x86_64`（Debian QEMU 10.0.13），OVMF 固件取自工作区 `vendor/firmware/`，GRUB 由 `scripts/build-grub-efi.sh` 从官方 `vendor/lfs13.1sd/grub-2.14.tar.xz` 纯源码构建至 `build/targets/x86_64/host/grub-efi/`；工作区未保留 OVMF/GRUB 上游完整源码树，因此本文对它们按“源码配置/生成脚本 + 固件行为/启动日志 + 客体内核源码”展开。

## 2. x86_64 目标配置与阶段入口

```text
config/targets/x86_64/target.env
├── TARGET_NAME=x86_64
├── TARGET_TRIPLET=x86_64-lfs-linux-gnu
├── TARGET_BUILD_TRIPLET=x86_64-pc-linux-gnu
├── TARGET_KERNEL_ARCH=x86
├── TARGET_KERNEL_ROOT=src/targets/x86_64/linux-7.1.8
├── TARGET_KERNEL_VERSION=7.1.8
├── TARGET_KERNEL_CONFIG=x86_64_defconfig
├── TARGET_KERNEL_ARTIFACT=bzImage
├── TARGET_KERNEL_BOOT_IMAGE=boot/bzImage-7.1.8
├── TARGET_IMAGE_FILE=lfs-x86_64.img
├── TARGET_DYNAMIC_LOADER_PATH=/lib64/ld-linux-x86-64.so.2
├── TARGET_LIBDIR=/usr/lib
├── TARGET_SLIBDIR=/lib64
├── TARGET_LIBC_SO_PATH=/lib64/libc.so.6
├── TARGET_QEMU_USER=qemu-x86_64
├── TARGET_QEMU_SYSTEM=qemu-system-x86_64
├── TARGET_HAS_LINX_OVERLAY=0             # 主流架构分支
├── TARGET_CONFORMANCE=L4
├── TARGET_OS_ID=x86_64-lfs
└── TARGET_ROOT=build/targets/x86_64

make lfs TARGET=x86_64
└── scripts/lfs/run-lfs.sh --target x86_64
    ├── 读取 config/targets/x86_64/lfs-stages.tsv（31 阶段）
    ├── chapter05 × 5  -> $LFS/tools 交叉工具链
    ├── chapter06 × 21 -> $LFS 基础系统 + 自举 gcc/g++
    ├── chapter07-chroot
    ├── chapter08-system -> chapter08-extra-packages.sh
    ├── chapter10-kernel -> bzImage-7.1.8
    ├── chapter10-image  -> lfs-x86_64.img
    └── chapter11-diskboot -> exec chapter11-diskboot-uefi.sh
        └── EDK2 OVMF + GRUB + ext4 root GPT 根盘
```

## 3. 内核构建：Linux 7.1.8 x86_64 bzImage

```text
scripts/lfs/stages/chapter10-kernel.sh（TARGET_HAS_LINX_OVERLAY=0 -> Mainstream 分支）
├── lfs_ensure_kernel_source "$TARGET_KERNEL_ROOT"
│   ├── vendor/lfs13.1sd/linux-7.1.8.tar.xz
│   └── 解包到 src/targets/x86_64/linux-7.1.8
├── BUILD=build/targets/x86_64/lfs-build/kernel-7.1.8
├── MAKE_KERNEL=(make -C $KERNEL_ROOT O=$BUILD ARCH=x86 HOSTCC=cc HOSTCXX=c++)
├── make x86_64_defconfig
├── scripts/config --file $BUILD/.config --enable ...
│   ├── 通用：DEVTMPFS、DEVTMPFS_MOUNT、TMPFS、PROC_FS、SYSFS、
│   │   BLK_DEV_INITRD、EXT4_FS、BLK_DEV_LOOP、CGROUPS、NAMESPACES、
│   │   EPOLL/SIGNALFD/TIMERFD/EVENTFD/AIO/INOTIFY/FANOTIFY、
│   │   SYSVIPC/POSIX_MQUEUE/SECCOMP、VIRTIO/VIRTIO_PCI/VIRTIO_MMIO/
│   │   VIRTIO_BLK/VIRTIO_NET、SERIAL_EARLYCON 等
│   └── x86 专属：SERIAL_8250、SERIAL_8250_CONSOLE、ACPI、EFI、EFI_STUB
├── make olddefconfig
├── 断言：
│   ├── DEVTMPFS/EXT4_FS/CGROUPS/VIRTIO_BLK/VIRTIO_NET 等为 y
│   ├── CONFIG_SERIAL_8250_CONSOLE=y
│   └── CONFIG_EFI=y、CONFIG_EFI_STUB=y（供 UEFI/GRUB 启动）
├── make -j2 bzImage
│   └── 产物：$BUILD/arch/x86/boot/bzImage
├── 生成静态 initramfs 烟测：
│   ├── $LFS/tools/bin/x86_64-lfs-linux-gnu-gcc -static init.c -> init
│   ├── cpio -> initrd.cpio
│   └── qemu-system-x86_64 -machine pc -m 512M -smp 1 -nographic -monitor none -no-reboot
│       -kernel arch/x86/boot/bzImage -initrd initrd.cpio
│       -append "console=ttyS0 panic=-1 rdinit=/init"
│       等待 KERNEL_BOOT_USERSPACE_OK
└── 安装：
    ├── $LFS/boot/bzImage-7.1.8
    ├── $LFS/boot/System.map-7.1.8
    ├── $LFS/boot/config-7.1.8
    └── out/targets/x86_64/kernel/{bzImage,System.map,config}
```

## 4. ext4 根镜像：chapter10-image.sh

```text
scripts/lfs/stages/chapter10-image.sh
├── require chapter10-kernel.done、$LFS/lib64/libc.so.6、$LFS/usr/lib/systemd/systemd
├── 若目标 gdb 缺失：scripts/build-gdb-target.sh
│   └── out/targets/x86_64/gdb-target/bin/{gdb,x86_64-lfs-linux-gnu-gdb}
├── 若目标 gdbserver 缺失：scripts/build-gdbserver.sh
│   └── out/targets/x86_64/gdbserver/bin/gdbserver
├── 同步 gdb/gdbserver 到 $LFS/usr/bin
├── STAGE_DIR=build/targets/x86_64/lfs-build/chapter10-image/root
├── bash scripts/lfs/rootfs-stage.sh
│   ├── tar 裁剪复制 $LFS -> STAGE_DIR（去 tools/docs/locale/.la/plugin 等）
│   ├── strip_one --strip-debug：目标 gcc/g++/ld/cc1/cc1plus/.a/.so
│   ├── 安装 /usr/bin/{gdb,gdbserver}
│   ├── bash scripts/lfs/rootfs-fix.sh "$STAGE_DIR"
│   │   ├── systemd 账号/组、messagebus
│   │   ├── /etc/{fstab,machine-id,hostname,passwd,group,shadow,...}
│   │   ├── serial-getty@ttyS0 drop-in：
│   │   │   ExecStart=-/usr/sbin/agetty --noreset --noclear --keep-baud 115200,57600,38400,9600 - ${TERM}
│   │   ├── /etc/shadow：root 口令 "linx"（sha512-crypt）
│   │   ├── systemd-networkd 10-eth0.network（10.0.2.15/24）与 10-lo.network
│   │   ├── systemd-resolved stub 127.0.0.53 + resolved.conf.d
│   │   └── 标准 /etc 文件、mask journal-flush、刷新 .updated
│   ├── systemd-hwdb --root="$STAGE_DIR" --usr update -> hwdb.bin
│   ├── PTO note normalization：跳过（TARGET_HAS_LINX_OVERLAY=0）
│   ├── run_stage_bin：x86_64 host == target，原生运行 gcc/bash 校验
│   └── staging bash smoke -> STAGE_BASH_OK
├── tar --numeric-owner --owner=0 --group=0 -C $STAGE_DIR -cf root.tar .
├── truncate -s 4096M lfs-x86_64.img
├── mke2fs -q -F -t ext4 -L x86_64-lfs -U 5b1e7a3c-9d42-4f68-a0c1-2e7d8b6f4a10 -d root.tar lfs-x86_64.img
├── e2fsck -fn lfs-x86_64.img
├── debugfs 断言：
│   ├── /sbin/init -> ../usr/lib/systemd/systemd
│   ├── /usr/lib/systemd/systemd、/usr/bin/bash、/tmp 1777
│   ├── /usr/bin/{gcc,cc,g++,gdb,gdbserver,vim,vi,killall,fuser,pstree}
│   ├── cc1/cc1plus、/usr/include/stdio.h、libc.a、libstdc++.a、libgcc_eh.a
│   └── /etc/{fstab,machine-id}、/usr/lib/udev/hwdb.bin
├── QEMU -kernel 镜像冒烟（x86 分支）：
│   ├── BOOT_CMD='echo CHAPTER10_IMAGE_BOOT_OK;
│   │   /usr/bin/systemctl --version | head -1; poweroff -f'
│   ├── qemu-system-x86_64 -nographic -monitor none -machine pc -m 512M -smp 1 -no-reboot
│   │   -kernel $LFS/boot/bzImage-7.1.8
│   │   -drive if=none,id=vd0,file=lfs-x86_64.img,format=raw,snapshot=on
│   │   -device virtio-blk-pci,drive=vd0
│   │   -append 'loglevel=7 console=ttyS0 panic=-1 root=/dev/vda rw
│   │             init=/usr/bin/bash -- -c "..."'
│   └── 断言 EXT4-fs mounted、CHAPTER10_IMAGE_BOOT_OK、qemu exit=0
└── 发布软链：images/targets/x86_64/lfs-x86_64.img
```

## 5. UEFI+GRUB 根盘：chapter11-diskboot-uefi.sh（x86_64 分支）

```text
scripts/lfs/stages/chapter11-diskboot.sh
├── TARGET_HAS_LINX_OVERLAY=0
└── exec scripts/lfs/stages/chapter11-diskboot-uefi.sh
    ├── 前置：
    │   ├── require chapter10-kernel.done、chapter10-image.done
    │   ├── ROOTFS_IMG=$LFS_BUILD/chapter10-image/lfs-x86_64.img
    │   ├── require_exec $QEMU_SYSTEM（qemu-system-x86_64）
    │   └── host tools：mke2fs/debugfs/e2fsck/mkfs.vfat/mmd/mcopy/
    │       sfdisk/python3/sha256sum/dd/truncate/cp/file
    ├── x86_64 case 配置：
    │   ├── GRUB_FORMAT=x86_64-efi
    │   ├── EFI_NAME=BOOTX64.EFI
    │   ├── KERNEL_SRC=$LFS/boot/bzImage-7.1.8
    │   ├── KERNEL_NAME=bzImage-7.1.8
    │   ├── KERNEL_CMDLINE="root=/dev/vda2 rw console=ttyS0 earlycon loglevel=2 panic=-1 init=/sbin/init"
    │   ├── QEMU_MACHINE_ARGS=(-machine q35)
    │   ├── FW_CODE_FD=edk2-x86_64-code.fd
    │   ├── FW_VARS_FD=edk2-i386-vars.fd
    │   ├── FW_MARKERS=("BdsDxe" "GRUB_START")
    │   └── BOOT_SCHEME="UEFI+GRUB (EDK2 OVMF x86_64 pflash + GRUB standalone x86_64-efi; ESP p1 + ext4 root p2)"
    ├── 纯源码 GRUB 2.14 工具构建（scripts/build-grub-efi.sh --target x86_64）：
    │   ├── 解包官方源码 vendor/lfs13.1sd/grub-2.14.tar.xz
    │   ├── GRUB_PREFIX=build/targets/x86_64/host/grub-efi
    │   ├── GRUB_MKSTANDALONE=$GRUB_PREFIX/bin/grub-mkstandalone
    │   └── GRUB_MODDIR=$GRUB_PREFIX/lib/grub/x86_64-efi
    ├── 固件准备：
    │   ├── cp vendor/firmware/edk2-x86_64-code.fd -> fw-code.fd
    │   ├── cp vendor/firmware/edk2-i386-vars.fd -> fw-vars.tmpl
    │   ├── VARS_SIZE=540672
    │   └── truncate -s $VARS_SIZE fw-vars.fd（清零 vars，避免默认 BootOrder）
    ├── rootfs 副本：
    │   ├── cp --sparse=always lfs-x86_64.img -> rootfs-disk.img
    │   ├── 写临时 fstab：
    │   │   /dev/vda2 / ext4 defaults 0 0
    │   │   proc /proc proc defaults 0 0
    │   │   sysfs /sys sysfs defaults 0 0
    │   │   devpts /dev/pts devpts gid=5,mode=620 0 0
    │   │   tmpfs /tmp tmpfs defaults 0 0
    │   │   tmpfs /run tmpfs mode=0755 0 0
    │   ├── debugfs -w -R "rm /etc/fstab"；write fstab；设置 mode/uid/gid
    │   ├── debugfs -w -R "write $KERNEL_SRC /boot/bzImage-7.1.8"
    │   ├── e2fsck -fn rootfs-disk.img
    │   └── 校验 fstab 与 /boot/bzImage-7.1.8 大小
    ├── 生成内嵌 grub.cfg：
    │   ├── set timeout=0
    │   ├── set default=0
    │   ├── echo GRUB_START
    │   ├── search --no-floppy --file --set=root /boot/bzImage-7.1.8
    │   ├── echo GRUB_ROOT=$root
    │   ├── linux /boot/bzImage-7.1.8 root=/dev/vda2 rw console=ttyS0 earlycon loglevel=2 panic=-1 init=/sbin/init
    │   ├── echo GRUB_LINUX_OK
    │   └── boot
    ├── 生成 GRUB standalone EFI：
    │   ├── GRUB_MODULES="part_gpt part_msdos fat ext2 normal linux boot
    │   │   search search_fs_file search_fs_uuid search_label echo serial terminal
    │   │   test configfile"
    │   ├── grub-mkstandalone -O x86_64-efi -d build/targets/x86_64/host/grub-efi/lib/grub/x86_64-efi
    │   │   --modules="$GRUB_MODULES" --locales="" --fonts="" --themes=""
    │   │   -o BOOTX64.EFI "boot/grub/grub.cfg=$GRUB_CFG"
    │   └── file BOOTX64.EFI -> 校验 PE32+ EFI 应用
    ├── 生成 64 MiB FAT32 ESP：
    │   ├── truncate -s 64M esp.img
    │   ├── mkfs.vfat -F 32 -n LFSESP esp.img
    │   ├── mmd -i esp.img ::/EFI ::/EFI/BOOT
    │   └── mcopy -i esp.img BOOTX64.EFI ::/EFI/BOOT/BOOTX64.EFI
    ├── 构建 GPT 根盘：
    │   ├── p1：start LBA 2048，size 131072 sectors（64 MiB）
    │   │   type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B，name="EFI System"
    │   ├── p2：start LBA 133120，size 8388608 sectors（4 GiB）
    │   │   type=0FC63DAF-8483-4772-8E79-3D69D8477DE4，name="LFS root"
    │   ├── sfdisk 写 GPT（固定 label-id/UUID）
    │   ├── dd esp.img -> p1（seek=1MiB）
    │   ├── dd rootfs-disk.img -> p2（seek=133120*512）
    │   └── python 校验：
    │       ├── protective MBR（mbr[446+4]==0xee）
    │       ├── GPT header "EFI PART" @512
    │       ├── p1 FAT32 签名 @esp_start*512+82
    │       └── p2 ext4 magic 0xef53 @root_start*512+1024+56
    ├── L4 QEMU 启动（无 -kernel/-append）：
    │   ├── qemu_test_lock（flock $TMP_ROOT/qemu-system-test.lock）
    │   ├── timeout 300 qemu-system-x86_64 -machine q35 -m 512M -smp 1 -no-reboot
    │   │   -display none -serial stdio -monitor none
    │   │   -drive if=pflash,format=raw,readonly=on,file=fw-code.fd
    │   │   -drive if=pflash,format=raw,file=fw-vars.fd
    │   │   -drive if=none,id=vd0,file=lfs-x86_64-disk.img,format=raw,snapshot=on
    │   │   -device virtio-blk-pci,drive=vd0
    │   │   -netdev user,id=n0 -device virtio-net-pci,netdev=n0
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
    │   ├── logs/targets/x86_64/lfs/chapter11-diskboot-firmware.log
    │   ├── logs/targets/x86_64/lfs/chapter11-diskboot-boot.log
    │   └── logs/targets/x86_64/lfs/chapter11-diskboot-boot.clean.log
    ├── 写 build/targets/x86_64/L4.done
    ├── touch build/targets/x86_64/lfs-stamps/chapter11-diskboot.done
    └── 发布软链：images/targets/x86_64/lfs-x86_64-disk.img
```

## 6. 启动全流程：从 QEMU q35 到登录

```text
QEMU (LFS-x86_64) 进程
└── qemu-system-x86_64 -machine q35 -m 512M -smp 1 -no-reboot
    ├── -drive if=pflash,format=raw,readonly=on,file=fw-code.fd
    │   └── EDK2 OVMF x86_64 code（UEFI 固件）
    ├── -drive if=pflash,format=raw,file=fw-vars.fd
    │   └── 清零 OVMF vars（540672 bytes）
    ├── -drive if=none,id=vd0,file=lfs-x86_64-disk.img,format=raw,snapshot=on
    │   └── -device virtio-blk-pci,drive=vd0
    │       └── QEMU virtio-blk-pci 块设备（PCIe root，BdsDxe 识别为 UEFI Misc Device）
    └── -serial stdio（L4 验证）/ -display gtk -serial chardev:serhub（窗口模式）
        │
        ▼
阶段 A：OVMF UEFI 固件
├── QEMU 从 pflash 加载 OVMF code + vars
├── BdsDxe 枚举 PCIe 设备
│   ├── 日志：BdsDxe: loading Boot0001 "UEFI Misc Device" from PciRoot(0x0)/Pci(0x2,0x0)
│   └── 日志：BdsDxe: starting Boot0001 "UEFI Misc Device" ...
├── UEFI 读取 GPT 磁盘
│   ├── p1：FAT32 ESP（LBA 2048，64 MiB）
│   ├── p2：ext4 root（LBA 133120，4 GiB）
│   └── 识别 ESP 的 EFI 启动文件：
│       └── /EFI/BOOT/BOOTX64.EFI（GRUB standalone x86_64-efi）
└── 执行 BOOTX64.EFI（PE32+ EFI application）
    │
    ▼
阶段 B：GRUB standalone x86_64-efi
├── 内嵌 grub.cfg：
│   ├── set timeout=0 / set default=0
│   ├── echo GRUB_START
│   ├── search --no-floppy --file --set=root /boot/bzImage-7.1.8
│   │   └── 定位到 GPT p2（日志 GRUB_ROOT=hd0,gpt2）
│   ├── linux /boot/bzImage-7.1.8 root=/dev/vda2 rw console=ttyS0 earlycon
│   │   loglevel=2 panic=-1 init=/sbin/init
│   │   └── 从 ext4 p2 读取 bzImage；准备 boot_params/cmdline
│   ├── echo GRUB_LINUX_OK
│   └── boot
└── 加载并跳转 Linux x86 bzImage
    │
    ▼
阶段 C：Linux 7.1.8 bzImage 解压与启动
├── bzImage 头部/入口：
│   ├── arch/x86/boot/header.S（PE/EFI stub 头，CONFIG_EFI_STUB=y、EFI_MIXED=y）
│   ├── arch/x86/boot/compressed/head_64.S: startup_64
│   └── arch/x86/boot/compressed/misc.c: extract_kernel()
│       └── 解压 vmlinux，跳转解压后内核入口
├── 内核早期启动：
│   ├── arch/x86/kernel/head_64.S: startup_64
│   ├── 建立早期页表/切换到 64 位内核虚拟地址
│   └── 进入 start_kernel（init/main.c:972）
│       ├── setup_arch(&command_line)（arch/x86/kernel/setup.c）
│       │   ├── 解析 boot_params / cmdline：
│       │   │   "BOOT_IMAGE=/boot/bzImage-7.1.8 root=/dev/vda2 rw
│       │   │    console=ttyS0 earlycon loglevel=2 panic=-1 init=/sbin/init"
│       │   ├── 解析 ACPI/EFI memory map、IOMMU、PCI
│       │   └── 初始化内存/中断/定时器
│       ├── mm_init / sched_init / rest_init
│       └── kernel_init（init/main.c:1539）
│           └── run_init_process("/sbin/init") -> /usr/lib/systemd/systemd
│
▼
阶段 D：systemd（PID 1）
├── 挂载根分区 /dev/vda2（ext4，virtio-blk-pci）
├── 加载 systemd 单元（来自 rootfs-fix 配置）
│   ├── systemd-networkd（10-eth0.network / 10-lo.network）
│   ├── systemd-resolved（stub 127.0.0.53）
│   ├── systemd-logind / D-Bus
│   └── serial-getty@ttyS0.service
│       └── /usr/sbin/agetty --noreset --noclear ... -> /bin/login
├── 串口控制台 ttyS0：
│   ├── 输出：x86_64 LFS 13.1-systemd (x86_64)
│   ├── 输出：Kernel 7.1.8 on an x86_64 (ttyS0)
│   └── 输出：x86-64 login:
└── 登录：
    └── root / linx -> -bash-5.3#
        ├── CMDLINE=BOOT_IMAGE=/boot/bzImage-7.1.8 root=/dev/vda2 rw ...
        ├── ROOT_SRC=/dev/vda2
        ├── ROOT_FSTYPE=ext4
        ├── SYSTEM_STATE=running
        ├── VDA2_PART=1
        └── DISKBOOT_CHECK_DONE
```

## 7. 磁盘与根盘布局、L4 证据

```text
build/targets/x86_64/lfs-build/chapter11-diskboot/lfs-x86_64-disk.img
├── GPT：
│   ├── protective MBR
│   ├── p1 EFI System（FAT32 ESP，LBA 2048，131072 sectors = 64 MiB）
│   │   └── /EFI/BOOT/BOOTX64.EFI（GRUB standalone x86_64-efi）
│   └── p2 LFS root（ext4，LBA 133120，8388608 sectors = 4 GiB）
│       ├── /etc/fstab -> /dev/vda2 / ext4 defaults 0 0
│       ├── /boot/bzImage-7.1.8
│       ├── /sbin/init -> /usr/lib/systemd/systemd
│       ├── /etc/systemd/system/serial-getty@ttyS0.service.d/login.conf
│       ├── /etc/systemd/network/10-eth0.network、10-lo.network
│       └── 目标 gcc/g++、gdb/gdbserver、vim、psmisc、网络工具
└── 分区几何与验证：
    ├── python 校验 MBR/GPT/FAT32/ext4 magic
    ├── e2fsck -fn rootfs-disk.img
    └── 启动日志检查 BdsDxe / GRUB_START / GRUB_ROOT=hd0,gpt2 /
        GRUB_LINUX_OK / CMDLINE / ROOT_SRC / ROOT_FSTYPE / SYSTEM_STATE /
        VDA2_PART / DISKBOOT_CHECK_DONE / 无 Oops/panic / qemu exit=0
```

当前 `build/targets/x86_64/L4.done` 记录：

```text
target: x86_64
level: L4 (independent UEFI+GRUB disk boot)
boot_scheme: UEFI+GRUB (EDK2 OVMF x86_64 pflash + GRUB standalone x86_64-efi; ESP p1 + ext4 root p2)
disk_image_sha256:      92cf75fa2d9245608c4fe0b61c5472a42f71090116da4825d76fe950916b7b68
rootfs_image_sha256:    6a43f81480420fce60a7157ecd805ba741f5c2a3a6866e0ccf5748948a1cf310
disk_rootfs_copy_sha256: ad651d9c33c3f71f27dae24c072c393d19d76ded7ad5530797609a050c1267d5
kernel:                 $LFS/boot/bzImage-7.1.8
kernel_sha256:          6c98d5430b4409f04d395f0a5fca5338da8db72f53bc4c9fe50e2a507b2121d1
grub:                   GRUB 2.14（纯源码构建） (x86_64-efi)
grub_efi:               BOOTX64.EFI
grub_efi_sha256:        b451f36942e35e69a6e4c76cfa2a7a599cc45af5210b4e60b780fb754a97e45e
firmware_code:          edk2-x86_64-code.fd
firmware_code_sha256:   33090cc07675baa5190d9f1e84bf5176b33bcbfa9bacac522961150cdb6dbb2a
firmware_vars:          zeroed 540672 bytes (template edk2-i386-vars.fd)
partitions:             p1=FAT32 ESP LBA=2048 sectors=131072 ; p2=ext4 root LBA=133120 sectors=8388608
cmdline:                root=/dev/vda2 rw console=ttyS0 earlycon loglevel=2 panic=-1 init=/sbin/init
result: PASS
```

## 8. GTK 图形窗口交互启动参考命令与串口路径

```text
GTK 窗口模式交互启动参考（与 L4 无头验证同底座，附加 GTK 串口 VC 与 hub）
└── qemu-system-x86_64
    ├── -name "LFS-x86_64"
    ├── -machine q35
    ├── -vga none                              # 仅显示 serial VC，避免 VGA 抢占窗口
    ├── -m 512M -smp 1 -no-reboot
    ├── -drive if=pflash,format=raw,readonly=on,file=vendor/firmware/edk2-x86_64-code.fd
    ├── -drive if=pflash,format=raw,file=$TMP_ROOT/x86_64-efivars.fd
    ├── -drive if=none,id=vd0,file=images/targets/x86_64/lfs-x86_64-disk.img,format=raw,snapshot=on
    ├── -device virtio-blk-pci,drive=vd0
    ├── -netdev user,id=n0 -device virtio-net-pci,netdev=n0
    ├── -display gtk                           # GTK 窗口
    ├── -parallel none
    ├── -chardev vc,id=vcs0,cols=100,rows=40,logfile=$TMP_ROOT/x86_64-serial.log
    ├── -chardev socket,id=cons0,path=$TMP_ROOT/x86_64-console.sock,server=on,wait=off
    ├── -chardev hub,id=serhub,chardevs.0=vcs0,chardevs.1=cons0
    ├── -serial chardev:serhub
    └── -monitor unix=$TMP_ROOT/x86_64-monitor.sock,server=on,wait=off

窗口内看到的串口链：
  OVMF BdsDxe / GRUB_START / GRUB_ROOT=hd0,gpt2 / GRUB_LINUX_OK
  -> Linux 7.1.8 x86_64
  -> systemd -> serial-getty@ttyS0
  -> x86-64 login: root / linx
  -> -bash-5.3#（SHELL_READY_x86_64）

标准 L4 启动证据日志：
  logs/targets/x86_64/lfs/chapter11-diskboot-*.log
```

## 9. 相关测试与证据脚本

```text
x86_64 全量测试/CI：
├── make lfs TARGET=x86_64（31 阶段）
├── make ci-quick TARGETS="x86_64 ..." / make ci-matrix
│   ├── scripts/lfs/target-ch05-smoke.sh x86_64（L0 证据）
│   ├── tests/test-systemd-boot.sh（x86 分支）
│   │   ├── qemu-system-x86_64 -machine pc -kernel $LFS/boot/bzImage-7.1.8
│   │   │   -drive lfs-x86_64.img,format=raw,snapshot=on
│   │   │   -device virtio-blk-pci,drive=vd0
│   │   │   -device virtio-net-pci,netdev=n0
│   │   │   -append 'loglevel=2 console=ttyS0 panic=-1 root=/dev/vda rw init=/sbin/init'
│   │   └── 20 项检查（login/systemd/logind/resolved/networkd/gcc/vim/psmisc）
│   └── tests/test-gdbserver.sh -> tests/test-gdbserver-mainstream.sh（x86 -machine pc）
├── scripts/verify-evidence.py --targets x86_64
│   ├── build/targets/x86_64/L4.done（result: PASS）
│   ├── 磁盘/内核/rootfs/rootfs-disk.img SHA256
│   ├── images/targets/x86_64/lfs-x86_64-disk.img 软链
│   ├── 31 个 lfs-stamps/*.done
│   ├── logs/targets/x86_64/lfs/chapter11-diskboot-*.log
│   └── logs/targets/x86_64/tests/{test-systemd-boot,test-gdbserver}.log
└── scripts/conformance-matrix.sh
    └── x86_64 判定 L4：ch5 smoke + ch6/ch7/ch8/ch10/ch11 stamps + 启动/调试证据
```

## 10. 关键源码/脚本位置索引

```text
scripts/lfs/stages/chapter11-diskboot.sh
  └── TARGET_HAS_LINX_OVERLAY=0 -> exec chapter11-diskboot-uefi.sh
scripts/lfs/stages/chapter11-diskboot-uefi.sh
  ├── x86_64 case（GRUB_FORMAT/EFI_NAME/KERNEL_CMD/FW_MARKERS）
  ├── 纯源码 GRUB 构建 + grub-mkstandalone + 内嵌 grub.cfg
  ├── 固件 pflash code/vars 准备
  ├── rootfs 副本 fstab + /boot/bzImage-7.1.8 注入
  ├── FAT32 ESP 与 GPT 磁盘构建 + python 校验
  └── qemu-system-x86_64 -machine q35 启动 + 串口登录/断言 + L4.done
scripts/lfs/stages/chapter10-kernel.sh
  └── x86_64_defconfig + SERIAL_8250/ACPI/EFI/EFI_STUB + bzImage + initramfs 冒烟
scripts/lfs/stages/chapter10-image.sh
  └── rootfs-stage.sh + mke2fs ext4 + QEMU -kernel 冒烟
scripts/lfs/rootfs-fix.sh
  └── systemd-networkd/resolved/serial-getty@ttyS0/login root/linx
src/targets/x86_64/linux-7.1.8/
  ├── arch/x86/boot/header.S
  ├── arch/x86/boot/compressed/head_64.S
  ├── arch/x86/boot/compressed/misc.c
  ├── arch/x86/kernel/head_64.S
  ├── arch/x86/kernel/setup.c
  └── init/main.c
build/targets/x86_64/L4.done
logs/targets/x86_64/lfs/chapter11-diskboot-{firmware,boot,boot.clean}.log
```
