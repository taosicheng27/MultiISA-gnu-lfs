<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# LFS 13.1-systemd 生态扩展与标准 `/etc` 规范说明（V1.1.0）

- **适用版本**：[`V1.1.0`](../VERSION)
- **核心入口**：[`config/lfs13.1-systemd-packages.tsv`](../config/lfs13.1-systemd-packages.tsv)、[`config/lfs13.1-systemd-probes.tsv`](../config/lfs13.1-systemd-probes.tsv)、[`scripts/lfs/chapter08-extra-packages.sh`](../scripts/lfs/chapter08-extra-packages.sh)、[`scripts/lfs-completeness.py`](../scripts/lfs-completeness.py)、[`tests/test-lfs-ecosystem.sh`](../tests/test-lfs-ecosystem.sh)
- **完整度审计表**：[`lfs-completeness.md`](lfs-completeness.md)

---

## 1. 覆盖率与审计概览

以官方 **LFS 13.1-systemd** 软件包清单（共 87 个核心与用户态源码包，不含补丁与纯 HTML 文档包）为基准，工程在基础系统栈之上扩展了 15 个官方生态包、完备的标准 `/etc` 系统配置及自动化探针审计：

| 指标 | 当前达成（`V1.1.0`） |
|---|---|
| 官方 LFS 软件包已构建安装（`installed`） | **56 / 87**（含五架构统一 `linux-7.1.8`，另额外集成 `gdb-18.1` 全栈调试器） |
| 总体覆盖率（`installed / 87`） | **64.4%** |
| 有效覆盖率（排除 `not-applicable` 14 项） | **76.7%**（56 / 73） |
| 官方纯源码包 SHA-256 锁定登记数 | **61 个**（见 [`config/external-sources.tsv`](../config/external-sources.tsv)） |
| 客户机生态冒烟测试（`make lfs-ecosystem-test`） | **26 / 26 PASS** |

运行 `make lfs-completeness TARGET=<t>` 可对指定目标生成机器可读审计报告 `logs/lfs-completeness.{tsv,json}` 并同步校验 [`lfs-completeness.md`](lfs-completeness.md)。

---

## 2. 扩展 LFS 13.1-systemd 生态软件包清单（15 个）

全部源码包按 [`config/external-sources.tsv`](../config/external-sources.tsv) 校验 64 位 SHA-256 后，由 `scripts/lfs/chapter08-extra-packages.sh` 按逐包印章（`$LFS_STAMPS/chapter08/<pkg>.done`）幂等交叉构建安装：

| 软件包 | 版本 | 功能定位 | 客户机自动化验收项 |
|---|---|---|---|
| `bc` | 7.0.3 | 任意精度数值计算器与构建脚本辅助 | `bc` 表达式 `2+2 == 4` |
| `bison` | 3.8.2 | GNU 语法分析器生成器（`yacc` 兼容） | `bison --version` |
| `bzip2` | 1.0.8 | Burrows-Wheeler 压缩库与命令行工具 | 压缩 / 解压字节级往返一致性 |
| `e2fsprogs` | 1.47.4 | `ext2/ext3/ext4` 文件系统工具（`e2fsck`/`mke2fs`/`debugfs`） | `e2fsck -V` / `mke2fs -V` |
| `flex` | 2.6.4 | 快速词法分析器生成器 | `flex --version` |
| `gdbm` | 1.26 | GNU `dbm` 键值数据库库与命令行工具 | `gdbmtool --version` |
| `iana-etc` | 20260805 | IANA 官方协议与端口映射表（`/etc/protocols`、`/etc/services`） | 客户机协议/服务条目核验 |
| `less` | 704 | 终端分页阅读器 | `less --version` |
| `lz4` | 1.10.0 | 高吞吐无损压缩库与工具 | 压缩 / 解压字节级往返一致性 |
| `mpdecimal` | 4.0.1 | IEEE 754 十进制浮点算术库（Python `_decimal` 前置依赖） | 动态库 `libmpdec.so` 探针 |
| `pkgconf` | 3.0.5 | 编译与链接元数据查询工具（提供 `pkg-config` 兼容入口） | `pkgconf --version` / `pkg-config --version` |
| `readline` | 8.3 | GNU 交互命令行编辑与历史库（`libreadline` / `libhistory`） | 动态库 `libreadline.so` 探针 |
| `sqlite` | 3.53.4 | 嵌入式关系型数据库引擎与 CLI | `sqlite3` 执行 `SELECT 40+2;` 返回 `42` |
| `tzdata` | 2026c | IANA 时区数据库（`/usr/share/zoneinfo` 与 `/etc/localtime`） | `UTC` 时区文件与符号链接核验 |
| `zstd` | 1.5.7 | Zstandard 实时压缩库与命令行工具 | 压缩 / 解压字节级往返一致性 |

