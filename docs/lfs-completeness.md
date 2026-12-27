<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# LFS 13.1-systemd 包完整度矩阵

> 生成时间：2026-12-26T17:47:23Z；目标：`linx64`；由 `scripts/lfs-completeness.py --write` 生成。

## 汇总

| 状态 | 数量 | 说明 |
|---|---:|---|
| installed | 56 | 已构建并验证 artifact 探针（含扩展生态 15 包） |
| blocked | 13 | 有明确技术阻塞（libffi 无 Linx 端口、Perl/Python 交叉构建前置） |
| missing | 4 | 尚未引入/构建（后续补齐） |
| not-applicable | 14 | linx64 systemd/串口平台不适用或文档裁剪 |
| **合计** | **87** | 官方 LFS 13.1-systemd 包列表（不含 patch/docs） |

- 总体覆盖率：**64.4%**（56/87）
- 有效覆盖率（排除 not-applicable）：**76.7%**（56/73）
- 项目额外包：`gdb-18.1`（host gdb-multiarch + target gdb/gdbserver；不在 LFS 基础包列表）。
- 扩展生态 15 包：bc, bison, bzip2, e2fsprogs, flex, gdbm, iana-etc, less, lz4, mpdecimal, pkgconf, readline, sqlite, tzdata, zstd。

## 阻塞/缺失明细

| package | version | status | source | note |
|---|---|---|---|---|
| autoconf | 2.73 | blocked | no | Perl 脚本，依赖目标 Perl 运行时 |
| automake | 1.18.1 | blocked | no | Perl 脚本，依赖目标 Perl 运行时 |
| elfutils | 0.195 | missing | no | 未构建；可选 ELF/DWARF 调试工具（依赖 zlib/bzip2/xz/zstd） |
| flit_core | 4.0.2 | blocked | no | Python 打包引导，依赖 Python 解释器 |
| gettext | 1.0 | missing | no | 未构建；i18n 工具与运行时（后续补齐） |
| jinja2 | 3.1.6 | blocked | no | Python 包，依赖 Python 解释器 |
| libffi | 3.8.0 | blocked | yes | libffi 3.8.0 上游拒绝 linx64（无 Linx FFI 后端；源码已登记） |
| libpipeline | 1.5.8 | missing | no | 未构建；man-db 依赖（man-db 未启用） |
| libtool | 2.6.2 | blocked | no | Perl 脚本，依赖目标 Perl 运行时 |
| markupsafe | 3.0.3 | blocked | no | Python 包，依赖 Python 解释器 |
| meson | 1.12.0 | blocked | no | Python 构建工具，依赖 Python 解释器 |
| ninja | 1.13.2 | missing | no | 未构建；C++ 构建工具（可选） |
| packaging | 26.3 | blocked | no | Python 包，依赖 Python 解释器 |
| perl | 5.44.0 | blocked | yes | 交叉构建需同版本宿主 perl 5.44.0 + Linx config.sh；源码已登记 |
| python | 3.14.7 | blocked | yes | 交叉构建需宿主机提供同主次版本构建解释器（--with-build-python=3.14）；源码已登记 |
| setuptools | 84.0.0 | blocked | no | Python 包，依赖 Python 解释器 |
| wheel | 0.48.0 | blocked | no | Python 包，依赖 Python 解释器 |

## 已安装包探针

| package | version | artifact | source |
|---|---|---|---|
| acl | 2.4.0 | OK | OK |
| attr | 2.6.0 | OK | OK |
| bash | 5.3 | OK | OK |
| bc | 7.0.3 | OK | OK |
| binutils | 2.47 | OK | OK |
| bison | 3.8.2 | OK | OK |
| bzip2 | 1.0.8 | OK | OK |
| coreutils | 9.11 | OK | OK |
| dbus | 1.16.2 | OK | OK |
| diffutils | 3.12 | OK | OK |
| e2fsprogs | 1.47.4 | OK | OK |
| expat | 2.8.3 | OK | OK |
| file | 5.48 | OK | OK |
| findutils | 4.11.0 | OK | OK |
| flex | 2.6.4 | OK | OK |
| gawk | 5.4.1 | OK | OK |
| gcc | 16.2.0 | OK | OK |
| gdbm | 1.26 | OK | OK |
| glibc | 2.44 | OK | OK |
| gmp | 6.3.0 | OK | OK |
| gperf | 3.3 | OK | OK |
| grep | 3.12 | OK | OK |
| gzip | 1.14 | OK | OK |
| iana-etc | 20260805 | OK | OK |
| inetutils | 2.8 | OK | OK |
| iproute2 | 7.1.0 | OK | OK |
| kmod | 34.2 | OK | OK |
| less | 704 | OK | OK |
| libcap | 2.78 | OK | OK |
| libxcrypt | 4.5.2 | OK | OK |
| linux | 7.1.8 | OK | OK |
| lz4 | 1.10.0 | OK | OK |
| m4 | 1.4.21 | OK | OK |
| make | 4.4.1 | OK | OK |
| mpc | 1.4.1 | OK | OK |
| mpdecimal | 4.0.1 | OK | OK |
| mpfr | 4.2.2 | OK | OK |
| ncurses | 6.6 | OK | OK |
| openssl | 4.0.1 | OK | OK |
| patch | 2.8 | OK | OK |
| pcre2 | 10.47 | OK | OK |
| pkgconf | 3.0.5 | OK | OK |
| procps-ng | 4.0.7 | OK | OK |
| psmisc | 23.7 | OK | OK |
| readline | 8.3 | OK | OK |
| sed | 4.10 | OK | OK |
| shadow | 4.20.2 | OK | OK |
| sqlite | 3.53.4 | OK | OK |
| systemd | 261.2 | OK | OK |
| tar | 1.35 | OK | OK |
| tzdata | 2026c | OK | OK |
| util-linux | 2.42.2 | OK | OK |
| vim | 9.2.1025 | OK | OK |
| xz | 5.8.3 | OK | OK |
| zlib | 1.3.2 | OK | OK |
| zstd | 1.5.7 | OK | OK |

## 说明

- `installed` 的 artifact 探针检查 `$LFS`（目标 rootfs）与 host 构建产物；源 tarball 检查 `vendor/lfs13.1sd/`。
- 联网获取的新增源码已逐条登记 `config/external-sources.tsv` 并核对 sha256（`make env-check`）。
- `blocked` 中 Python/Perl 源码已登记在工作区；后续阶段补齐宿主同版本构建 Python/Perl 与 Linx 适配后可继续提升覆盖率。
