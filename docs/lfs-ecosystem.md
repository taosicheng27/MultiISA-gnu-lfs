<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# LFS 13.1-systemd 生态全闭环、交叉 Perl/Python/libffi 与标准 `/etc` 规范说明（V1.2.0）

- **适用版本**：[`V1.2.0`](../VERSION)
- **核心入口**：[`config/lfs13.1-systemd-packages.tsv`](../config/lfs13.1-systemd-packages.tsv)、[`config/lfs13.1-systemd-probes.tsv`](../config/lfs13.1-systemd-probes.tsv)、[`scripts/lfs/chapter08-extra-packages.sh`](../scripts/lfs/chapter08-extra-packages.sh)、[`scripts/lfs/chapter08-perl-python.sh`](../scripts/lfs/chapter08-perl-python.sh)、[`scripts/lfs-completeness.py`](../scripts/lfs-completeness.py)、[`tests/test-lfs-ecosystem.sh`](../tests/test-lfs-ecosystem.sh)
- **完整度审计表**：[`lfs-completeness.md`](lfs-completeness.md)

---

## 1. 覆盖率与审计概览（有效包 100% 闭环）

以官方 **LFS 13.1-systemd** 软件包清单（共 87 个核心与用户态源码包，不含补丁与纯 HTML 文档包）为基准，`V1.2.0` 在基础系统栈之上完成了 **19 个生态包 + `libffi 3.8.0`（含 `linx64` 原生后端）+ 交叉 `Perl 5.44.0` + 交叉 `Python 3.14.7`（含 `_ctypes`）+ `autoconf`/`automake`/`libtool` + 7 个 Python 打包栈模块** 的五指令集全量交叉构建，将 `missing` 与 `blocked` 全部清零：

| 指标 | 当前达成（`V1.2.0`，五架构一致） |
|---|---|
| 官方 LFS 软件包已构建安装（`installed`） | **73 / 87**（含五架构统一 `linux-7.1.8`，另额外集成 `gdb-18.1` 与 `grub-2.14`） |
| 阻塞 / 缺失包数（`blocked` / `missing`） | **0 / 0**（`not-applicable` 为 SysV 启动脚本与可选测试框架共 14 项） |
| 总体覆盖率（`installed / 87`） | **83.9%** |
| **有效覆盖率（排除 `not-applicable` 14 项）** | **100.0%（73 / 73）** |
| 官方纯源码包 SHA-256 锁定登记数 | **76 个**（见 [`config/external-sources.tsv`](../config/external-sources.tsv)） |
| 客户机生态冒烟测试（`make lfs-ecosystem-test`） | **50 / 50 PASS** |

运行 `make lfs-completeness TARGET=<t>` 可对任意目标架构生成机器可读审计报告 `logs/lfs-completeness.{tsv,json}` 并同步校验 [`lfs-completeness.md`](lfs-completeness.md)。

---

## 2. 扩展 LFS 13.1-systemd 生态软件包清单

### 2.1 `chapter08-extra-packages.sh` 构建组件（20 个）

全部源码包按 [`config/external-sources.tsv`](../config/external-sources.tsv) 校验 64 位 SHA-256 后，按逐包印章（`$LFS_STAMPS/chapter08/<pkg>.done`）幂等交叉构建安装：

| 软件包 | 版本 | 功能定位 | 客户机自动化验收项 |
|---|---|---|---|
| `bc` | 7.0.3 | 任意精度数值计算器与构建脚本辅助 | `bc` 表达式 `2+2 == 4` |
| `bison` | 3.8.2 | GNU 语法分析器生成器（`yacc` 兼容） | `bison --version` |
| `bzip2` | 1.0.8 | Burrows-Wheeler 压缩库与工具（含 `libbz2.so.1.0` SONAME） | 压缩 / 解压字节级往返一致性 |
| `e2fsprogs` | 1.47.4 | `ext2/ext3/ext4` 文件系统工具（`e2fsck`/`mke2fs`/`debugfs`） | `e2fsck -V` / `mke2fs -V` |
| `elfutils` | 0.195 | ELF/DWARF 符号分析工具与 `libelf`/`libdw` 库 | `eu-readelf --version` 与库探针 |
| `flex` | 2.6.4 | 快速词法分析器生成器 | `flex --version` |
| `gdbm` | 1.26 | GNU `dbm` 键值数据库库与命令行工具 | `gdbmtool --version` |
| `gettext` | 1.0 | GNU 国际化与消息目录工具集（`gettext`/`msgfmt`） | `gettext --version` / `msgfmt --version` |
| `iana-etc` | 20260805 | IANA 官方协议与端口映射表（`/etc/protocols`、`/etc/services`） | 客户机协议/服务条目核验 |
| `less` | 704 | 终端分页阅读器 | `less --version` |
| `libffi` | 3.8.0 | 跨语言外部函数调用接口（`linx64` 新增块结构 ABI 后端） | C `ffi_call` + 结构体传参 + `ffi_closure` 回调 |
| `libpipeline` | 1.5.8 | 子进程管道编排 C 库 | `libpipeline.so` 动态库与头文件探针 |
| `lz4` | 1.10.0 | 高吞吐无损压缩库与工具 | 压缩 / 解压字节级往返一致性 |
| `mpdecimal` | 4.0.1 | IEEE 754 十进制浮点算术库（Python `_decimal` 前置依赖） | 动态库 `libmpdec.so` 探针 |
| `ninja` | 1.13.2 | 高速并行构建执行器 | `ninja --version` |
| `pkgconf` | 3.0.5 | 编译与链接元数据查询工具（提供 `pkg-config` 兼容入口） | `pkgconf --version` / `pkg-config --version` |
| `readline` | 8.3 | GNU 交互命令行编辑与历史库（`libreadline` / `libhistory`） | 动态库 `libreadline.so` 探针 |
| `sqlite` | 3.53.4 | 嵌入式关系型数据库引擎与 CLI | `sqlite3` 执行 `SELECT 40+2;` 返回 `42` |
| `tzdata` | 2026c | IANA 时区数据库（`/usr/share/zoneinfo` 与 `/etc/localtime`） | `UTC` 时区文件与符号链接核验 |
| `zstd` | 1.5.7 | Zstandard 实时压缩库与命令行工具 | 压缩 / 解压字节级往返一致性 |

