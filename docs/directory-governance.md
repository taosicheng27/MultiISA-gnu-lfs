<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 五指令集目录治理与隔离规范（V1.0.0）

- **适用版本**：[`V1.0.0`](../VERSION)
- **校验入口**：[`scripts/check-targets.sh`](../scripts/check-targets.sh)（`make targets-check` / `make static-check`）
- **配套参考**：[工作区目录布局与清理治理](workspace-layout.md)、[符合性矩阵](conformance-matrix.md)

`MultiISA-gnu-lfs` 对全部五个 64 位目标指令集（`linx64`、`x86_64`、`aarch64`、`riscv64`、`loongarch64`）实施**对称隔离目录模型**，消除任何单架构硬编码路径或跨架构目录污染。

---

## 1. 对称多目标隔离布局

```text
config/targets/<t>/{target.env,components.lock,lfs-stages.tsv}
patches/bootstrap/{llvm,musl}/               # 引导底座源码补丁
patches/common/{gcc,glibc,systemd}/          # 五目标共享交叉构建补丁
patches/targets/<t>/<component>/             # 目标架构专属补丁（主流四架构为 0 补丁）
build/targets/<t>/{lfs,src,lfs-build,lfs-stamps}/
build/targets/<t>/host/                      # 目标专属宿主侧辅助构建树（如 gcc-linx / qemu-static / grub-efi）
logs/targets/<t>/{lfs,tests}/
out/targets/<t>/{binutils,gdb,gdbserver,gdb-target,kernel}/
src/targets/<t>/                             # 目标专属已打补丁源码工作树
images/targets/<t>/lfs-<t>.img               # 4 GiB ext4 根文件系统镜像软链（linx64 为 lfs-linx.img）
images/targets/<t>/lfs-<t>-disk.img          # L4 独立分区启动磁盘镜像软链（linx64 为 lfs-linx-disk.img）
```

**跨架构全局共享目录（不按目标重复拆分）**：
- `vendor/`（只读基础依赖与 61 个官方纯源码包池：`llvm/`、`qemu/`、`firmware/`、`isa/`、`kernel/`、`musl/`、`hello/`、`lfs13.1sd/`）；
- `tools/`（ISA 代码生成器与全形式差分工具）、`scripts/`、`tests/`、`docs/`、`examples/`；
- `tmp/`（统一临时目录 `TMPDIR=$WORKSPACE/tmp`）、`release/`（路径中性发布归档目录）与 `manifest/`（本地发布分卷清单目录）；
- 宿主机共享静态用户态模拟器统一产出于 `build/targets/linx64/host/qemu-static/`（含 `qemu-{linx64,aarch64-static,riscv64-static,loongarch64-static}`），共享 QEMU 补丁源码树位于 `src/targets/linx64/qemu-linx/`，共享多目标宿主调试器 `gdb-multiarch` 位于 `out/targets/linx64/gdb/bin/`。

---

## 2. 目标环境契约变量（单一事实来源）

每个目标通过 [`config/targets/`](../config/targets) 下的 `target.env` 定义正交路径与三元组契约，由 [`scripts/00-env.sh`](../scripts/00-env.sh) 与 [`scripts/lfs/00-env.sh`](../scripts/lfs/00-env.sh) 统一加载（默认 `LFS_TARGET_NAME=linx64`）：

| 变量名 | 规范值（相对 `$WORKSPACE`） | 语义说明 |
|---|---|---|
| `TARGET_ROOT` | `build/targets/<t>` | 目标隔离构建根目录 |
| `LFS` | `$TARGET_ROOT/lfs` | 目标交叉工具链与根文件系统 sysroot |
| `LFS_SRC` | `$TARGET_ROOT/src` | LFS 阶段临时解包源码树（可随时清理重建） |
| `LFS_BUILD` | `$TARGET_ROOT/lfs-build` | LFS 各阶段中间构建树与镜像输出目录 |
| `LFS_STAMPS` | `$TARGET_ROOT/lfs-stamps` | 31 个阶段的幂等完成印章（`<stage>.done`） |
| `TARGET_HOST_BUILD_ROOT` | `$TARGET_ROOT/host` | 目标专属宿主机侧工具构建目录 |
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

## 4. 自动化隔离门禁（`scripts/check-targets.sh`）

每次运行 `make static-check`、`make targets-check` 或 `make env-check` 时，门禁脚本自动对五目标执行以下静态证明：

1. 五目标的 `LFS`、`LFS_SRC`、`LFS_BUILD`、`LFS_STAMPS`、`TARGET_HOST_BUILD_ROOT`、`TARGET_OUT_ROOT`、`TARGET_SRC_ROOT`、`TARGET_IMAGES_ROOT`、`LFS_LOGS_DIR`、`TEST_LOGS_DIR`、`TARGET_PATCH_DIR`、`TARGET_STAGES_FILE` **全部位于 `$WORKSPACE` 内部且两两互不重叠**；
2. 五目标的 `TARGET_TRIPLET` 两两唯一，且与 `config/components.lock` 及各目标 `components.lock` 严格一致；
3. 各目标 `lfs-stages.tsv` 中的全部 31 个阶段均有对应的可执行阶段脚本；
4. 符合性声明字段 `TARGET_CONFORMANCE`（五目标均为 `L4`）与目标锁一致。
