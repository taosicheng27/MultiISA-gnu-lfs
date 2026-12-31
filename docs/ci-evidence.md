<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 五目标矩阵 CI 与证据链校验说明（V1.2.0）

- **适用版本**：[`V1.2.0`](../VERSION)
- **核心入口**：[`scripts/ci.sh`](../scripts/ci.sh)、[`scripts/verify-evidence.py`](../scripts/verify-evidence.py)、[`scripts/isa_coverage.py`](../scripts/isa_coverage.py)、[`Makefile`](../Makefile)
- **配套参考**：[符合性矩阵](conformance-matrix.md)、[重新编译与全量测试调用树](rebuild-test-process.md)、[发布包制作与还原](release.md)

---

## 1. Make 入口

```bash
# 离线静态策略、资产、五目标隔离与五架构 ISA 配置门禁（与 GitHub Actions CI 一致）
make static-check

# 快速 CI：策略 + 五目标 ch05 冒烟/固件探针 + linx64 用户态回归 + 发布包校验 + 证据校验 + 矩阵
make ci-quick TARGETS="x86_64 aarch64 riscv64 loongarch64 linx64"

# 完整 CI（默认 linx64；可通过 TARGETS 指定多目标）：含 systemd-boot / gdbserver 系统态回归
make ci TARGETS="x86_64 aarch64 riscv64 loongarch64 linx64"

# 五目标全栈矩阵 CI：ch05 + systemd-boot + gdbserver + L4 独立磁盘阶段 + 证据链校验 + 5×L4 矩阵
make ci-matrix

# 单独校验 L4 证据链（镜像/内核 SHA-256、软链、31 阶段印章、日志断言与时间戳顺序）与 ISA 覆盖度
make verify-evidence
make isa-coverage

# LFS 13.1-systemd 87 包完整度审计（73/73 有效覆盖）与 50 项客户机全生态冒烟
make lfs-completeness TARGET=linx64
make lfs-ecosystem-test TARGET=linx64

# 校验 release/ 下的模块化引导依赖包或分卷发布包
make release-verify
```

---

## 2. CI 环境变量开关

| 变量 | 默认值 | 说明 |
|---|---|---|
| `TARGETS` | `linx64`（`ci-matrix` 默认五目标） | 空格或逗号分隔的目标架构列表 |
| `CI_BOOT` | `1` | 对每目标运行 `test-systemd-boot.sh`（`linx64` 额外运行 `kernel-selftests`、`attempt_merge` 与 `lfs-ecosystem`） |
| `CI_GDB` | `1` | 对每目标运行 `test-gdbserver.sh`（`linx64` 自动按需构建 `gdbserver`） |
| `CI_L4` | `0`（`ci-matrix` 为 `1`） | 对每目标调用 `chapter11-diskboot` L4 阶段（已存在印章时幂等跳过） |
| `CI_L4_FORCE` | `0` | 与 `CI_L4=1` 配合强制重建 L4 独立根盘镜像与 `L4.done` 证据 |
| `CI_CHROOT` | `1` | 运行 `linx64` 无特权 `binfmt_misc + chroot` 动态回归（9 项，含原生 GDB/Vim/C++ STL） |
| `CI_REBOOT_LOOPS` | `0` | `linx64` 连续冷启动循环次数（长稳测试可设为 `2` 或更高） |
| `CI_RETRY` / `CI_RETRY_DELAY` | `1` / `5` | 单项测试失败后的自动重试次数与间隔秒数 |
| `CI_WRITE_MATRIX` | `1` | 是否更新并校验 [`docs/conformance-matrix.md`](conformance-matrix.md) |
| `CI_SUMMARY_TSV` / `CI_SUMMARY_JSON` | `$LOGS_ROOT/ci-summary.{tsv,json}` | 机器可读 CI 汇总输出路径 |

---

## 3. L4 证据链密码学核验（`scripts/verify-evidence.py`）

对每个目标架构逐项核验以下 7 类不变式：

1. `build/targets/<t>/L4.done` 存在且 `result: PASS`；
2. `L4.done` 记录的 `disk_image`、`rootfs_image`、`kernel`（或 `kernel_elf`）及 `disk_rootfs_copy_sha256` 与磁盘实际文件的 64 位 SHA-256 完全一致；
3. `images/targets/<t>/lfs-*-disk.img` 符号链接存在且精确解析至该目标 L4 根盘镜像；
4. `config/targets/<t>/lfs-stages.tsv` 登记的 31 个构建阶段全部为 `done` 且 `lfs-stamps/*.done` 齐全；
5. `logs/targets/<t>/lfs/chapter11-diskboot-{firmware,boot,boot.clean}.log` 存在且包含完整客户机根盘断言（`CMDLINE` 含 `root=/dev/vda2`、`ROOT_SRC`、`ROOT_FSTYPE=ext4`、`SYSTEM_STATE=running`、`VDA2_PART=1`、`DISKBOOT_CHECK_DONE`），无内核 Oops / panic；
6. `logs/targets/<t>/tests/test-systemd-boot.log` 与 `test-gdbserver.log` 均为 `0 failed`；
7. 时间戳因果顺序自洽（`L4.done` 不早于底层镜像产物，阶段印章不早于 `L4.done`）。

输出机器可读证据报告：`logs/evidence-verify.{tsv,json}`。

---

## 4. 并发隔离与注意事项

- 所有 QEMU 系统态测试与阶段启动冒烟均通过 [`scripts/qemu-test-lock.sh`](../scripts/qemu-test-lock.sh) 的工作区级可重入 `flock`（`$TMP_ROOT/qemu-system-test.lock`）自动串行化，并配合 [`scripts/qemu-boot-retry.sh`](../scripts/qemu-boot-retry.sh) 对冷启动进行有界重试与 Oops 拦截，防止并行任务争抢资源或偶发瞬态停顿影响确定性验收。
- 当使用 `CI_L4=1 CI_L4_FORCE=1` 强制重跑 L4 阶段后，目标根盘镜像与 `L4.done` 的 SHA-256 会随之刷新；若此前已在 `release/` 生成分卷发布包，请同步重新执行 `make release && make release-verify` 刷新发布清单。