### 2.2 `chapter08-perl-python.sh` 交叉语言运行时与打包工具栈（12 个）

脚本首先在 `build/host/cross-interpreters/{perl-5.44,python-3.14}` 按需构建跨目标复用的宿主机同版本引导解释器，随后为目标架构交叉构建：

| 软件包 | 版本 | 构建与适配要点 | 客户机自动化验收项 |
|---|---|---|---|
| `perl` | 5.44.0 | 叠加 `patches/common/perl/0001-cross-configure-run-try.patch`，通过 `qemu-user`（或目标 `ld-linux`）驱动 `Cross/run-adb` 探测，生成 PIE `perl` 与核心模块 | `perl -e` 算术与模块加载 |
| `python` | 3.14.7 | `--with-build-python` 交叉编译，启用共享 OpenSSL `_ssl`、SQLite、`_decimal` 与基于 `libffi` 的 **`_ctypes`**；自动清理庞大静态 `libpython3.14.a` 控制镜像体量 | `python3` 运行、`ctypes.CDLL("libc.so.6").strlen` 与 `CFUNCTYPE` 闭包回调 |
| `autoconf` / `automake` / `libtool` | 2.73 / 1.18.1 / 2.6.2 | 绑定目标 `/usr/bin/perl`；`libtool` 以目标交叉编译器构建 `libltdl.so`，杜绝宿主架构库混入 | `autoconf --version`、`automake --version`、`libtool --version` |
| `flit_core` / `packaging` / `wheel` / `jinja2` / `setuptools` / `markupsafe` / `meson` | 4.0.2 / 26.3 / 0.48.0 / 3.1.6 / 84.0.0 / 3.0.3 / 1.12.0 | 纯源码离线 `--no-index --no-build-isolation` 安装至目标 `site-packages`，改写脚本 shebang 为 `/usr/bin/python3` | `python3 -c "import ..."` 全模块导入与 `meson --version` |

---

## 3. `libffi 3.8.0` `linx64` 架构后端与关键交叉适配

- **`libffi` `linx64` 端口（[`patches/targets/linx64/libffi/0001-linx-port.patch`](../patches/targets/linx64/libffi/0001-linx-port.patch)）**：
  - 严格对齐 [`linx64-elf-abi.md`](psabi/linx64-elf-abi.md)：前 8 个标量/指针参数经 `a0–a7` 传递，溢出参数走 8B 栈槽；所有 `struct`/`union` 参数采用不可见引用传递（byref），聚合返回走隐藏 `sret`；变参函数完整参数表按自然大小与对齐压栈，栈保持 16B 对齐；
  - 使用块结构汇编指令（`C.BSTART.STD`、`c.setc.tgt` + `BSTART.ICALL`、`C.BSTART.STD RET`）实现 `ffi_call_asm` 与 `ffi_closure_asm`，并提供 48 字节运行时闭包 trampoline（`addtpc 0` 定位闭包描述符 + `C.BSTART.STD IND` 间接块跳转）。
- **QEMU 11.2.0 窄位宽 `CLZ` 指令修正（`0007-linx-clz-field-width.patch`）**：修复 TCG 对 `<64` 位宽操作数按 64 位计算前导零导致 32 位 `__builtin_clz` 偏大 32 的问题，保障目标端 Python `int.to_bytes` 等大整数运算精确无误。
- **`ncurses` `.pc` 标志净化与 `ninja` 交叉构建**：在 `chapter06-ncurses.sh` 与 `rootfs-fix.sh` 中清除 `pkg-config` `Libs:` 中误带入的 `-pie`；`ninja` 通过 `python3 configure.py` 生成构建图后由宿主 `ninja` 驱动交叉编译器链接目标二进制。

---

## 4. 标准 `/etc` 系统配置对齐

`scripts/lfs/rootfs-fix.sh` 对五指令集根文件系统统一固化符合 LFS 13.1-systemd 规范的 `/etc/lfs-release`、`/etc/os-release`、`/etc/shells`、`/etc/ld.so.conf`、`/etc/profile`、`/etc/inputrc`、`/etc/localtime -> /usr/share/zoneinfo/UTC`、`/etc/protocols`、`/etc/services` 以及 `systemd-networkd` / `systemd-resolved` 网络配置。
