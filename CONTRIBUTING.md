<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 贡献指南（Contributing Guide）

感谢参与 **MultiISA-gnu-lfs** 项目。提交代码、补丁或文档改动前，请阅读并遵循以下工程与开源合规约定。

## 1. 开发与校验流程

1. 从 `main` 创建职责单一的主题分支。
2. 修改后在本地运行与 GitHub Actions CI 一致的离线静态门禁：

   ```bash
   make static-check
   make isa-config-check
   python3 -m py_compile scripts/*.py tools/*.py
   bash tests/test-note-tools.sh
   ```

3. 新增或修改 `patches/` 下的补丁时，须采用标准 `git format-patch` 头部（`From:` / `Date:` / `Subject:` / `Signed-off-by:` / `---`），并在提交信息中附上 `Signed-off-by: Name <email>`（DCO 1.1）。
<!-- REUSE-IgnoreStart -->
4. 所有仓内新增原创脚本、生成器、配置、文档与测试源码须同时携带 `SPDX-License-Identifier: BSD-3-Clause` 与 `SPDX-FileCopyrightText`（例外分层资产：`config/kernel/config-linx-fixed` 为 `GPL-2.0-only`、`config/isa/linxisa-v0.58.json` 为 `LicenseRef-LinxISA-Specification`、`tests/fixtures/glibc-root/sysdeps/linx/dl-prop.h` 为 `LGPL-2.1-or-later`、`tests/fixtures/myrelf/myrelf.c` 为 `GPL-3.0-or-later`）；三层补丁目录（`patches/{bootstrap,common,targets/<target>}/`）及补丁内新增源码文件须携带与对应上游项目一致的许可证声明：
<!-- REUSE-IgnoreEnd -->
   - `binutils/`、`gcc/`、`gdb/`：`GPL-3.0-or-later`（`libgcc`/`libstdc++` 运行时文件附加 `GCC-exception-3.1`）
   - `glibc/`、`systemd/`：`LGPL-2.1-or-later`
   - `kernel/`：`GPL-2.0-only`
   - `qemu-11.2.0/`（`patches/bootstrap/qemu-11.2.0/`）：`GPL-2.0-or-later`（`gdbstub` 相关文件按上游约定为 `LGPL-2.1-or-later`，GDB XML 描述文件为 `FSFAP`）
   - `llvm/`：`Apache-2.0 WITH LLVM-exception`
   - `musl/`、`libffi/`：`MIT`
   - `perl/`：`Artistic-1.0-Perl OR GPL-1.0-or-later`
   - `libcap/`：`BSD-3-Clause OR GPL-2.0-only`
   派生自上游的文件必须完整保留原版权年份与许可证声明；全新原创补丁文件应标注实际贡献者版权，未完成 FSF 正式版权转让前不得单方面将全新原创文件标注为 FSF 版权。

## 2. 基于官方纯源码包制作标准补丁

`vendor/lfs13.1sd/` 中的官方纯源码压缩包与 `vendor/` 基线为只读输入，不得就地修改。制作或更新补丁的标准步骤如下：

```bash
# 1. 在仓库内 tmp/ 解压到隔离可写工作树
mkdir -p tmp/patch-work
tar -xf vendor/lfs13.1sd/gdb-18.1.tar.xz -C tmp/patch-work
cd tmp/patch-work/gdb-18.1
git init && git add -A && git commit -m "upstream gdb-18.1"

# 2. 完成修改并拆分为原子提交（附 DCO Signed-off-by）
git add <files>
git commit -s -m "gdb/linx: ..."

# 3. 导出标准补丁至对应分层目录（bootstrap / common / targets/<target>）
git format-patch --stdout -1 > ../../../patches/targets/linx64/gdb/0006-linx-example.patch

# 4. 返回仓库根目录清理临时工作树并运行静态校验
cd ../../..
rm -rf tmp/patch-work
make static-check
```

## 3. 工程合规红线

- **100% 纯文本入库**：严禁向 Git 提交任何预编译二进制、源码压缩包（`vendor/`）、解包工作树（`src/`）、编译产物（`build/`、`out/`、`images/`）或日志与临时文件（`logs/`、`tmp/`、`release/`、`manifest/`）。
- **零硬编码宿主路径**：所有脚本必须通过相对路径自动推导工作区根 `$WORKSPACE`，全仓任何文件（含补丁、配置、文档与提交说明）严禁写入个人机器家目录绝对路径、主机名或私有凭据。
- **外部源码 100% 纯源码可溯源**：所有上游 Git 仓库在 [`config/upstream-repos.tsv`](config/upstream-repos.tsv) 锁定公开 HTTPS URL 与 40 位 Commit SHA；所有官方源码包在 [`config/external-sources.tsv`](config/external-sources.tsv) 登记 HTTPS URL 与 64 位 SHA-256（严禁 `.deb`/`.rpm` 等预编译二进制包）。
- **自适应受控并发与临时目录隔离**：编译并发自适应宿主核心数（`JOBS=${JOBS:-$(nproc)}`，支持 `MAX_JOBS` 上限；`glibc` 编译与全部 `make install` 强制 `-j1`）；所有临时文件必须写入 `$WORKSPACE/tmp`，严禁写入系统 `/tmp`。

## 4. 按子系统的回归测试要求

- 修改引导、统一 QEMU 路径或上游锁定表：运行 `./bootstrap.sh --from-source`、`make env-check`、`make targets-check`、`make qemu-paths-check`、`make qemu-paths-test`、`make assets`。
- 修改 `binutils` 或 ISA 生成器：运行 `make binutils-test`、`make isa-forms-test`、`make isa-profile-test`、`make pto-note-test`。
- 修改 `gcc` 或 `glibc`：运行 `make gcc-test`、`make cxx-eh-test`、`make tls-test`、`make dynamic-test`、`make static-pie-test`、`make elf-test`。
- 修改 `gdb` 或 `qemu` 调试桩：运行 `make gdb-test`、`make qemu-gdbstub-test`、`make gdbserver-test TARGET=<t>`。
- 修改内核、LFS 阶段或 L4 磁盘引导：运行 `make chroot-test`、`make systemd-boot-test TARGET=<t>`、`make lfs-ecosystem-test TARGET=<t>`、`make matrix`、`make verify-evidence`。

## 5. 贡献许可约定

提交贡献即表示您同意以 [`BSD-3-Clause`](LICENSE) 许可本工程原创部分，并同意针对第三方上游组件的补丁改动沿用对应上游许可证（详见 [`NOTICE`](NOTICE)、[`REUSE.toml`](REUSE.toml) 与 [`LICENSES/`](LICENSES/)）。
