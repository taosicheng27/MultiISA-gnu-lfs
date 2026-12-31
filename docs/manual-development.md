<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 手工源码开发调试模式说明（`MANUAL_DEV=1`，可选）

- **适用版本**：[`V1.2.0`](../VERSION)
- **默认生产模式**：`MANUAL_DEV=0`（100% 从 `vendor/lfs13.1sd/` 官方原版源码压缩包解包，并自动按序应用 `patches/targets/<target>/` 与 `patches/common/` 规范化补丁栈）

在编译器后端、C 标准库、GDB 调试器或 QEMU 模拟器的高频迭代调试期，开发者可显式开启 `MANUAL_DEV=1`，直接基于 `$WORKSPACE/src/targets/<target>/` 下手工修改的组件源码树进行增量编译，并在验证收敛后将其导出为标准 `git format-patch` 补丁写回 `patches/`。

---

## 1. 工作区源码树约定

`src/` 已在 [`.gitignore`](../.gitignore) 中忽略，不纳入版本库跟踪：

```text
$WORKSPACE/
├── config/                     # versions.env（默认 MANUAL_DEV=0）与 targets/<t>/target.env
├── patches/                    # 唯一入库补丁源（bootstrap / common / targets/<t>）
├── src/targets/<t>/            # gitignored：手工开发调试源码树（如 binutils-2.47 / gcc-16.2.0 / gdb-18.1 / qemu-11.2.0）
├── build/targets/<t>/          # gitignored：目标交叉工具链、阶段构建树与宿主侧构建目录
├── out/targets/<t>/            # gitignored：宿主侧独立构建输出（binutils / gdb / gdbserver / kernel）
├── logs/                       # gitignored：统一构建与回归测试日志
└── tmp/                        # gitignored：统一临时工作目录（TMPDIR=$WORKSPACE/tmp）
```

---

## 2. `MANUAL_DEV=1` 行为差异

当环境变量显式设置为 `export MANUAL_DEV=1` 时：

1. **宿主侧独立构建脚本**（`scripts/build-binutils.sh`、`scripts/build-gcc.sh`、`scripts/build-gdb*.sh`、`scripts/build-qemu-static.sh`）：跳过补丁重复应用与 `tools/gen_linx_binutils.py` 自动覆盖生成，直接编译 `$WORKSPACE/src/targets/linx64/` 下的工作源码树；
2. **LFS 阶段构建**（`scripts/lfs/00-env.sh` 中的 `extract_tarball`）：若 `$WORKSPACE/src/targets/<t>/<package>` 存在，则优先复制该手工源码树并跳过对应阶段的自动补丁应用；未放置在 `src/` 下的其余常规 LFS 软件包仍从 `vendor/lfs13.1sd/` 官方压缩包解包构建。

---

## 3. 从手工调试收敛至规范化补丁的标准闭环

完成手工调试并通过回归套件后，**必须切回 `MANUAL_DEV=0` 验证纯源码+补丁可重现性**：

```bash
cd "$WORKSPACE"

# 1. 在手工源码树内以干净上游版本为基提交原子改动并生成标准 DCO 补丁
git -C src/targets/linx64/gcc-16.2.0 format-patch --stdout -1 \
  > patches/targets/linx64/gcc/0004-linx-your-change.patch

# 2. 切回默认官方源码+补丁模式（MANUAL_DEV=0）做干跑与回归验证
unset MANUAL_DEV
make static-check
make binutils-test gcc-test gdb-test
```
