<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 安全策略（Security Policy）

## 支持版本

| 版本 | 支持状态 |
|---|---|
| `V1.2.0`（当前最新公开发布版） | 支持 |
| `V1.1.0`（五架构统一 Linux 7.1.8 基线版） | 仅关键合规与安全修复 |
| `V1.0.0`（五架构 L4 首个正式版） | 仅关键合规与安全修复 |
| `V0.7.0`（历史单架构基线版） | 仅关键合规与安全修复 |
| 未打标签开发分支 | 不支持 |

## 报告安全问题

请通过以下任一私密方式报告安全问题，**切勿通过公开 Issue 披露未修复漏洞**：

- 邮件：`taosicheng2001@gmail.com`
- 仓库托管平台的 **GitHub Private Vulnerability Reporting** 私密报告渠道

报告建议包含：

- 受影响版本或 Commit SHA、涉及的目标架构（`linx64` / `x86_64` / `aarch64` / `riscv64` / `loongarch64`）、最小复现步骤与潜在影响范围；
- 最小化日志或命令输出（**提交前请务必移除任何个人主机路径、用户名或私有凭据**）；
- 如适用，建议的修复方向。

我们会在确认后尽快评估并发布修复补丁，相关变更将同步记录至 [`CHANGELOG.md`](CHANGELOG.md)。

## 安全边界与关注范围

本项目是五指令集纯源码引导、交叉工具链构建、LFS 13.1-systemd 系统封装与发布打包基础设施，安全关注范围包括：

- [`bootstrap.sh`](bootstrap.sh)、[`scripts/bootstrap/00-fetch-sources.sh`](scripts/bootstrap/00-fetch-sources.sh) 与 [`scripts/fetch-external.sh`](scripts/fetch-external.sh) 的 64 位 SHA-256 / 40 位 Git Commit 校验及 `ALLOW_NETWORK=1` 门禁是否可被绕过；
- [`config/external-sources.tsv`](config/external-sources.tsv) 与 [`config/upstream-repos.tsv`](config/upstream-repos.tsv) 的下载源完整性校验；
- [`scripts/check-policy.sh`](scripts/check-policy.sh) 静态合规门禁与 [`scripts/make-release.sh`](scripts/make-release.sh) 归档路径泄漏审计是否完备；
- 构建脚本对输入源码/补丁的路径边界、无特权命名空间 `chroot` 隔离与 `$WORKSPACE/tmp` 临时目录隔离。

以下情况通常不在本仓库安全范围内：上游 GNU（Binutils/GCC/glibc/GDB/GRUB）、Linux 内核、LLVM、QEMU、TianoCore EDK2、OpenSBI、SeaBIOS、musl、systemd 等项目自身的通用漏洞（请直接向对应上游社区报告），或客户机测试镜像中仅用于本地离线回归测试的默认串口演示口令（`root` / `linx`，切勿将默认测试镜像直接暴露于公网生产环境）。
