<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 发布归档架构、路径中性审计与校验还原说明（V1.2.0）

- **适用版本**：[`V1.2.0`](../VERSION)
- **核心脚本**：[`scripts/make-release.sh`](../scripts/make-release.sh)、[`bootstrap.sh`](../bootstrap.sh)
- **相关文档**：[双模式基础依赖引导](bootstrap-dependencies.md)、[重新编译与全量测试调用树](rebuild-test-process.md)

`MultiISA-gnu-lfs` 提供两类互补的路径中性归档能力（全部输出至 gitignored 的 `$WORKSPACE/release/` 目录）：

- **GitHub Release 官方线上发布资产（`make release-deps`）**：**仅上传**第 1 节生成的 **5 个模块化基础引导依赖包（`.tar.zst`）+ `deps.SHA256SUMS`**（共 6 个文件），供 `./bootstrap.sh --from-release` 开箱初始化 `$WORKSPACE/vendor/`，不在线分发庞大的各目标预构建系统镜像分卷；
- **本地离线存档与跨机交付工具（`make release`）**：第 2 节的 95 MiB 分卷打包能力仅供开发者在本地归档完整复现环境与已构建 L4 磁盘镜像，或用于无外网实验室环境跨机器搬运。

---

## 1. 第一层：模块化基础引导依赖包（`make release-deps`）

供 `./bootstrap.sh --from-release` 快速初始化 `$WORKSPACE/vendor/` 使用。在完成一次 `./bootstrap.sh --from-source` 纯源码全量引导构建后执行：

```bash
cd "$WORKSPACE"
make release-deps
make release-verify
```

生成的 5 个模块化路径中性归档包与清单如下：

| 归档文件名 | 解压目标（相对 `$WORKSPACE`） | 包含内容 |
|---|---|---|
| `multiisa-gnu-lfs-V1.2.0-deps-host-tools.tar.zst` | `vendor/{llvm,qemu,LICENSES}/` | 5 后端（`X86;AArch64;RISCV;LoongArch` + `LinxISA`，含原生 DWARF4 支持）Clang / LLD / LLVM 工具集 + 10 个纯源码构建的统一 QEMU 11.2.0 模拟器（含纯源码编译的 optionrom 与固件软链） |
| `multiisa-gnu-lfs-V1.2.0-deps-sys-firmware.tar.zst` | `vendor/{kernel,musl,isa,hello,firmware}/`、`src/{qemu-11.2.0,targets/linx64}/` | 纯源码构建的 SeaBIOS、OpenSBI `v1.8.1` 与四架构 TianoCore EDK2 UEFI pflash 固件；LinxISA `v0.58.6` JSON 规范、7.1.8-linx UAPI 头文件与基线/LFS 内核、`musl` sysroot、`initramfs` 探针，以及已打补丁的零二进制 blob `src/qemu-11.2.0` 与 `linux-7.1.8-linx` 可写源码树 |
| `multiisa-gnu-lfs-V1.2.0-deps-lfs-toolchain.tar.zst` | `vendor/lfs13.1sd/` | 核心 GNU 工具链与调试器官方纯源码包（`binutils-2.47`、`gcc-16.2.0`、`glibc-2.44`、`gdb-18.1`、`gmp-6.3.0`、`mpfr-4.2.2`、`mpc-1.4.1`） |
| `multiisa-gnu-lfs-V1.2.0-deps-lfs-kernel-boot.tar.zst` | `vendor/lfs13.1sd/` | 五架构统一内核、模拟器与引导器官方纯源码包（`linux-7.1.8.tar.xz`、`qemu-11.2.0.tar.xz`、`grub-2.14.tar.xz`） |
| `multiisa-gnu-lfs-V1.2.0-deps-lfs-system.tar.zst` | `vendor/lfs13.1sd/` | 其余 66 个 LFS 13.1-systemd 系统与全生态官方纯源码包及 `md5sums`、`wget-list`、`check.sh` |
| `multiisa-gnu-lfs-V1.2.0-deps.SHA256SUMS` | `release/` | 上述 5 个模块化依赖归档包的 SHA-256 校验清单 |

> **GitHub Release 发布约定**：GitHub Release `V1.2.0` 仅上传上述 5 个 `*-deps-*.tar.zst` 模块化依赖包与 `multiisa-gnu-lfs-V1.2.0-deps.SHA256SUMS`（共 6 个文件）。上传后将 `multiisa-gnu-lfs-V1.2.0-deps.SHA256SUMS` 文件自身的 64 位 SHA-256 填入 [`config/versions.env`](../config/versions.env) 的 `RELEASE_DEPS_SUMS_SHA256`，即可闭环 `--from-release` 的双重密码学校验。

---

## 2. 第二层：本地离线复现包与分目标 L4 镜像分卷工具（`make release`，仅限本地/离线交付）

供本地离线存档、无外网实验室跨机器交付或备份已构建各架构 L4 可启动虚拟磁盘镜像使用（**不上传至 GitHub Release**）：

```bash
cd "$WORKSPACE"

# 默认打包完整 repro 复现包 + 当前已完成 L4 的目标镜像包（也可通过 TARGETS="linx64 x86_64 ..." 指定子集）
make release
make release-verify
```

产出结构（默认 `SHARD_SIZE=95M` 分卷）：

| 分卷 / 清单模式 | 内容范围 |
|---|---|
| `multiisa-gnu-lfs-V1.2.0-repro.tar.zst.part-*` | `git ls-files` 纯文本工程文件 + `vendor/` 引导依赖与官方源码池（自动剔除任何宿主机绝对路径与临时缓存） |
| `multiisa-gnu-lfs-V1.2.0-target-<arch>.tar.zst.part-*` | 指定架构 `<arch>` 的 L4 独立启动磁盘镜像 `lfs-*-disk.img`、内核镜像、`L4.done` 证据文件、31 个阶段印章与关键验证日志 |
| `multiisa-gnu-lfs-V1.2.0-SHA256SUMS` | 全部分卷与整包的 `sha256sum -c` 兼容校验文件 |

---

## 3. 路径中性审计与离线校验还原流程

### 3.1 自动化路径泄漏审计
`scripts/make-release.sh` 在打包与 `--verify` 阶段会自动扫描归档成员路径及二进制/文本字符串，确保**不包含任何构建机器的个人家目录路径（如 `/home/<user>`）**；结合构建期 `-ffile-prefix-map=$WORKSPACE=.` 与 `scripts/relocate-workspace.sh`，归档包可在任意机器的任意目录下解压运行。

### 3.2 分卷校验与还原命令

```bash
# 1. 在存放本地离线分卷包的 release/ 目录内校验全部分卷完整性
cd "$WORKSPACE/release"
sha256sum -c multiisa-gnu-lfs-V1.2.0-SHA256SUMS

# 2. 合并所需分卷并解压至全新工作区目录
mkdir -p /path/to/new-workspace
cat multiisa-gnu-lfs-V1.2.0-repro.tar.zst.part-* | tar --zstd -xf - -C /path/to/new-workspace

# （可选）叠加解压某一目标架构的预构建 L4 独立启动盘与证据
cat multiisa-gnu-lfs-V1.2.0-target-linx64.tar.zst.part-* | tar --zstd -xf - -C /path/to/new-workspace

# 3. 进入新工作区完成路径重定位并运行静态/环境校验
cd /path/to/new-workspace
make relocate
make static-check
make env-check
```
