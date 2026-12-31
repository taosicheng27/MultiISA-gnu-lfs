<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 重新编译与全量测试全过程（五指令集调用时序树，V1.2.0）

- **适用版本**：[`V1.2.0`](../VERSION)
- **工作区根目录**：`$WORKSPACE`（仓库扁平根目录，由脚本按相对路径自动推导，零宿主机硬编码路径）
- **默认构建模式**：`MANUAL_DEV=0`（100% 纯源码官方压缩包 / 锁定 Git Commit + 三层规范化 `patches/` 补丁栈）
- **构建并发策略**：`JOBS=${JOBS:-$(nproc)}` 自适应宿主 CPU 核心数（支持 `MAX_JOBS` 上限；引导阶段默认 `<= 8` 核且 `LLVM_PARALLEL_LINK_JOBS=1`；`glibc` 编译与全部 `make install` 强制 `-j1`）
- **相关文档**：[系统架构](architecture.md)、[构建与运行指南](building.md)、[双模式引导依赖](bootstrap-dependencies.md)、[矩阵 CI 与证据校验](ci-evidence.md)、[发布包制作与还原](release.md)

---

## 0. 顶层入口速览

```bash
cd "$WORKSPACE"

# 1. 静态门禁与双模式基础依赖引导（二选一）
make static-check                                               # 离线策略/SPDX/补丁头/五目标隔离门禁
./bootstrap.sh --from-source                                    # 纯源码全量构建 5-ISA LLVM + 10xQEMU + 固件 + 76 源码包
./bootstrap.sh --from-release                                   # 或从 GitHub Release 下载校验 5 个模块化依赖包

# 2. 五指令集 LFS 31 阶段全量构建与单阶段调试
make env-check                                                  # 工作区策略 + 5 目标隔离 + 磁盘预算检查
make targets-check                                              # 五目标路径/三元组/补丁/日志/stages/锁一致性校验
bash scripts/lfs/run-lfs.sh --target <t> --plan                 # 查看指定目标 31 个构建阶段状态
make lfs TARGET=<t>                                             # 执行目标 <t> 全部 31 个阶段（build/targets/<t>/）
make lfs TARGET=<t> RUN_LFS_ARGS="--only chapter11-diskboot"    # 单独验证 L4 独立虚拟磁盘引导

# 3. 自动化回归、矩阵 CI 与发布
make check                                                      # linx64 快速工具链与用户态回归集合
make ci-quick TARGETS="x86_64 aarch64 riscv64 loongarch64 linx64"
make ci-matrix                                                  # 五目标全栈矩阵 CI（ch05 + boot + gdb + L4 + 证据 + 矩阵）
make matrix                                                     # 生成并校验 5 目标 × L0–L4 符合性矩阵（5×L4）
make verify-evidence                                            # 校验五目标 L4 镜像哈希、stamp 与启动日志证据链
make lfs-completeness                                           # LFS 13.1-systemd 87 包完整度审计
make release-deps && make release-verify                        # 生成并校验模块化引导依赖包
```

---

## 1. 工程目录与脚本职责树

