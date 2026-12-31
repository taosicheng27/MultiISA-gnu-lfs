<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 五指令集目录治理与声明式 ISA 配置规范（V1.2.0）

- **适用版本**：[`V1.2.0`](../VERSION)
- **校验入口**：[`scripts/check-targets.sh`](../scripts/check-targets.sh)、[`scripts/isa_config.py`](../scripts/isa_config.py)、[`scripts/check-qemu-paths.sh`](../scripts/check-qemu-paths.sh)（统一集成于 `make static-check` / `make env-check`）
- **配套参考**：[工作区目录布局与清理治理](workspace-layout.md)、[符合性矩阵](conformance-matrix.md)

`MultiISA-gnu-lfs` 对全部五个 64 位目标指令集（`linx64`、`x86_64`、`aarch64`、`riscv64`、`loongarch64`）实施**对称隔离目录模型**与**声明式 ISA 配置管理**，消除任何单架构硬编码路径或跨架构目录污染。

---

## 1. 对称多目标隔离布局与 `config/isa/` 配置树

```text
config/isa/core/{schema.toml,lfs13.1-baseline.toml,levels.toml}
config/isa/<isa>/{isa.toml,abi.toml,toolchain.toml,kernel.toml,boot.toml,qemu.toml,rootfs.toml,patches.toml}
config/isa/<isa>/{isa-config-table.tsv,isa-instruction-list.tsv,isa-eval-checklist.tsv}
config/targets/<t>/{isa.toml,target.env,components.lock,lfs-stages.tsv}
patches/bootstrap/{llvm,musl,qemu-11.2.0}/   # 引导底座与统一 QEMU 11.2.0 源码补丁（0001..0008）
patches/common/{gcc,glibc,perl,systemd}/     # 五目标共享交叉构建补丁
patches/targets/<t>/<component>/             # 目标架构专属补丁（linx64：binutils/gcc/glibc/gdb/libcap/libffi/systemd/kernel-7.1.8）
build/host/qemu-11.2.0/                      # 五目标统一动态 QEMU（qemu-system-<arch> / qemu-<arch> + 纯源码 qemu-bundle）
build/targets/<t>/{lfs,src,lfs-build,lfs-stamps}/
build/targets/<t>/host/                      # 目标专属宿主侧辅助目录（对称 host/qemu-static/qemu-<arch> / grub-efi / gcc-linx）
logs/targets/<t>/{lfs,tests}/
out/targets/<t>/{binutils,gdb,gdbserver,gdb-target,kernel}/
src/qemu-11.2.0/                             # 共享零二进制 blob 污染的 QEMU 11.2.0 工作源码树
src/targets/<t>/                             # 目标专属已打补丁源码工作树（如 linux-7.1.8-linx / binutils-2.47 / gcc-16.2.0）
images/targets/<t>/lfs-<t>.img               # 4 GiB ext4 根文件系统镜像软链（linx64 为 lfs-linx.img）
images/targets/<t>/lfs-<t>-disk.img          # L4 独立分区启动磁盘镜像软链（linx64 为 lfs-linx-disk.img）
```

**跨架构全局共享目录（不按目标重复拆分）**：
- `vendor/`（只读基础依赖与 76 个官方纯源码包池：`llvm/`、`qemu/`、`firmware/`、`isa/`、`kernel/`、`musl/`、`hello/`、`lfs13.1sd/`）；
- `tools/`（ISA 代码生成器与全形式差分工具）、`scripts/`、`tests/`、`docs/`、`examples/`；
- `tmp/`（统一临时目录 `TMPDIR=$WORKSPACE/tmp`）、`release/`（路径中性发布归档目录）与 `manifest/`（本地发布分卷清单目录）；
- 五目标动态用户态/系统态模拟器统一由 `scripts/build-qemu-unified.sh` 构建于 `build/host/qemu-11.2.0/` 并安装至 `vendor/qemu/bin/`；五目标静态用户态模拟器按完全对称布局产出于 `build/targets/<t>/host/qemu-static/qemu-<arch>`（同时在 `build/targets/linx64/host/qemu-system-gtk/` 保留兼容软链）；共享多目标宿主调试器 `gdb-multiarch` 位于 `out/targets/linx64/gdb/bin/`。

---

## 2. 目标环境契约变量（单一事实来源）

每个目标通过 [`config/targets/`](../config/targets) 下的 `target.env` 与 [`config/isa/`](../config/isa) 模块定义正交路径与三元组契约，由 [`scripts/00-env.sh`](../scripts/00-env.sh) 与 [`scripts/lfs/00-env.sh`](../scripts/lfs/00-env.sh) 统一加载（默认 `LFS_TARGET_NAME=linx64`）：

