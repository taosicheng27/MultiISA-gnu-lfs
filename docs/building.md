<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 构建、运行与复现指南：五指令集 GNU 工具链与 LFS 13.1-systemd（V1.2.0）

- **工程版本**：[`V1.2.0`](../VERSION)
- **支持目标架构**：`linx64`（默认）、`x86_64`、`aarch64`、`riscv64`、`loongarch64`
- **开源许可证**：[`BSD-3-Clause`](../LICENSE)（第三方上游组件许可证与归属声明见 [`../NOTICE`](../NOTICE) 与 [`../LICENSES/`](../LICENSES/)）
- **配套参考**：[双模式基础依赖引导](bootstrap-dependencies.md)、[重新编译与全量测试调用树](rebuild-test-process.md)、[发布包制作与还原](release.md)

本指南说明如何在任意本地工作区目录（`$WORKSPACE`）下通过双模式零二进制入口准备基础依赖、按目标构建五指令集 GNU 工具链与 31 阶段 LFS 13.1-systemd 系统镜像（73/87 官方包已安装、有效完整度 100%，直至 L4 独立虚拟磁盘引导），并运行完整回归测试。全仓脚本均采用纯相对路径推导，无需配置任何机器绝对路径。

---

## 0. 宿主机前置依赖（Host System Prerequisites）

建议在 **x86_64 Linux（Ubuntu 22.04 / 24.04 LTS 或 Debian 12+）**、至少 **8 核 CPU / 16 GiB RAM / 80 GiB 可用磁盘空间** 的无特权普通用户环境下构建：

```bash
# 1. 核心编译、引导、固件与镜像封装工具（必需）
sudo apt-get update
sudo apt-get install -y \
  build-essential gcc g++ make cmake ninja-build meson pkg-config \
  git curl ca-certificates python3 python3-venv perl gawk bison flex texinfo \
  m4 bc cpio patch file rsync tar xz-utils gzip bzip2 zstd \
  e2fsprogs dosfstools mtools fdisk util-linux coreutils fakeroot tzdata \
  nasm acpica-tools uuid-dev libssl-dev libelf-dev systemd

# 2. 静态用户态 QEMU（make qemu-static / chapter07-chroot 跨架构 chroot 所需静态库）
sudo apt-get install -y libc6-dev libglib2.0-dev libpcre2-dev zlib1g-dev

# 3. （可选）预安装主流三架构宿主交叉编译器（使 bootstrap 阶段一次性编齐全部四架构 EDK2 固件；
#    若未预装，65-build-firmware.sh 将在对应目标完成第 5 章交叉 GCC 后由 L4 阶段按需构建）
sudo apt-get install -y gcc-aarch64-linux-gnu gcc-riscv64-linux-gnu gcc-loongarch64-linux-gnu

# 4. （可选）构建带 GTK3 图形窗口的系统态 QEMU（make qemu-unified 自动检测启用）及 CI 脚本检查
sudo apt-get install -y libgtk-3-dev libpixman-1-dev shellcheck
```

- **Ubuntu 24.04 无特权命名空间提示**：第 7 章 `chapter07-chroot` 与 `make chroot-test` 使用 `unshare -Ur -m -p -f --mount-proc` 在无 `sudo` 隔离命名空间中挂载 `binfmt_misc`；若宿主机开启了 AppArmor 用户命名空间限制，请先执行：
  ```bash
  sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
  ```

---

## 1. 核心组件矩阵与回归入口

