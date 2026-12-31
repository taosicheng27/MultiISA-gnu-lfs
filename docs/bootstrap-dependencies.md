<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 双模式纯源码引导与基础依赖架构说明（V1.2.0）

- **适用版本**：[`V1.2.0`](../VERSION)
- **引导入口**：[`bootstrap.sh`](../bootstrap.sh)（阶段脚本位于 [`scripts/bootstrap/`](../scripts/bootstrap/)）
- **锁定清单**：[`config/upstream-repos.tsv`](../config/upstream-repos.tsv)（6 个官方 Git 仓库 + EDK2 子模块）与 [`config/external-sources.tsv`](../config/external-sources.tsv)（76 个 SHA-256 锁定官方纯源码包，含五架构统一 `linux-7.1.8.tar.xz` 与 `qemu-11.2.0.tar.xz`）

本文记录 `MultiISA-gnu-lfs`（`V1.2.0`）五指令集全栈构建所需的基础工具链、统一模拟器、纯源码虚拟固件及 76 个 LFS 13.1-systemd / 五架构统一内核 / QEMU 11.2.0 / GRUB / GDB 官方纯源码包的**双模式可复现引导架构**。Git 仓库仅跟踪纯文本配置、构建脚本、补丁与测试套件，不包含任何预编译二进制或源码压缩包。

---

## 1. 双模式引导机制（`./bootstrap.sh`）

```bash
# 模式 1：100% 从官方公开上游源码与锁定 40 位 Commit / SHA-256 全量编译（零预编译二进制）
./bootstrap.sh --from-source

# 模式 2：从 GitHub Release 下载 5 个路径中性模块化依赖归档包并逐包校验 SHA-256
./bootstrap.sh --from-release
```

### GitHub Release 5 包模块化设计（`make release-deps`，唯一线上发布资产）

GitHub Release 仅发布 `make release-deps` 生成的以下 **5 个独立语义化 `.tar.zst` 模块化引导依赖包**与 `multiisa-gnu-lfs-V1.2.0-deps.SHA256SUMS` 清单（共 6 个文件；所有产物均经宿主 ELF 调试符号剥离与流式路径泄漏审计，断言零宿主机路径残留，不上传预构建目标系统镜像分卷）：

| 归档文件名 | 包含内容 |
|---|---|
| `multiisa-gnu-lfs-V1.2.0-deps-host-tools.tar.zst` | `vendor/llvm/`（5 后端 + Linx DWARF4）+ `vendor/qemu/`（统一 QEMU 11.2.0 10 个用户态/系统态模拟器 + 纯源码 optionrom/固件链接）+ `vendor/LICENSES/` |
| `multiisa-gnu-lfs-V1.2.0-deps-sys-firmware.tar.zst` | `vendor/{kernel,musl,isa,hello,firmware}/`（含纯源码编译的 SeaBIOS、OpenSBI `v1.8.1`、EDK2）+ `src/qemu-11.2.0/`（零异构 blob 源码树）+ `src/targets/linx64/linux-7.1.8-linx/` |
| `multiisa-gnu-lfs-V1.2.0-deps-lfs-toolchain.tar.zst` | `vendor/lfs13.1sd/` 核心 GNU 工具链与调试器源码包（`binutils`、`gcc`、`glibc`、`gdb`、`gmp`、`mpfr`、`mpc`） |
| `multiisa-gnu-lfs-V1.2.0-deps-lfs-kernel-boot.tar.zst` | `vendor/lfs13.1sd/` 五架构统一内核、模拟器与引导器源码包（`linux-7.1.8.tar.xz`、`qemu-11.2.0.tar.xz`、`grub-2.14.tar.xz`） |
| `multiisa-gnu-lfs-V1.2.0-deps-lfs-system.tar.zst` | `vendor/lfs13.1sd/` 其余 66 个 LFS 系统与全生态源码包及 `md5sums`、`wget-list`、`check.sh` |

---

## 2. 上游纯源码引导构建矩阵