---

## 3. 标准 `/etc` 系统配置对齐

`scripts/lfs/rootfs-fix.sh` 对五指令集根文件系统统一固化以下符合 LFS 13.1-systemd 规范的配置文件：

- `/etc/lfs-release`（`13.1-systemd`）、`/etc/os-release`、`/usr/lib/os-release` 与 `/etc/issue`；
- `/etc/shells`（登记 `/bin/sh` 与 `/bin/bash`）；
- `/etc/ld.so.conf` 与 `/etc/ld.so.conf.d/` 动态链接器搜索路径配置；
- `/etc/profile`、`/etc/profile.d/` 与 `/etc/inputrc`（GNU Readline 键绑定规范）；
- `/etc/localtime -> /usr/share/zoneinfo/UTC` 时区链接及 `iana-etc` 完整 `/etc/protocols`、`/etc/services`；
- `systemd-networkd`（`10-eth0.network` / `10-lo.network`）与 `systemd-resolved` DNS stub 配置。

---

## 4. 关键交叉编译适配要点

- **`bc`**：GCC 16 默认 C23 模式下 `stdbool.h` 与内部宏存在命名冲突，构建时显式传入 `-std=gnu11`，宿主机侧代码生成器 `strgen` 指定宿主 `CC=gcc` 编译；
- **`flex`**：交叉 `configure` 时显式注入 `ac_cv_func_malloc_0_nonnull=yes` 与 `ac_cv_func_realloc_0_nonnull=yes`，避免宿主侧构建阶段 `stage1flex` 误引用 `rpl_malloc`；
- **`readline` / `sqlite` / `mpdecimal`**：构建共享库时清空可执行文件专用的 `-pie` `LDFLAGS`，并为 `readline` 显式链接 `SHLIB_LIBS="-lncursesw -ltinfo"`；
- **`sqlite`**：将其 `autosetup/autosetup-config.sub` 同步为支持五架构（含 `linx64`）的 `config.sub`；
- **`e2fsprogs`**：其安装的静态库默认权限为 `0444`，`scripts/lfs/rootfs-stage.sh` 在剥离调试符号前自动临时赋予写权限并在 `strip --strip-debug` 后恢复只读权限。

---

## 5. 当前技术阻塞与后续扩展边界

- **`blocked`（13 项）**：`libffi 3.8.0` 尚无上游 `linx64` 调用约定汇编端口；`perl 5.44.0` 与 `Python 3.14.7`（及依赖目标端 Python/Perl 解释器的 `autoconf`/`automake`/`libtool`/`meson`/`flit_core`/`setuptools`/`wheel`/`jinja2`/`markupsafe`/`packaging`）在交叉构建时要求宿主机提供同主次版本的构建解释器与目标端 `config.sh` 架构描述（官方源码包均已锁定登记于 `config/external-sources.tsv`）；
- **`missing`（4 项）**：`elfutils`、`gettext`、`libpipeline`、`ninja` 为可选增强组件，留作后续版本迭代扩展。