```text
$WORKSPACE/                                     # 仓库扁平根目录（Git 仅跟踪纯文本工程文件）
├── Makefile                                    # 顶层构建、测试、矩阵 CI 与发布统一入口
├── bootstrap.sh                                # 双模式零二进制基础依赖引导（--from-source / --from-release）
├── config/
│   ├── versions.env                            # 版本号、相对路径推导、自适应并发与上游核心版本
│   ├── components.lock                         # 全局组件版本与 40 位上游 Commit 锁
│   ├── upstream-repos.tsv                      # 8 个锁定 40 位 Commit 的上游 Git 仓库（含 SeaBIOS/OpenSBI/EDK2）
│   ├── external-sources.tsv                    # 76 个官方纯源码包 HTTPS URL + 64 位 SHA-256 登记表（含五架构统一 Linux 7.1.8）
│   ├── lfs13.1-systemd-packages.tsv            # LFS 13.1-systemd 87 包完整度分类矩阵
│   ├── lfs13.1-systemd-probes.tsv              # installed 软件包在目标 rootfs 中的产物探针
│   ├── isa/linxisa-v0.58.json                  # LinxISA v0.58 机器可读指令规范（773 forms）
│   ├── kernel/config-linx-fixed                # Linux 7.1.8-linx 纯文本内核基线配置
│   └── targets/<t>/                            # t ∈ {linx64, x86_64, aarch64, riscv64, loongarch64}
│       ├── target.env                          # 三元组、内核架构、动态加载器、QEMU 与固件参数
│       ├── components.lock                     # 目标专属锁与 L4 符合性声明
│       └── lfs-stages.tsv                      # 31 个构建阶段状态清单
├── patches/
│   ├── bootstrap/{llvm,musl}/                  # 引导底座源码补丁（含 LLVM 原生 DWARF4 支持补丁 0002）
│   ├── common/{gcc,glibc,systemd}/             # 五指令集共享交叉构建修复补丁
│   └── targets/<t>/<component>/                # 目标专属补丁（linx64 含 binutils/gcc/glibc/gdb/kernel-7.1.8/qemu/libcap/systemd）
├── scripts/
│   ├── 00-env.sh                               # 宿主机通用环境、目标变量加载、并发与 $WORKSPACE/tmp 护栏
│   ├── bootstrap/                              # 纯源码引导分步脚本（00-fetch..60-build-qemu..65-build-firmware）
│   ├── lfs/
│   │   ├── 00-env.sh                           # LFS 隔离构建环境、解包、config.sub 注入与补丁按序应用辅助函数
│   │   ├── run-lfs.sh                          # 31 阶段幂等调度器（支持 --target / --only / --start-at / --plan）
│   │   ├── stages/                             # 32 个阶段脚本（31 个主阶段 + chapter11-diskboot-uefi.sh 分派实现）
│   │   ├── chapter08-extra-packages.sh         # 15 个 LFS 13.1-systemd 官方生态扩展包构建（逐包 stamp）
│   │   ├── rootfs-stage.sh                     # rootfs 裁剪、调试符号剥离、gdb/gdbserver 注入、hwdb 与 184B PTO Note 折叠
│   │   ├── rootfs-fix.sh                       # systemd 账号、标准 /etc、串口自动/密码登录、networkd 与 resolved 配置
│   │   ├── target-ch05-smoke.sh                # L0 证据：第 5 章交叉工具链静态 hello 编译与用户态执行冒烟
│   │   ├── target-riscv64-opensbi-probe.sh     # riscv64 OpenSBI + EDK2 虚拟固件可用性探针
│   │   └── target-loongarch64-firmware-probe.sh# loongarch64 EDK2 UEFI 虚拟固件可用性探针
│   ├── build-edk2-firmware.sh                  # 从锁定 TianoCore EDK2 源码树构建四架构 UEFI 固件
│   ├── build-grub-efi.sh                       # 从官方 grub-2.14.tar.xz 纯源码构建四架构 UEFI standalone 引导器
│   ├── build-{binutils,gcc,gdb,gdb-target,gdbserver}.sh
│   ├── build-qemu-{static,system-gtk}.sh       # 宿主侧静态用户态 QEMU 与系统态 QEMU 构建
│   ├── check-{policy,assets,targets,disk-usage}.sh / check-note-identity.py
│   ├── qemu-test-lock.sh / run-test-logged.sh  # 工作区级 QEMU flock 串行锁与失败自动重试日志包装器
│   ├── ci.sh / conformance-matrix.sh           # 多目标 CI 编排与 5×L0–L4 符合性矩阵生成器
│   ├── verify-evidence.py / lfs-completeness.py# L4 证据链密码学核验与 LFS 87 包完整度审计
│   └── make-release.sh / relocate-workspace.sh / archive-logs.sh / clean-{target,tmp}.sh
├── tools/                                      # gen_linx_isa.py / gen_linx_binutils.py / isa_form_diff.py
├── tests/                                      # 24 套自动化回归脚本、ELF64/DWARF 自解析器与汇编/C 测试语料
├── examples/                                   # 最小 C / C++17 异常展开用户态验证示例
├── vendor/          (gitignored)               # 只读引导基线：llvm/、qemu/、firmware/、kernel/、musl/、isa/、lfs13.1sd/
├── src/targets/<t>/ (gitignored)               # 已应用补丁的组件源码工作树
├── build/targets/<t>/ (gitignored)             # 目标交叉工具链(lfs/)、阶段缓存(lfs-build/)、印章(lfs-stamps/)与 L4.done
├── out/targets/<t>/ (gitignored)               # 宿主侧独立工具链/GDB/内核导出产物
├── images/targets/<t>/ (gitignored)            # 4 GiB ext4 根镜像与 L4 独立分区启动盘软链
├── logs/            (gitignored)               # 分目标构建与测试日志（logs/targets/<t>/{lfs,tests}/）及 JSON/TSV 报告
├── tmp/             (gitignored)               # 唯一合法临时目录（TMPDIR=$WORKSPACE/tmp）
└── release/         (gitignored)               # 模块化引导依赖归档包与 95 MiB 分卷发布包
```