| 组件类别 | 目标产物路径 | 官方公开上游来源 | 锁定 Commit SHA / SHA-256 | 构建脚本与关键机制 |
|---|---|---|---|---|
| **Linx UAPI 头文件** | `vendor/kernel/uapi-headers-7.1.8-linx/` | `kernel.org` `linux-7.1.8.tar.xz` | `ff01dcb449279d5b4cfccdb01fee639cf5ff1803...` | `30-build-kernel-uapi.sh` + `patches/targets/linx64/kernel-7.1.8/0001..0005` |
| **Linx LFS 内核** | `vendor/kernel/lfs-7.1.8-linx/` | `kernel.org` `linux-7.1.8.tar.xz` | `ff01dcb449279d5b4cfccdb01fee639cf5ff1803...` | `32-build-kernel-lfs.sh` + `kernel-7.1.8/0001..0005`（`CONFIG_LINX_INTC=n` + 原生 DWARF4 + `attempt_merge` 修复 + `Kconfig.debug`） |
| **5 后端 LLVM/Clang** | `vendor/llvm/` | `LinxISA/llvm-project.git` | `3d79447f635b00feb68f5a6acaa2dae31dc43b7a` | `20-build-llvm.sh` + `patches/bootstrap/llvm/0001..0002`（`X86;AArch64;RISCV;LoongArch` + `LinxISA`，原生支持 DWARF4） |
| **基线内核与 Initramfs** | `vendor/kernel/{vmlinux,initramfs-*.cpio}` | `kernel.org` `linux-7.1.8.tar.xz` | `ff01dcb449279d5b4cfccdb01fee639cf5ff1803...` | `31-build-kernel-baseline.sh` + `51-build-initramfs.sh` |
| **Linx musl 与冒烟 ELF** | `vendor/{musl,hello}/` | `LinxISA/musl.git` | `d99ce8f4a333ce2bbb009062ee16b858c824298d` | `40-build-musl.sh` + `50-build-hello.sh`（`0001-linx-musl-pto-0.58.6.patch`） |
| **五架构统一 QEMU 11.2.0** | `build/host/qemu-11.2.0/` + `vendor/qemu/bin/` + `src/qemu-11.2.0/` | `download.qemu.org` `qemu-11.2.0.tar.xz` (+ `dtc`) | `baae6eac4a6dbeffaff194e23f0fe7f725144800...` | `60-build-qemu.sh` + `build-qemu-unified.sh` + `patches/bootstrap/qemu-11.2.0/0001..0008`（剔除全部预编译固件与 vDSO blob，构建期使用 Clang 从 `vdso.S` 纯汇编生成 4 架构 `vdso.so` 并在构建后立即清理） |
| **LinxISA 机器规范表** | `vendor/isa/linxisa-v0.58.json` | 仓库跟踪纯文本 [`config/isa/linxisa-v0.58.json`](../config/isa/linxisa-v0.58.json) | `54e5d2c598c448358e070112a6b61957e5082681...` | `10-build-isa-json.sh`（核验 773 形式与投影 SHA-256） |
| **SeaBIOS x86 固件** | `vendor/firmware/{bios-256k.bin,vgabios-stdvga.bin}` | `qemu-project/seabios.git` | `a6ed6b701f0a57db0569ab98b0661c12a6ec3ff8` | `65-build-firmware.sh`（SeaBIOS `rel-1.16.3` 纯源码编译） |
| **OpenSBI RISC-V 固件** | `vendor/firmware/opensbi-riscv64-generic-fw_dynamic.bin` | `riscv-software-src/opensbi.git` | `74434f255873d74e56cc50aa762d1caf24c099f8` | `65-build-firmware.sh`（OpenSBI `v1.8.1`，`LLVM=1` 纯源码编译） |
| **EDK2 四架构 UEFI** | `vendor/firmware/{edk2-*-code.fd,QEMU_EFI-*.fd}` | `tianocore/edk2.git` | `4dfdca63a93497203f197ec98ba20e2327e4afe4` | `65-build-firmware.sh` + `scripts/build-edk2-firmware.sh`（`edk2-stable202408.01` 纯源码构建 OVMF / ArmVirtQemu / RiscVVirtQemu / LoongArchVirtQemu） |
