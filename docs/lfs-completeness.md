<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# LFS 13.1-systemd 包完整度矩阵

> 生成时间：2026-12-29T12:44:50Z；目标：`linx64`；由 `scripts/lfs-completeness.py --write` 生成。

## 汇总

| 状态 | 数量 | 说明 |
|---|---:|---|
| installed | 73 | 已构建并验证 artifact 探针（含扩展生态 19 包及 Perl/Python/打包工具栈） |
| blocked | 0 | 有明确技术阻塞（libffi 无 Linx 端口、Perl/Python 交叉构建前置） |
| missing | 0 | 尚未引入/构建（后续补齐） |
| not-applicable | 14 | linx64 systemd/串口平台不适用或文档裁剪 |
| **合计** | **87** | 官方 LFS 13.1-systemd 包列表（不含 patch/docs） |

- 总体覆盖率：**83.9%**（73/87）
- 有效覆盖率（排除 not-applicable）：**100.0%**（73/73）
- 项目额外包：`gdb-18.1`（host gdb-multiarch + target gdb/gdbserver；不在 LFS 基础包列表）。
- 扩展生态与解释器构建栈：bc, bison, bzip2, e2fsprogs, elfutils, flex, gdbm, gettext, iana-etc, less, libffi, libpipeline, lz4, mpdecimal, ninja, pkgconf, readline, sqlite, tzdata, zstd, perl, python, autoconf, automake, libtool, flit_core, packaging, wheel, jinja2, setuptools, markupsafe, meson。

## 阻塞/缺失明细

| package | version | status | source | note |
|---|---|---|---|---|

## 已安装包探针

| package | version | artifact | source |
|---|---|---|---|
| acl | 2.4.0 | OK | OK |
| attr | 2.6.0 | OK | OK |
| autoconf | 2.73 | OK | OK |
| automake | 1.18.1 | OK | OK |
| bash | 5.3 | OK | OK |
| bc | 7.0.3 | OK | OK |
| binutils | 2.47 | OK | OK |
| bison | 3.8.2 | OK | OK |
| bzip2 | 1.0.8 | OK | OK |
| coreutils | 9.11 | OK | OK |
| dbus | 1.16.2 | OK | OK |
| diffutils | 3.12 | OK | OK |
| e2fsprogs | 1.47.4 | OK | OK |
| elfutils | 0.195 | OK | OK |
| expat | 2.8.3 | OK | OK |
| file | 5.48 | OK | OK |
| findutils | 4.11.0 | OK | OK |
| flex | 2.6.4 | OK | OK |
| flit_core | 4.0.2 | OK | OK |
| gawk | 5.4.1 | OK | OK |
| gcc | 16.2.0 | OK | OK |
| gdbm | 1.26 | OK | OK |
| gettext | 1.0 | OK | OK |
| glibc | 2.44 | OK | OK |
| gmp | 6.3.0 | OK | OK |
| gperf | 3.3 | OK | OK |
| grep | 3.12 | OK | OK |
| gzip | 1.14 | OK | OK |
| iana-etc | 20260805 | OK | OK |
| inetutils | 2.8 | OK | OK |
| iproute2 | 7.1.0 | OK | OK |
| jinja2 | 3.1.6 | OK | OK |
| kmod | 34.2 | OK | OK |
| less | 704 | OK | OK |
| libcap | 2.78 | OK | OK |
| libffi | 3.8.0 | OK | OK |
| libpipeline | 1.5.8 | OK | OK |
| libtool | 2.6.2 | OK | OK |
| libxcrypt | 4.5.2 | OK | OK |
| linux | 7.1.8 | OK | OK |
| lz4 | 1.10.0 | OK | OK |
| m4 | 1.4.21 | OK | OK |
| make | 4.4.1 | OK | OK |
| markupsafe | 3.0.3 | OK | OK |
| meson | 1.12.0 | OK | OK |
| mpc | 1.4.1 | OK | OK |
| mpdecimal | 4.0.1 | OK | OK |
| mpfr | 4.2.2 | OK | OK |
| ncurses | 6.6 | OK | OK |
| ninja | 1.13.2 | OK | OK |
| openssl | 4.0.1 | OK | OK |
| packaging | 26.3 | OK | OK |
| patch | 2.8 | OK | OK |
| pcre2 | 10.47 | OK | OK |
| perl | 5.44.0 | OK | OK |
| pkgconf | 3.0.5 | OK | OK |
| procps-ng | 4.0.7 | OK | OK |
| psmisc | 23.7 | OK | OK |
| python | 3.14.7 | OK | OK |
| readline | 8.3 | OK | OK |
| sed | 4.10 | OK | OK |
| setuptools | 84.0.0 | OK | OK |
| shadow | 4.20.2 | OK | OK |
| sqlite | 3.53.4 | OK | OK |
| systemd | 261.2 | OK | OK |
| tar | 1.35 | OK | OK |
| tzdata | 2026c | OK | OK |
| util-linux | 2.42.2 | OK | OK |
| vim | 9.2.1025 | OK | OK |
| wheel | 0.48.0 | OK | OK |
| xz | 5.8.3 | OK | OK |
| zlib | 1.3.2 | OK | OK |
| zstd | 1.5.7 | OK | OK |

## 说明

- `installed` 的 artifact 探针检查 `$LFS`（目标 rootfs）与 host 构建产物；源 tarball 检查 `vendor/lfs13.1sd/`。
- 联网获取的新增源码已逐条登记 `config/external-sources.tsv` 并核对 sha256（`make env-check`）。
- 五指令集有效适用软件包覆盖率已达 **100%**（73/73，`blocked=0`，`missing=0`）。