---

## 2. 从零引导至五指令集 L4 的全流程时序

```text
[1] 离线合规门禁与双模式基础依赖准备
  ├── make static-check
  │   ├── scripts/check-policy.sh --static      # 校验路径隔离、零二进制源、SHA-256 格式、37 补丁头与 FSFE REUSE v3.2
  │   ├── scripts/check-assets.sh --static      # 校验仓库内置纯文本配置与 JSON 规格完整性
  │   └── scripts/check-targets.sh              # 校验五目标三元组、构建目录、日志、stages 与锁完全隔离
  └── ./bootstrap.sh --from-source （或 ./bootstrap.sh --from-release）
      ├── scripts/bootstrap/00-fetch-sources.sh # 拉取校验 6 个锁定 Commit 仓库与 76 个官方纯源码包，准备 linux-7.1.8-linx
      ├── scripts/bootstrap/10-build-isa-json.sh# 同步机器可读指令目录至 vendor/isa/
      ├── scripts/bootstrap/20-build-llvm.sh    # 应用 bootstrap/llvm/0001..0002（含原生 DWARF4），构建 5 后端 Clang/LLD
      ├── scripts/bootstrap/30..51-*.sh         # 构建 Linx 内核头文件、基线内核、musl sysroot、hello 与 proof initramfs
      ├── scripts/bootstrap/60-build-qemu.sh    # 用 Clang 从 vdso.S 编译四架构 vdso.so，构建全部 10 个 QEMU 模拟器
      └── scripts/bootstrap/65-build-firmware.sh# 纯源码编译 SeaBIOS、OpenSBI v1.8.1 与四架构 TianoCore EDK2 UEFI 固件

[2] 宿主侧独立工具链与模拟器构建（供 linx64 专项细粒度回归与调试使用）
  ├── make binutils        -> scripts/build-binutils.sh        -> out/targets/linx64/binutils/
  ├── make gcc             -> scripts/build-gcc.sh             -> build/targets/linx64/host/gcc-linx/gcc/cc1
  ├── make qemu-static     -> scripts/build-qemu-static.sh     -> build/targets/linx64/host/qemu-static/qemu-linx64
  ├── make qemu-system-gtk -> scripts/build-qemu-system-gtk.sh -> build/targets/linx64/host/qemu-system-gtk/qemu-system-linx64
  └── make gdb             -> scripts/build-gdb.sh             -> out/targets/linx64/gdb/bin/gdb-multiarch

[3] 五目标独立 31 阶段 LFS 全栈构建
  for t in x86_64 aarch64 riscv64 loongarch64 linx64; do
    make lfs TARGET="$t"
  done
  └── scripts/lfs/run-lfs.sh --target "$t"
      ├── chapter05-* (5 阶段)       -> $LFS/tools 交叉编译器 pass1、Linux UAPI 头文件、静态 glibc 与 -fPIC libstdc++
      ├── chapter06-* (21 阶段)      -> 共享 glibc（含 rcrt1.o/static-pie）、15 个核心工具与 pass2 目标原生 GCC/G++
      ├── chapter07-chroot           -> 无特权 user/mount/pid namespace + binfmt_misc 动态 chroot 自检
      ├── chapter08-system           -> systemd 261.2 核心栈、共享 OpenSSL、Vim 9.2、20 个扩展包及交叉 Perl/Python 全打包栈（有效完整度 100%）
      ├── chapter10-kernel           -> 目标内核（五架构统一 Linux 7.1.8；linx64 7.1.8-linx 含原生 DWARF4）+ QEMU 启动冒烟
      ├── chapter10-image            -> 按需构建目标 gdb/gdbserver + rootfs 裁剪修复 + 4 GiB ext4 根镜像封装与冒烟
      └── chapter11-diskboot         -> L4 独立磁盘引导（主流四架构纯源码 GRUB 2.14 + EDK2 UEFI GPT 盘；linx64 MBR 引导盘）
```

