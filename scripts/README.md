<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 脚本目录分层职责索引（`scripts/`，V1.1.0）

`scripts/` 目录承载全工程的环境加载、双模式纯源码引导、31 阶段五指令集 LFS 构建、合规静态门禁、矩阵 CI 与发布归档脚本。为保证 [`Makefile`](../Makefile) 与外部自动化入口完全稳定，按以下三层结构组织：

---

## 1. 子目录分层

| 子目录 | 脚本数 | 职责边界 |
|---|---:|---|
| [`scripts/bootstrap/`](bootstrap/) | 12 | 由顶层 [`bootstrap.sh`](../bootstrap.sh) `--from-source` 按序调用（`00-fetch-sources.sh` → `10-build-isa-json.sh` → `20-build-llvm.sh` → `30..32-build-kernel-*.sh` → `40-build-musl.sh` → `50..51-build-*.sh` → `60-build-qemu.sh` → `65-build-firmware.sh` 及公共库 `common.sh`） |
| [`scripts/lfs/`](lfs/) | 8 | 五指令集 LFS 构建调度与根镜像封装核心：`00-env.sh`（隔离环境与补丁叠加函数）、`run-lfs.sh`（31 阶段幂等调度器）、`chapter08-extra-packages.sh`（15 个官方生态包）、`rootfs-stage.sh` / `rootfs-fix.sh`（rootfs 裁剪与 `/etc` 初始化）及 3 个 L0/固件探针脚本 |
| [`scripts/lfs/stages/`](lfs/stages/) | 33 | 31 个标准构建阶段脚本（`chapter05-*` 交叉工具链、`chapter06-*` 共享库与基础工具、`chapter07-chroot.sh`、`chapter08-system.sh`、`chapter10-{kernel,image}.sh`、`chapter11-diskboot.sh`）+ `chapter11-diskboot-uefi.sh` 主流四架构 UEFI+GRUB 分派实现 + [`stages/README.md`](lfs/stages/README.md) |

---

## 2. `scripts/` 顶层脚本分类索引（34 个）

### 2.1 公共环境与并发锁底座（3 个）
- `00-env.sh`：五架构目标环境契约加载、自适应并发（`JOBS`/`MAX_JOBS`）、`$WORKSPACE/tmp` 临时目录护栏与补丁幂等应用辅助函数；
- `qemu-test-lock.sh`：基于 `flock` 的工作区级可重入 QEMU 系统态测试串行锁与宿主负载门限控制；
- `run-test-logged.sh`：统一测试日志落盘（`logs/targets/<target>/tests/`）与失败自动重试包装器。

### 2.2 合规静态门禁与源码治理（6 个）
- `check-policy.sh`：工作区边界、61 包 SHA-256 / 8 仓库 40 位 Commit 锁定、36 补丁标准头、零宿主路径泄漏与 FSFE REUSE v3.2 全文件许可证门禁（支持 `--static`）；
- `check-assets.sh`：离线纯文本仓库资产（`--static`）与引导后 `vendor/` 工具链/固件/包池完整性校验；
- `check-targets.sh`：五指令集目录正交隔离、三元组唯一性与 31 阶段脚本存在性静态证明；
- `check-disk-usage.sh`：工作区磁盘空间预算只读检查；
- `check-note-identity.py`：跨 ISA JSON、Binutils、glibc、musl、内核与 QEMU 的 `.note.pto.isa`（`0.58.6`）身份一致性核验；
- `fetch-external.sh`：`ALLOW_NETWORK=1` 受控外部纯源码归档下载与 SHA-256 强制核验工具。

### 2.3 宿主侧组件、调试器与纯源码固件/引导器构建（10 个）
- `build-edk2-firmware.sh`：从锁定 TianoCore EDK2 源码树编译主流四架构 UEFI pflash 固件；
- `build-grub-efi.sh`：从官方 `grub-2.14.tar.xz` 纯源码构建主流四架构 UEFI standalone `BOOT*.EFI`；
- `build-binutils.sh`、`build-gcc.sh`：宿主侧 `linx64` Binutils 与 GCC `cc1` 独立快速构建（供细粒度编译回归使用）；
- `build-gdb.sh`、`build-gdbserver.sh`、`build-gdb-target.sh`：宿主机 `gdb-multiarch`、目标机 `gdbserver` 与客户机原生 `gdb` 构建；
- `build-qemu-static.sh`、`build-qemu-system-gtk.sh`、`run-lfs-gtk.sh`：静态用户态 QEMU（供 `binfmt_misc/chroot` 使用）与带 GTK 图形窗口的系统态 QEMU 构建及交互启动脚本。

### 2.4 PTO Note 规范化、内核专项诊断与 `binfmt_misc` 工具（5 个）
- `normalize-pto-note.py`：将 `ld -r` 部分链接产生的重复 `.note.pto.isa` 无损折叠为单条 184B 规范记录；
- `fix-glibc-note.py`：glibc `dl-prop.h` PTO Note 版本升级辅助脚本；
- `install-binfmt.sh`：无特权 user/mount/pid namespace 与系统全局双模式 `binfmt_misc` 注册工具；
- `diagnose-attempt-merge.sh`、`kernel-capability-probe.sh`、`kernel-intc-off.sh`（共 3 个专项探针 + 上述 2 个工具 = 6 个）：`linx64` 块层 `attempt_merge` 代码生成静态诊断、内核 SMP/KGDB/UEFI 能力探针与 `CONFIG_LINX_INTC=n` 独立启动验证。

### 2.5 矩阵 CI、证据链密码学核验与发布运维（9 个）
- `ci.sh`：`make ci` / `ci-quick` / `ci-matrix` 多目标回归总编排；
- `conformance-matrix.sh`：5 目标 × L0–L4 符合性矩阵生成与校验（产出 `docs/conformance-matrix.md`）；
- `verify-evidence.py`：五目标 `L4.done`、镜像 SHA-256、31 印章与串口登录日志因果时序核验；
- `lfs-completeness.py`：LFS 13.1-systemd 87 包产物探针审计与 `docs/lfs-completeness.md` 生成器；
- `make-release.sh`：`make release-deps`（GitHub Release 5+1 模块化引导依赖包 + 二进制路径中性流式审计）与 `make release`（本地离线 95 MiB 分卷归档）；
- `relocate-workspace.sh`：工作区跨目录移动后的工具链 `specs` 与路径前缀幂等重定位；
- `clean-target.sh`、`clean-tmp.sh`、`archive-logs.sh`：目标中间编译树瘦身、`$WORKSPACE/tmp` 清理与大型日志压缩归档。