| 子系统 | 上游锁定版本 | 补丁目录 | 自动化验证入口 |
|---|---|---|---|
| 双模式引导底座与统一 QEMU | 5-ISA LLVM 23 / 统一 QEMU 11.2.0 / SeaBIOS / OpenSBI 1.8.1 / EDK2 202408.01 / musl 1.2.5 | `patches/bootstrap/{llvm,musl}/` + `patches/bootstrap/qemu-11.2.0/0001..0008` | `make bootstrap-verify`、`make qemu-paths-check`、`make qemu-paths-test`（4 项） |
| 五架构声明式 ISA 配置 | 5 ISA 模块 (`config/isa/<isa>/`) | — | `make isa-config-check`、`make isa-coverage`（五目标 100%） |
| GNU Binutils | 2.47 | `patches/targets/linx64/binutils/` | `make binutils-test`（25 项）、`make isa-forms-test`（773 形式）、`make isa-profile-test`（9 项） |
| GNU GCC（C / C++） | 16.2.0 | `patches/common/gcc/` + `patches/targets/linx64/gcc/` | `make gcc-test`（31 项）、`make tls-test`（11 项）、`make cxx-eh-test`（3 项） |
| GNU C Library（glibc）& `libffi` | 2.44 / 3.8.0 | `patches/common/glibc/` + `patches/targets/linx64/{glibc,libffi}/` | `make dynamic-test`（3 项）、`make static-pie-test`（7 项）、`make pto-note-test`（26 项） |
| GNU GDB 调试栈 | 18.1 | `patches/targets/linx64/gdb/` + `patches/bootstrap/qemu-11.2.0/0001` | `make gdb-test`（10 项）、`make qemu-gdbstub-test`（3 项）、`make gdbserver-test TARGET=<t>`（13 项） |
| Linux 内核 | 五架构统一 `7.1.8`（`linx64`：`7.1.8-linx`） | `patches/targets/linx64/kernel-7.1.8/0001..0005` | `make kernel-selftests-test`（4 项）、`make attempt-merge-test`（4 项）、`make stability-test`（3 项） |
| LFS 13.1-systemd & GRUB | systemd 261.2 / Perl 5.44.0 / Python 3.14.7 / GRUB 2.14 / 76 个官方纯源码包 | `patches/common/{perl,systemd}/` + `patches/targets/linx64/{libcap,systemd}/` | `make systemd-boot-test TARGET=<t>`（20 项）、`make lfs-ecosystem-test TARGET=<t>`（50 项）、`make lfs-completeness`、`make matrix` |

---

## 2. 第一步：准备基础构建依赖（双模式顶层入口）

版本库自身仅跟踪纯文本代码、补丁与配置。首次构建前，在仓库根目录 `$WORKSPACE` 选择下列任一方式准备 `$WORKSPACE/vendor/`：

```bash
cd "$WORKSPACE"

# 先运行无需网络的离线静态合规、五目标隔离与五架构 ISA 配置门禁
make static-check

# 入口 A（100% 纯源码构建）：拉取 6 个锁定 Commit 仓库与 76 个官方纯源码包，全量编译 LLVM/QEMU 11.2.0/固件/基线
./bootstrap.sh --from-source

# 入口 B（预构建依赖快速初始化）：从 GitHub Release 下载并核验 5 个模块化路径中性依赖包
./bootstrap.sh --from-release
```

引导完成后可运行环境与资产一致性核验：

```bash
make env-check
make assets
./vendor/qemu/bin/qemu-linx64 ./vendor/hello/hello-linx64.elf   # 输出 Hello, Linx!
```

---

## 3. 第二步：构建五指令集 31 阶段 LFS 13.1-systemd 系统

### 3.1 构建统一动态 QEMU 11.2.0 与五目标静态用户态模拟器

```bash
cd "$WORKSPACE"
make qemu-unified        # 产出 build/host/qemu-11.2.0/ 五架构 10 个动态模拟器并同步 vendor/qemu/bin/
make qemu-static         # 产出 build/targets/<t>/host/qemu-static/qemu-<arch>（五目标全量，供 binfmt_misc/chroot 使用）
```

### 3.2 按目标运行 31 阶段幂等流水线

所有目标均使用对称隔离目录 `build/targets/<target>/` 与 `logs/targets/<target>/`，由 `build/targets/<target>/lfs-stamps/<stage>.done` 保障断点续跑：

