<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# LFS 阶段脚本约定

每个阶段对应 `config/targets/<t>/lfs-stages.tsv` 的一行，脚本路径为
`scripts/lfs/stages/<stage>.sh`。

## 契约

1. `#!/usr/bin/env bash` + `set -euo pipefail`。
2. 从 `scripts/lfs/00-env.sh` 获取环境（`LFS`、`LFS_TGT`、`LFS_SOURCES`、`LFS_SRC`、`LFS_BUILD`、`LFS_TOOLS`、`LFS_STAMPS`）。
3. **幂等**：已安装/已打补丁时打印 skip 并返回 0。
4. 日志写入 stdout/stderr；调度器重定向到 `$LOGS_ROOT/targets/<t>/lfs/<stage>.log`。
5. 失败返回非零；调度器记录 `fail` 并停止。
6. 产物写入 `$LFS`、`$LFS_BUILD`、`$LFS_STAMPS`；不要写只读资产。
7. 阶段脚本不得修改 `vendor/lfs13.1sd/` 和 `vendor/`（只读外部依赖根）。

## 第一阶段要写的脚本

- `chapter05-binutils-pass1.sh`
- `chapter05-gcc-pass1.sh`
- `chapter05-linux-headers.sh`
- `chapter05-glibc.sh`
- `chapter05-libstdcxx.sh`
- `chapter06-*.sh`
- `chapter07-chroot.sh`
- `chapter08-system.sh`
- `chapter10-kernel.sh`
- `chapter10-image.sh`
- `chapter11-diskboot.sh` / `chapter11-diskboot-uefi.sh`

## 当前状态

- 五目标（x86_64 / aarch64 / riscv64 / loongarch64 / linx64）均 31/31 阶段 done：
  ch5（5/5）、ch6（21/21）、`chapter07-chroot`、`chapter08-system`、
  `chapter10-kernel`、`chapter10-image`、`chapter11-diskboot`。
- `chapter11-diskboot.sh`：linx64 使用 QEMU virt 内置 MBR 磁盘引导 ROM（p1 ELF 内核 + p2 ext4 根）；
  非 linx64 自动分派到 `chapter11-diskboot-uefi.sh`：主流架构 GPT p1 FAT32 ESP + GRUB standalone +
  p2 ext4 根，x86_64/aarch64/loongarch64 为 EDK2 UEFI+GRUB，riscv64 为 OpenSBI+UEFI+GRUB；
  证据写入 `build/targets/<t>/L4.done` 与 `logs/targets/<t>/lfs/chapter11-diskboot-*.log`。
- `chapter07-chroot.sh`：准备 chroot skeleton（`/bin -> usr/bin`、最小 `/etc`、
  清理遗留 `specs`），并在私有 user/mount/pid namespace 注册 binfmt_misc
  （静态用户态 QEMU），验证 chroot 内 bash、`gcc --sysroot=/` 动态 hello、ldd。
- `chapter08-system.sh`：systemd 依赖链（zlib/libcap/expat/pcre2/libxcrypt/
  util-linux/kmod/openssl/systemd/dbus）+ attr/acl/procps-ng/psmisc（`killall`/`fuser`/
  `pstree`/`pstree.x11`）+ vim 9.2.1025（huge/multibyte，`/usr/bin/vim`、`xxd`、`vi -> vim` 软链，
  `--with-tlib=tinfo`），以及
  shadow 4.20.2（无 PAM，`/usr/bin/login`+`/etc/shadow`，sha512-crypt）、
  iproute2 7.1.0（`ip`/`ss`/`tc`/`bridge`）、inetutils 2.8（`ping`/`ping6`/
  `ifconfig`/`telnet`/`traceroute`/`whois`/`logger`，`ping*`/`traceroute` setuid）；
  OpenSSL 同时构建静态与共享库（`libcrypto.so.4`/`libssl.so.4`，systemd-resolved
  运行时 dlopen 需要）；
  逐包 stamp 可续跑；先构建 systemd 再构建启用 `-Dsystemd=enabled` 的 dbus（安装
  `dbus.socket`/`dbus.service`），systemd `--version`/`systemctl --version` 在 qemu-user 下烟测。
  写入 gcc specs：交叉工具链与目标工具链的 `*link` 均补 `--eh-frame-hdr`
  （静态/动态 PIE 的 `PT_GNU_EH_FRAME` 供 C++ 异常 `_dl_find_object` 查找 FDE），
  目标 gcc 另补 `*libgcc` `-lgcc_eh`、`*self_spec` 默认 `--sysroot=/`；
  `*startfile`/`*endfile` 为 `-static-pie` 选 `rcrt1.o`/`crtbeginS.o`/`crtendS.o`。
  chapter05 libstdc++ 以 `-fPIC` 编译静态 `libstdc++.a`，避免 static-pie
  链接时 typeinfo/vtable 只读重定位无法在自举前应用。