---

## 3. LFS 调度器与 31 阶段脚本调用树

```text
Makefile: make lfs TARGET=<t> [RUN_LFS_ARGS="..."]
└── scripts/lfs/run-lfs.sh [--target <t>] [options]
    ├── source scripts/lfs/00-env.sh
    │   ├── source config/versions.env
    │   ├── source config/targets/<t>/target.env
    │   ├── 导出统一隔离路径：
    │   │     LFS                = build/targets/<t>/lfs
    │   │     LFS_SRC            = build/targets/<t>/src
    │   │     LFS_BUILD          = build/targets/<t>/lfs-build
    │   │     LFS_STAMPS         = build/targets/<t>/lfs-stamps
    │   │     LFS_LOGS_DIR       = logs/targets/<t>/lfs
    │   │     TEST_LOGS_DIR      = logs/targets/<t>/tests
    │   │     TARGET_STAGES_FILE = config/targets/<t>/lfs-stages.tsv
    │   ├── 辅助函数：
    │   │     extract_tarball()          # 从 vendor/lfs13.1sd 解包官方纯源码
    │   │     lfs_use_config_sub()       # 注入含 linx64 支持的 config.sub
    │   │     lfs_apply_patches()        # 先应用 patches/targets/<t>，再应用 patches/common（正向/反向幂等判定）
    │   │     lfs_ensure_kernel_source() # 按需准备目标内核源码树
    │   └── source scripts/qemu-test-lock.sh
    ├── 按序读取 config/targets/<t>/lfs-stages.tsv（31 个阶段）
    │   ├── 已存在 $LFS_STAMPS/<stage>.done 且未置强制重跑 -> 幂等跳过
    │   ├── chapter10-kernel.sh
    │   │   ├── linx64：使用 vendor/llvm/bin/clang（已含 0002 原生 DWARF4 支持）与 kernel-7.1.8/0001..0005 构建 vmlinux
    │   │   └── 主流四架构：从 linux-7.1.8.tar.xz 构建 bzImage / Image / vmlinux.efi（EFI stub）
    │   ├── chapter10-image.sh
    │   │   ├── 自动触发 scripts/build-gdb-target.sh 与 scripts/build-gdbserver.sh
    │   │   ├── scripts/lfs/rootfs-stage.sh -> scripts/lfs/rootfs-fix.sh + systemd-hwdb + normalize-pto-note.py
    │   │   └── mke2fs 4 GiB ext4 + e2fsck + debugfs 探针断言 + QEMU bash-init 启动冒烟
    │   └── chapter11-diskboot.sh
    │       ├── 主流四架构 -> exec scripts/lfs/stages/chapter11-diskboot-uefi.sh
    │       │   ├── 调用 scripts/build-grub-efi.sh 从 grub-2.14.tar.xz 纯源码生成 UEFI standalone BOOT*.EFI
    │       │   ├── 调用/读取 vendor/firmware/ 下由纯源码构建的 OpenSBI / EDK2 UEFI pflash 固件
    │       │   ├── 组装 GPT 磁盘（p1 64M FAT32 ESP + p2 ext4 rootfs），无 -kernel/-append 冷启动至 systemd running
    │       │   └── 写入 build/targets/<t>/L4.done 与 chapter11-diskboot-{firmware,boot,boot.clean}.log
    │       └── linx64：
    │           ├── 组装 MBR 磁盘（p1 裸 ELF 内核 + p2 ext4 rootfs），无 -kernel 经 QEMU virt 磁盘引导 ROM 启动
    │           └── 串口 root/linx 登录断言通过后写入 build/targets/linx64/L4.done
    └── 汇总阶段耗时与结果至 logs/targets/<t>/lfs/results.tsv
```

---

## 4. 全量 24 套测试与矩阵 CI 调用关系

