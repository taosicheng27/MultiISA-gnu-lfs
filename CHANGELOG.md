<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 更新日志（Changelog）

本项目遵循 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/) 规范，版本号遵循 [Semantic Versioning](https://semver.org/lang/zh-CN/)。

## [V1.2.0] - 2026-12-29

### Added

- **LFS 13.1-systemd 有效软件包 100% 全闭环（`73/87` 已安装，`blocked=0`，`missing=0`）**：
  - 新增 [`patches/targets/linx64/libffi/0001-linx-port.patch`](patches/targets/linx64/libffi/0001-linx-port.patch)（`MIT`），按 `linx64` 块结构 psABI 实现 `ffi_call_asm`、`ffi_closure_asm`、结构体隐式引用传参、自然对齐变参栈与 48 字节运行时闭包 trampoline，打通五架构 `libffi 3.8.0` 与 Python 3.14 `_ctypes`（`CDLL` + `CFUNCTYPE` 回调）；
  - 新增 [`scripts/lfs/chapter08-perl-python.sh`](scripts/lfs/chapter08-perl-python.sh) 与 [`patches/common/perl/0001-cross-configure-run-try.patch`](patches/common/perl/0001-cross-configure-run-try.patch)，在宿主机侧按需构建共享 `Perl 5.44.0` / `Python 3.14.7` 引导解释器，进而完成五架构目标端交叉构建 `Perl 5.44.0`、`Python 3.14.7`、`autoconf 2.73`、`automake 1.18.1`、`libtool 2.6.2` 及 7 个官方 Python 打包栈模块（`flit_core`、`packaging`、`wheel`、`jinja2`、`setuptools`、`markupsafe`、`meson`）；
  - 在 [`scripts/lfs/chapter08-extra-packages.sh`](scripts/lfs/chapter08-extra-packages.sh) 中增补 `elfutils 0.195`、`gettext 1.0`、`libpipeline 1.5.8`、`ninja 1.13.2`；五架构 `make lfs-completeness` 全部达成 **73/87（总体 83.9%，有效覆盖率 100.0%，73/73）**，客户机生态验收 `make lfs-ecosystem-test` 扩展至 **50/50 PASS**。
- **五指令集声明式 ISA 配置管理与 L0–L4 覆盖度审计子系统（`config/isa/`）**：
  - 新增五架构模块化 TOML/TSV 配置树 `config/isa/{core,x86_64,aarch64,riscv64,loongarch64,linx64}/`（含 `isa-config-table.tsv`、`isa-instruction-list.tsv`、`isa-eval-checklist.tsv` 及 `abi/toolchain/kernel/boot/qemu/rootfs/patches.toml`）与目标索引 `config/targets/<t>/isa.toml`；
  - 新增 [`scripts/isa_config.py`](scripts/isa_config.py)（`make isa-config-check`，纳入 `make static-check` 离线门禁）与 [`scripts/isa_coverage.py`](scripts/isa_coverage.py)（`make isa-coverage`，五目标 L0–L4 评估项覆盖率均达 **100%**）。
- **QEMU 路径一致性门禁与有界冷启动重试治理**：
  - 新增 [`scripts/check-qemu-paths.sh`](scripts/check-qemu-paths.sh)（`make qemu-paths-check`）、[`scripts/qemu-boot-retry.sh`](scripts/qemu-boot-retry.sh) 与 [`tests/test-qemu-paths.sh`](tests/test-qemu-paths.sh)（`make qemu-paths-test` **4/4 PASS**），统一规范五目标动态/静态 QEMU 路径契约并提供带 Oops/panic 致命检测的有界冷启动重试。

### Changed

- **五架构模拟器统一升级至官方纯源码包 `qemu-11.2.0.tar.xz` 与纯源码 `OpenSBI v1.8.1`**：
  - 从 `config/upstream-repos.tsv` 移除外部 `LinxISA/qemu.git`、`keycodemapdb` 与 `linx-isa` Git 仓库（锁定仓库由 8 个精简至 **6 个**），将官方 `qemu-11.2.0.tar.xz` 与 14 个新增 LFS 生态源码包纳入 [`config/external-sources.tsv`](config/external-sources.tsv)（SHA-256 锁定纯源码包由 61 个扩充至 **76 个**，继续严格保持 100% 零预编译二进制）；
  - 将原 `linx64` QEMU 补丁集迁移升级为 [`patches/bootstrap/qemu-11.2.0/0001..0008-*.patch`](patches/bootstrap/qemu-11.2.0/)（新增 `0007-linx-clz-field-width.patch` 修复窄位宽 `CLZ` 指令计数偏移，新增 `0008-linx-irq-ipending-atomic.patch` 使用 `qatomic_*` 修复 `LINX_SSR_IPENDING` 并发竞态），新增 [`scripts/build-qemu-unified.sh`](scripts/build-qemu-unified.sh)（`make qemu-unified`）一次编译五架构 10 个动态模拟器至 `build/host/qemu-11.2.0/` 并同步至 `vendor/qemu/bin/`，静态用户态模拟器统一为五目标对称路径 `build/targets/<t>/host/qemu-static/qemu-<arch>`；
  - `riscv64` M-mode 引导固件升级至纯源码构建的 **OpenSBI `v1.8.1`**（Commit `74434f255873d74e56cc50aa762d1caf24c099f8`）；`linx64` 内核新增 [`patches/targets/linx64/kernel-7.1.8/0005-linx-kconfig-debug.patch`](patches/targets/linx64/kernel-7.1.8/0005-linx-kconfig-debug.patch)（全仓标准补丁总数 **37 个**）。
- **多架构工具链与 `chroot` 细节加固**：
  - `chapter06-gcc-pass2.sh` 将 glibc 启动对象（`crt1.o`/`Scrt1.o`/`rcrt1.o` 等）同步至目标原生 GCC 搜索目录，修复 `riscv64` (`lib64/lp64d`) 与 `loongarch64` (`lib64`) 客户机原生 `-static-pie` 链接；
  - `chapter06-ncurses.sh` 与 `rootfs-fix.sh` 清理 `.pc` 文件中的 `-pie` 标志污染；`tests/test-chroot-dynamic.sh` 补齐 `libzstd.so.1` 以支持 `chroot` 内原生 GDB 18.1 运行（**9/9 PASS**）；移除已退役的历史过渡脚本 `scripts/kernel-intc-off.sh`。

[V1.2.0]: https://github.com/taosicheng27/MultiISA-gnu-lfs/releases/tag/V1.2.0

## [V1.1.0] - 2026-12-26

### Added

- **15 篇源码级体系结构与设计哲学专题文档（`docs/`）**：
  - 迁入并完成单仓路径与 `BSD-3-Clause` REUSE 合规标准化的 **5 篇五架构 L4 磁盘引导全链路源码剖析**（`qemu-linx64-mbr-disk-boot.md`、`qemu-x86_64-ovmf-grub-boot.md`、`qemu-aarch64-aavmf-grub-boot.md`、`qemu-riscv64-opensbi-uefi-grub-boot.md`、`qemu-loongarch64-edk2-grub-efistub-boot.md`）；
  - 新增 **5 篇五架构 QEMU 场景设备可编程数据结构详解**（`qemu-{linx64,x86_64,aarch64,riscv64,loongarch64}-device-programmable-structures.md`）；
  - 新增 **5 篇指令集、GNU 工具链与模拟器架构设计哲学对比文档**（`qemu-architecture.md`、`five-isa-design-philosophy.md`、`gnu-toolchain-design-philosophy.md`、`qemu-bochs-gem5-design-philosophy.md`、`qemu-bochs-gem5-oop-architecture.md`）。
- **LFS 13.1-systemd 官方内核统一纳入完整度矩阵**：`linx64` 迁入官方 `linux-7.1.8.tar.xz` 后，`config/lfs13.1-systemd-packages.tsv` 中 `linux 7.1.8` 升级为 `installed`，LFS 官方包总安装数达 **56/87（64.4%）**，有效覆盖率提升至 **76.7%（56/73）**。

### Changed

- **五指令集与双模式引导 100% 统一至官方 `linux-7.1.8.tar.xz`**：
  - 从 `config/upstream-repos.tsv` 中彻底移除唯一的 `6.18.8` 分支外部内核 Git 仓库（`LinxISA/linux.git`，锁定仓库数由 9 个精简至 **8 个**）；引导阶段 UAPI 头文件、轻量级基线 `vmlinux`、`initramfs`、主流四架构 `vdso.S` 头文件及五目标 LFS 第 5/10 章全部统一从 `vendor/lfs13.1sd/linux-7.1.8.tar.xz` 构建；
  - 将原 `linx64` 20 个 `6.18.8` 内核补丁模块化收敛重构为 4 个路径中性标准 `git format-patch`（`patches/targets/linx64/kernel-7.1.8/0001..0004-*.patch`，全仓补丁总数由 52 收敛至 **36**），并基于 `7.1.8-linx` 重新生成 `config/kernel/config-linx-fixed`；
  - 按 `linux-7.1.8-linx` UAPI 头文件增量重建 `linx64` `chapter05-{linux-headers,glibc,libstdcxx}`、`chapter06-{glibc-shared,gcc-pass2}`、`chapter10-{kernel,image}` 与 `chapter11-diskboot`，完成全栈回归与 5×L4 证据链复验。

[V1.1.0]: https://github.com/taosicheng27/MultiISA-gnu-lfs/releases/tag/V1.1.0

## [V1.0.0] - 2026-12-25

### Added

- **五指令集统一目录治理与 L0–L4 独立磁盘引导全矩阵（`x86_64` / `aarch64` / `riscv64` / `loongarch64` / `linx64`）**：
  - 引入对称多目标配置与构建布局 `config/targets/<t>/`、`patches/{bootstrap,common,targets/<t>}/`、`build|src|out|logs|images/targets/<t>/`（默认 `TARGET=linx64`）；
  - 五目标均完成 31 个 LFS 13.1-systemd 阶段闭环（新增第 31 阶段 `chapter11-diskboot` / `chapter11-diskboot-uefi`），全部达成 **L4 独立根盘启动**（主流四架构采用纯源码构建的 EDK2/OpenSBI UEFI 固件 + 纯源码 GNU GRUB 2.14 GPT 磁盘引导 Linux 7.1.8；`linx64` 采用 `patches/targets/linx64/qemu/0009-linx-disk-boot.patch` 内置 MBR 分区 1 裸 ELF 内核磁盘引导 ROM）。
- **100% 零预编译二进制双模式引导升级（`./bootstrap.sh --from-source | --from-release`）**：
  - `--from-source` 扩展至 9 个锁定 40 位 Commit 的上游仓库（新增 SeaBIOS `rel-1.16.3`、OpenSBI `v1.6`、TianoCore EDK2 `edk2-stable202408.01`）与 61 个 SHA-256 校验的官方纯源码包（零 `.deb`/`.rpm` 二进制包）；
  - 新增 `patches/bootstrap/llvm/0002-linx-mc-asm-info-dwarf-debug.patch` 原生开启 `LinxISAMCAsmInfo` DWARF4 调试段输出，并以 5 后端 Clang/LLD 从汇编源码 `vdso.S` 构建四架构 `vdso.so` 及全部 10 个 QEMU 模拟器（5×`softmmu` + 5×`linux-user`）；
  - 新增 `scripts/build-grub-efi.sh` 与 `scripts/build-edk2-firmware.sh` 实现主流四架构 GRUB 2.14 与 EDK2 UEFI 固件全源码构建；`make release-deps` 升级为 5 个模块化路径中性 `.tar.zst` 依赖归档包。
- **`linx64` 工具链核心能力收口（Binutils / GCC / glibc）**：
  - Binutils `gas` 汇编模板扩充至 764 条，落地全 773 指令形式 GNU/LLVM 逐条差分回归（`make isa-forms-test`，GNU 侧 0 差异）及 `--profile=0.58|0.59.2` 193 个废弃形式拒绝门禁（`make isa-profile-test` **9/9**）；
  - 新增 `patches/targets/linx64/gcc/0003-linx-jump-table-tls.patch` 实现 `.text` 64 位 PC-relative `switch` 块跳转表与 SSR 0 原生 `local-exec`/`initial-exec` TLS（`make tls-test` **11/11**）；
  - 新增 `patches/targets/linx64/glibc/0004-linx-static-pie.patch` 与 `-fPIC` 静态 `libstdc++.a`，打通 C/C++ `-static-pie` 自重定位与异常展开（`make static-pie-test` **5/5**）。
- **GNU GDB 18.1 全栈调试链路与 LFS 13.1-systemd 生态扩展**：
  - 新增 `patches/targets/linx64/gdb/0001..0005-*.patch` 与 QEMU `gdbstub`（`0006..0008`），支持宿主机 `gdb-multiarch`、目标机 `gdbserver`、客户机原生 `gdb` 块结构 ISA 软件单步调试（五架构 `make gdbserver-test` **13/13**）；
  - 启用共享 OpenSSL 与 `systemd-resolved` DNS，新增 `vim 9.2` 及 15 个官方 LFS 生态包（`bc`、`bison`、`bzip2`、`e2fsprogs`、`flex`、`gdbm`、`iana-etc`、`less`、`lz4`、`mpdecimal`、`pkgconf`、`readline`、`sqlite`、`tzdata`、`zstd`），有效包完整度达 **76.4%**（55/72，`make lfs-ecosystem-test` **26/26**）。

### Changed

- 全面贯彻 **FSFE REUSE v3.2** 机器可读版权与分层许可证治理（`REUSE.toml` + 11 套 `LICENSES/*.txt` 标准文本 + 独立测试夹具 `tests/fixtures/myrelf/` 隔离包装），并完善宿主机前置依赖清单与离线可复现测试门禁。

### Fixed

- 新增 Linux 6.18.8-linx 内核补丁 `0015..0019`：静默早期调试打印、对齐 25 寄存器 `ptrace` + `NT_LINX_BLOCKSTATE`、修复 `futex` 游离 `.previous`、修正系统调用块头重启，并定位修复 Clang 寄存器分配缺陷导致的块层 `attempt_merge` 写回内核 Oops（`make attempt-merge-test` **4/4**）；引入工作区级 `flock` QEMU 串行锁与失败自动重试机制。

[V1.0.0]: https://github.com/taosicheng27/MultiISA-gnu-lfs/releases/tag/V1.0.0

## [V0.7.0] - 2026-12-22

### Added

- **双模式零二进制纯源码引导基础设施**：
  - 顶层 [`bootstrap.sh`](bootstrap.sh) 支持 `--from-source`（按 [`config/upstream-repos.tsv`](config/upstream-repos.tsv) 锁定的官方公开 40 位 Commit 与 [`config/external-sources.tsv`](config/external-sources.tsv) 39 个官方包 SHA-256 全量从源码编译基础依赖，彻底剔除异构固件/vDSO 二进制）与 `--from-release`（从 GitHub Release 下载经路径中性审计与 SHA-256 校验的分包依赖）双入口；
  - 提供 [`tests/test-bootstrap-equivalence.sh`](tests/test-bootstrap-equivalence.sh)（`make bootstrap-verify`）17 项等价性验收套件。
- **GNU Binutils 2.47 `linx64` 架构移植**（`patches/binutils/0001-linx-port.patch`）：
  - 完整支持 `as`/`ld`/`readelf`/`objdump`/`nm`/`ar`/`strip`；
  - 基于纯文本机器可读指令规范 [`config/isa/linxisa-v0.58.json`](config/isa/linxisa-v0.58.json) 自动派生 773 条反汇编规则与 212 条汇编规则；
  - 支持静态/动态链接、24 字节 GPR PLT、GOT/PIE/RELRO/COPY 重定位及 184B `.note.pto.isa`（`0.58.6`）自动注入与去重（`make binutils-test` **25/25**）。
- **GNU GCC 16.2.0 `linx64` C/C++ 后端与块化重组 Pass**（`patches/gcc/0001..0002-*.patch`）：
  - 实现 `gcc/config/linx/` 后端与 `linx-blockify.cc` 机器重组 pass（入口块头注入、条件分支块化、每 16 条指令防 TB 分裂回退头插入及块尾 `c.bstop` 封口）；
  - 支持 IEEE 软浮点（`libgcc` soft-fp）、聚合类型隐式指针传参（byval/sret）、自然对齐栈槽变参、内联原子 CAS、PIC/GOT/PLT，以及基于 `_dl_find_object` 的静态/动态 C++ 异常展开与 `libstdc++`（`make gcc-test` **29/29**，`make cxx-eh-test` **3/3**）。
- **glibc 2.44 `linx64` 静态与共享库移植**（`patches/glibc/0001..0003-*.patch`）：
  - 基于官方 `glibc-2.44` 叠加 `sysdeps/linx` 架构层、固定 5 参数 `prctl` 头与 `SA_RESTORER` 信号恢复桩，产出 `libc.a`、`libc.so.6`、`/lib/ld-linux-linx64.so.1` 与 `Scrt1.o`（`make dynamic-test` **3/3**）；
  - 提供 [`scripts/normalize-pto-note.py`](scripts/normalize-pto-note.py) 与 `make pto-note-test`（**22/22**）无损折叠部分链接重复 `.note.pto.isa` 记录为 184B 规范布局。
- **LFS 13.1-systemd 全 30 阶段系统构建与 QEMU 启动闭环**：
  - 覆盖第 5 章交叉工具链、第 6 章自举与 15 个核心 GNU 工具、第 7 章无特权 user namespace `binfmt_misc + chroot` 动态环境（`make chroot-test` **4/4**）、第 8 章 `systemd 261.2` 系统（含 `shadow 4.20.2` 登录认证、`iproute2 7.1.0` 与 `inetutils 2.8` 网络工具及目标机原生 GCC 16.2.0 C/C++ 开发环境）；
  - 第 10 章内核通过 `patches/kernel/0000..0014-*.patch` 完成 `CONFIG_LINX_INTC=n` 标准 `do_basic_setup()` 初始化、禁用 Clang `MachineSink` 与 32 位负错误码/`AT_FDCWD` 符号扩展修复，配合 `patches/qemu/0000..0005-*.patch` 生成 4G ext4 可启动镜像 `images/lfs-linx.img`，通过 `make systemd-boot-test` **10/10**（`is-system-running=running`、`root/linx` 真实串口登录）及 `make elf-test` ELF64 自解析回归。
- **开源合规与静态门禁基础设施**：
  - 完整的 `BSD-3-Clause` 主许可证、`LICENSES/` 8 套标准许可证全文、`NOTICE` 第三方归属声明、`CITATION.cff`、`SECURITY.md`、`CONTRIBUTING.md`、`.editorconfig`、`.github/` 社区模板与 GitHub Actions 离线 `make static-check` CI，以及 [`examples/`](examples/README.md) 最小 C/C++ 示例与归档路径中性泄漏审计。

[V0.7.0]: https://github.com/taosicheng27/MultiISA-gnu-lfs/releases/tag/V0.7.0
