<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 工作区目录布局、清理治理与保留级别说明（V1.2.0）

- **适用版本**：[`V1.2.0`](../VERSION)
- **相关脚本**：[`scripts/clean-target.sh`](../scripts/clean-target.sh)、[`scripts/clean-tmp.sh`](../scripts/clean-tmp.sh)、[`scripts/check-disk-usage.sh`](../scripts/check-disk-usage.sh)、[`scripts/archive-logs.sh`](../scripts/archive-logs.sh)
- **配套参考**：[五指令集目录治理规范](directory-governance.md)、[双模式基础依赖引导](bootstrap-dependencies.md)、[发布包制作与还原](release.md)

---

## 1. 扁平单仓顶层目录结构

`MultiISA-gnu-lfs` 采用扁平单仓架构：Git 严格只跟踪纯文本工程源码、声明式 ISA 配置、补丁、测试与文档；所有外部源码包、引导工具链、中间构建树、镜像、日志与发布包均位于仓库根目录 `$WORKSPACE` 下的 gitignored 子目录中：

| 顶层路径 | Git 状态 | 核心职责 | 保留级别 |
|---|---|---|---|
| `config/`、`patches/`、`scripts/`、`tools/`、`tests/`、`docs/`、`examples/` | **已跟踪** | 五架构配置锁、`config/isa/` 模块、37 个标准补丁、构建/引导/测试脚本、ISA 生成器与技术文档 | **A 级（版本库权威资产）** |
| `vendor/` | `gitignored` | 只读基础依赖根：`llvm/`（5 后端 Clang/LLD）、`qemu/`（10 个统一 QEMU 11.2.0 模拟器与纯源码固件链接）、`firmware/`（纯源码 SeaBIOS/OpenSBI `v1.8.1`/EDK2）、`isa/`、`kernel/`、`musl/`、`hello/`、`lfs13.1sd/`（76 个官方纯源码包） | **A/B 级（可由 `./bootstrap.sh` 重建）** |
| `build/host/qemu-11.2.0/` | `gitignored` | 统一 QEMU 11.2.0 构建目录（10 个五架构动态模拟器与指向纯源码固件的 `qemu-bundle`） | **B 级（可由 `make qemu-unified` 重建）** |
| `build/targets/<t>/` | `gitignored` | 各目标交叉工具链与 sysroot（`lfs/`）、阶段构建缓存（`lfs-build/`）、印章（`lfs-stamps/`）、宿主辅助工具（`host/qemu-static`、`grub-efi`、`gcc-linx`）与 `L4.done` 证据 | **B/C 级（支持 `make clean-target` 瘦身）** |
| `src/` | `gitignored` | 已应用补丁且剔除异构 blob 的共享 `src/qemu-11.2.0/` 及各目标 `src/targets/<t>/` 工作源码树（如 `linux-7.1.8-linx`） | **B/C 级（可由官方源码+补丁重建）** |
| `out/targets/<t>/` | `gitignored` | 宿主机侧独立构建产物（`binutils`、`gdb`、`gdbserver`、`gdb-target`、`kernel`） | **B/C 级（可由 `make <tool>` 重建）** |
| `images/targets/<t>/` | `gitignored` | 指向目标 4 GiB ext4 根镜像与 L4 独立磁盘镜像的便捷符号链接 | **C 级（符号链接）** |
| `logs/` | `gitignored` | 统一日志目录：`logs/targets/<t>/{lfs,tests}/` 及 JSON/TSV 审计报告 | **B 级（运行与验收证据）** |
| `tmp/` | `gitignored` | 唯一合法临时目录（`TMPDIR=$WORKSPACE/tmp`，严禁写入系统 `/tmp`） | **C 级（`make clean-tmp` 随时清空）** |
| `release/` | `gitignored` | `make release-deps` 模块化依赖包与 `make release` 95 MiB 分卷发布包 | **B 级（发布交付产物）** |
| `manifest/` | `gitignored` | `make release` 生成的本地发布分卷元数据清单（`release-V1.2.0.tsv`） | **C 级（发布辅助清单）** |

---

## 2. 工作区空间治理与清理命令

五目标全量构建（5 × 31 阶段）在保留全部中间解压树与编译目录时会占用较多磁盘空间。仓库提供幂等瘦身与磁盘预算检查工具，在不破坏已完成工具链、可启动镜像与 L4 证据的前提下回收中间缓存：

```bash
cd "$WORKSPACE"

# 1. 清理单个目标或全部目标的可重建中间编译树（保留 lfs/、lfs-stamps/、host/qemu-static、根镜像、L4 根盘与 L4.done）
make clean-target TARGET=x86_64
make clean-target TARGET=all

# 2. 清空工作区临时目录 $WORKSPACE/tmp
make clean-tmp

# 3. 压缩归档 logs/ 下超过 2 MiB 的大型历史构建日志
make archive-logs

# 4. 检查工作区磁盘预算（支持 WORKSPACE_WARN_GB / WORKSPACE_FAIL_GB 阈值控制）
make disk-check
WORKSPACE_WARN_GB=55 WORKSPACE_FAIL_GB=65 make disk-check
```

### `make clean-target` 保留与回收边界

- **保留项**：`build/targets/<t>/lfs/`（交叉工具链与目标 sysroot）、`lfs-stamps/*.done`（31 个阶段印章及 `chapter08/*.done` 生态包印章）、`L4.done`、`lfs-build/chapter10-image/lfs-*.img`（4 GiB 根镜像）、`lfs-build/chapter11-diskboot/{lfs-*-disk.img,rootfs-disk.img,vmlinux*}`（L4 根盘与哈希核验输入）以及运行回归必需的宿主侧二进制（五目标 `host/qemu-static`、`linx64` `host/qemu-system-gtk` 兼容软链与 `host/gcc-linx/gcc/cc1`）；
- **回收项**：`build/targets/<t>/src/` 解包缓存、`lfs-build/` 下其余已完成软件包的编译中间树及已完成安装的 `host/` 临时构建目录。

> **续跑注意**：请勿在删除 `lfs/` 或镜像产物的同时保留对应的 `lfs-stamps/<stage>.done`；如需强制重跑某一阶段，请先删除对应 `.done` 印章或传入 `CI_FORCE_STAGE=1` / `bash scripts/lfs/run-lfs.sh --target <t> --only <stage>`。