```bash
cd "$WORKSPACE"

# 查看目标架构的 31 个构建阶段计划（TARGET 可选 linx64 / x86_64 / aarch64 / riscv64 / loongarch64）
bash scripts/lfs/run-lfs.sh --target linx64 --plan

# 执行默认目标（linx64）或任意指定目标的全 31 阶段构建（L0 工具链 -> L4 独立磁盘引导）
make lfs TARGET=linx64
make lfs TARGET=riscv64

# 单独重跑指定阶段（例如单独执行第 31 阶段 L4 独立磁盘封装与启动验收）
CI_FORCE_STAGE=1 make lfs TARGET=x86_64 RUN_LFS_ARGS="--only chapter11-diskboot"
```

### 3.3 使用交叉工具链编译与运行用户态程序

```bash
cd "$WORKSPACE"
LFS_TARGET_NAME=linx64 source scripts/lfs/00-env.sh

# 静态链接 C 程序
"$LFS_TGT-gcc" -static examples/hello.c -o "$TMP_ROOT/hello-static"
"$QEMU_USER" "$TMP_ROOT/hello-static"

# 动态链接 PIE C++17 异常展开程序
"$LFS_TGT-g++" -O2 -fPIE -pie examples/cxx_eh.cpp -o "$TMP_ROOT/cxx_eh-pie"
"$QEMU_USER" -L "$LFS" "$TMP_ROOT/cxx_eh-pie"
```

> 若将已构建的工作区目录整体移动至新路径，执行 `make relocate`（或直接运行任一阶段脚本自动触发 `scripts/relocate-workspace.sh`）即可将工具链 `specs` 与链接脚本前缀同步至新目录。

---

## 4. 启动目标系统镜像（L2 内核直启与 L4 独立磁盘引导）

- **L4 独立根盘镜像位置**：`images/targets/<target>/lfs-<target>-disk.img`（`linx64` 为 `images/targets/linx64/lfs-linx-disk.img`），登录账号 **`root`**，密码 **`linx`**。
- **`linx64` L4 无 `-kernel` 独立磁盘启动示例**（串口无头模式，`Ctrl-A X` 退出）：

```bash
cd "$WORKSPACE"
LFS_TARGET_NAME=linx64 source scripts/lfs/00-env.sh
"$QEMU_SYSTEM" -machine virt -m 512M -smp 1 \
  -drive if=none,id=vd0,file=images/targets/linx64/lfs-linx-disk.img,format=raw,snapshot=on \
  -device virtio-blk-device,drive=vd0 \
  -netdev user,id=n0 -device virtio-net-device,netdev=n0 \
  -nographic -bios none \
  -append 'lpj=1000000 loglevel=4 console=ttyS0 earlycon panic=-1 root=/dev/vda2 rw rootwait init=/sbin/init'
```

- **主流四架构（`x86_64` / `aarch64` / `riscv64` / `loongarch64`）L4 UEFI + GRUB 2.14 独立磁盘启动**：参见 [`multi-target-l4-mainstream.md`](multi-target-l4-mainstream.md)（完全不传 `-kernel` 与 `-append`，由纯源码构建的 EDK2 / OpenSBI `v1.8.1` 固件自动加载 GPT ESP 分区中的纯源码 GRUB standalone `BOOT*.EFI` 并引导 `/dev/vda2` 根分区）。

---

## 5. 符合性矩阵、覆盖度核验与发布打包

```bash
cd "$WORKSPACE"
make isa-coverage        # 生成并核验五架构 L0–L4 ISA 覆盖度（100%）
make lfs-completeness    # 核验 LFS 13.1-systemd 87 包完整度（73/87 已安装，有效 100%）
make matrix              # 生成并核验 5 目标 × L0–L4 符合性矩阵（docs/conformance-matrix.md）
make verify-evidence     # 核验五目标 L4 镜像哈希、软链、31 印章与启动日志证据链
make release-deps        # 打包 5 个模块化引导依赖归档包（GitHub Release 唯一线上发布资产）
make release             # （可选，仅供本地离线归档/跨机搬运）打包 95 MiB 分卷 repro 与各目标 L4 镜像包
make release-verify      # 校验 SHA256SUMS 与归档路径中性
```