```text
公共并发与重试底座：
├── scripts/run-test-logged.sh <name> <cmd...>
│   └── 统一落盘 logs/targets/<t>/tests/<name>.log，支持 TEST_RETRIES（默认失败重试 1 次）
└── scripts/qemu-test-lock.sh -> qemu_test_lock()
    └── 基于 flock $TMP_ROOT/qemu-system-test.lock 串行化所有 QEMU 系统态测试（支持可重入锁与可选负载门限）

Makefile 测试与审计目标映射：
├── make static-check          -> check-policy.sh --static + check-assets.sh --static + check-targets.sh
├── make bootstrap-verify      -> tests/test-bootstrap-equivalence.sh（源码引导产物等价性核验）
├── make note-check            -> scripts/check-note-identity.py + tests/test-note-tools.sh
├── make pto-note-test         -> tests/test-pto-note-normalize.sh（184B .note.pto.isa 规范折叠）
├── make binutils-test         -> tests/test-binutils.sh（25 项汇编/链接/重定位回归）
├── make isa-forms-test        -> tests/test-isa-forms.sh -> tools/isa_form_diff.py（773 指令形式 GNU/LLVM 差分）
├── make isa-profile-test      -> tests/test-isa-profile.sh（--profile=0.59.2 拒绝 193 个废弃形式，9/9）
├── make gcc-test              -> tests/test-gcc-cc1.sh（31 项 C 后端、块化、调用约定与跳转表回归）
├── make cxx-eh-test           -> tests/test-cxx-eh.sh（3 项 C++17 STL/RAII/跨帧 DWARF 异常展开）
├── make dynamic-test          -> tests/test-dynamic-hello.sh（3 项共享 glibc 动态链接执行）
├── make static-pie-test       -> tests/test-static-pie.sh（5 项 rcrt1.o C/C++ -static-pie 自重定位）
├── make tls-test              -> tests/test-tls.sh（11 项 SSR 0 local-exec/initial-exec 多线程 TLS）
├── make elf-test              -> tests/test-myrelf.sh（五架构 ELF64/重定位/DWARF 独立测试夹具验证）
├── make chroot-test           -> tests/test-chroot-dynamic.sh（9 项无特权 userns + binfmt_misc chroot 验证）
├── make gdb-test              -> tests/test-gdb.sh（10 项宿主机 gdb-multiarch DWARF/反汇编/符号验证）
├── make qemu-gdbstub-test     -> tests/test-qemu-gdbstub.sh（3 项用户态与内核态 QEMU gdbstub 联调）
├── make gdbserver-test        -> tests/test-gdbserver.sh（linx64 原生 & test-gdbserver-mainstream.sh 主流四架构，各 13/13）
├── make systemd-boot-test     -> tests/test-systemd-boot.sh（五架构各 20/20：systemd/网络/resolved/原生 gcc/vim/psmisc）
├── make lfs-ecosystem-test    -> tests/test-lfs-ecosystem.sh（26 项 15 个 LFS 生态包与标准 /etc 客户机冒烟）
├── make kernel-selftests-test -> tests/test-kernel-selftests.sh（4 项内核 execveat/size 自测）
├── make attempt-merge-test    -> tests/test-attempt-merge.sh + scripts/diagnose-attempt-merge.sh（4/4 块写回合并回归）
├── make stability-test        -> tests/test-stability.sh（3 项冷启动与 CPU/IO 压力回归）
├── make reboot-loop-test      -> tests/test-reboot-loop.sh（连续冷启动稳定性循环）
├── make lfs-completeness      -> scripts/lfs-completeness.py --write --check（87 包完整度矩阵生成与校验）
├── make verify-evidence       -> scripts/verify-evidence.py（五目标 L4 哈希、软链、31 印章与日志时序校验）
└── make matrix                -> scripts/conformance-matrix.sh --write --check（5 目标 × L0–L4 矩阵）

全量 CI 编排（scripts/ci.sh）：
  make ci / make ci-quick / make ci-matrix
  └── 依次串联：env-check -> 各目标 L0 ch05-smoke 与固件探针 -> linx64 工具链/用户态/GDB 全套回归
      -> 各目标 systemd-boot & gdbserver & 生态回归 -> 可选 L4 磁盘阶段 -> release SHA256SUMS 校验
      -> verify-evidence.py -> lfs-completeness.py -> conformance-matrix.sh
      -> 输出机器可读汇总 logs/ci-summary.{tsv,json} 与 logs/evidence-verify.{tsv,json}