| 变量名 | 规范值（相对 `$WORKSPACE`） | 语义说明 |
|---|---|---|
| `TARGET_ROOT` | `build/targets/<t>` | 目标隔离构建根目录 |
| `LFS` | `$TARGET_ROOT/lfs` | 目标交叉工具链与根文件系统 sysroot |
| `LFS_SRC` | `$TARGET_ROOT/src` | LFS 阶段临时解包源码树（可随时清理重建） |
| `LFS_BUILD` | `$TARGET_ROOT/lfs-build` | LFS 各阶段中间构建树与镜像输出目录 |
| `LFS_STAMPS` | `$TARGET_ROOT/lfs-stamps` | 31 个阶段及 `chapter08/*.done` 生态包的幂等完成印章 |
| `TARGET_HOST_BUILD_ROOT` | `$TARGET_ROOT/host` | 目标专属宿主机侧工具构建目录 |
| `QEMU_BIN_DIR` | `build/host/qemu-11.2.0`（回退 `vendor/qemu/bin`） | 统一 QEMU 11.2.0 动态二进制目录 |
| `QEMU_USER` / `QEMU_SYSTEM` | `$QEMU_BIN_DIR/qemu-<arch>` / `qemu-system-<arch>` | 目标规范动态用户态与系统态模拟器路径 |
| `QEMU_USER_STATIC` | `build/targets/<t>/host/qemu-static/qemu-<arch>` | 目标规范静态链接用户态模拟器路径（供 `chroot`/`binfmt_misc` 使用） |
| `TARGET_OUT_ROOT` | `out/targets/<t>` | 目标专属宿主机侧导出产物目录 |
| `TARGET_SRC_ROOT` | `src/targets/<t>` | 目标专属源码工作树 |
| `TARGET_IMAGES_ROOT` | `images/targets/<t>` | 目标可启动镜像符号链接目录 |
| `TARGET_PATCH_DIR` | `patches/targets/<t>` | 目标专属补丁根目录 |
| `LFS_LOGS_DIR` | `logs/targets/<t>/lfs` | 31 阶段构建日志与 `results.tsv` |
| `TEST_LOGS_DIR` | `logs/targets/<t>/tests` | `run-test-logged.sh` 统一测试日志目录 |
| `TARGET_STAGES_FILE` | `config/targets/<t>/lfs-stages.tsv` | 目标 31 阶段编排清单 |

---

## 3. 补丁分层应用规则

在 `scripts/lfs/00-env.sh` 的 `lfs_apply_patches <component>` 中，所有目标遵循统一的确定性补丁叠加顺序：

1. **先应用目标专属补丁**：`$TARGET_PATCH_DIR/<component>/*.patch`（按字典序）；
2. **再应用跨架构公共补丁**：`$WORKSPACE/patches/common/<component>/*.patch`（按字典序）。

每个补丁执行前先通过 `patch -Np1 --dry-run` 正向检测；若已包含相同修改（反向 `--dry-run -R` 成立）则自动幂等跳过，否则立即报错终止，确保在全新解包与断点续跑两种场景下行为严格一致。

---

## 4. 自动化隔离与 ISA 配置门禁

每次运行 `make static-check`、`make targets-check`、`make isa-config-check` 或 `make env-check` 时，门禁脚本自动对五目标执行以下静态证明：

1. 五目标的 `LFS`、`LFS_SRC`、`LFS_BUILD`、`LFS_STAMPS`、`TARGET_HOST_BUILD_ROOT`、`TARGET_OUT_ROOT`、`TARGET_SRC_ROOT`、`TARGET_IMAGES_ROOT`、`LFS_LOGS_DIR`、`TEST_LOGS_DIR`、`TARGET_PATCH_DIR`、`TARGET_STAGES_FILE` **全部位于 `$WORKSPACE` 内部且两两互不重叠**；
2. 五目标的 `TARGET_TRIPLET` 两两唯一，且与 `config/components.lock`、各目标 `components.lock` 及 `config/isa/<isa>/toolchain.toml` 严格一致；
3. 各目标 `lfs-stages.tsv` 中的全部 31 个阶段均有对应的可执行阶段脚本；
4. `config/isa/<isa>/` 全部 TOML 键值、补丁引用、固件路径、指令清单与 L0–L4 评估检查表 Schema 合法且零悬空引用（`make isa-coverage` 进一步对运行态产物核验 **100%** 覆盖度）。