- `chapter10-image.sh`：调用 `scripts/lfs/rootfs-stage.sh`（裁剪交叉工具链/文档、保留目标
  gcc/g++ 开发环境并 strip-debug、安装目标系统原生 `gdb` 与 `gdbserver`、rootfs-fix（含 `/usr/bin/cc`、serial-getty 真实登录
  root/linx、`/etc/shadow`/`securetty`/`nsswitch.conf`/`resolv.conf`/`protocols`/`services`、
  systemd-networkd `10-eth0.network` 10.0.2.15/24 + `10-lo.network` 127.0.0.1/8、
  systemd-resolved stub 解析器 127.0.0.53 与 `resolved.conf.d/linx.conf`）、hwdb、PTO note 184B 规范化）→
  `fakeroot-tcp -- mke2fs -t ext4 -d <stage_dir>` 4096M 镜像 `images/targets/<t>/lfs-<t>.img`（uid/gid 0；预算 1536M）→
  `e2fsck -fn` + `debugfs` 断言（含 gcc/g++/cc、cc1/cc1plus、头文件、静态库、`/usr/bin/gdb`、`/usr/bin/gdbserver`、`/usr/bin/vim`、`/usr/bin/vi` 软链、`/usr/bin/{killall,fuser,pstree}`）+ 镜像内
  note `--check` → QEMU `-kernel` bash-init 冒烟（`CHAPTER10_IMAGE_BOOT_OK`、`TARGET_GDB_OK`、`reboot: Power down`，exit=0）。
- `tests/test-systemd-boot.sh`（`make systemd-boot-test`）：QEMU 启动 systemd 镜像，
  验证无 Oops、Login Prompts、Serial Getty、D-Bus active、`systemd-resolved` active /
  stub resolv.conf / DNS 10.0.2.3 / resolvectl+glibc DNS 解析、`systemd-logind` active
  (running)+seat0、`is-system-running=running`、serial-getty 经 `/bin/login` 以 root/linx
  登录进入 bash 并执行命令、guest 内原生 `vim --clean -es` 编辑/`vi` 软链、psmisc
  `killall`/`fuser`/`pstree` 功能，以及 guest 内原生 `gcc -O2 -static-pie` 编译运行（20/20）。
- `tests/test-static-pie.sh`（`make static-pie-test`）：交叉工具链 `-static-pie`（C hello、
  无 `PT_INTERP` 静态 `ET_DYN` 结构断言与 C++ STL + 异常展开，5/5 PASS；依赖 glibc `0004` 的 `rcrt1.o`、
  `PT_GNU_EH_FRAME` 与 PIC `libstdc++.a`）。
- `tests/test-tls.sh`（`make tls-test`）：host cc1 编译 + LFS 工具链链接，验证 static/dynamic/PIE/static-PIE
  的 `.tdata`/`.tbss` 初值、跨 TU initial-exec 与 pthread 线程隔离（11/11 PASS）。
- `tests/test-reboot-loop.sh`（`make reboot-loop-test`）：多次冷启动镜像（默认 2 次）
  到 login prompt，检查无 Oops/LINX_DIE/panic。
- `tests/test-stability.sh`（`make stability-test`）：冷启动循环 + guest CPU/IO 压力启动；
  记录 QEMU linx virt 仅支持 `-smp 1`/`-smp 4`（`-smp 2` 被拒绝）且内核 `CONFIG_SMP=n` 的边界。
- `tests/test-kernel-selftests.sh`（`make kernel-selftests-test`）：在 guest 内核上运行
  `tools/testing/selftests/{size/get_size,exec/execveat}` 子集（TAP，get_size + 54 项 execveat）。
- `scripts/archive-logs.sh`（`make archive-logs`）：压缩 >2 MiB 的历史构建/QEMU 证据日志，
  控制 `/logs` 体积。
- `scripts/ci.sh`（`make ci` / `make ci-quick`）：串联策略校验、用户态回归、静态 PIE、
  PTO note、chroot、可选 release 分卷校验、systemd boot 与可选 reboot loop。
