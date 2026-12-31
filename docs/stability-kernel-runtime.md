<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# 内核与系统运行时稳定性加固报告（V1.2.0）

> - **适用版本**：[`V1.2.0`](../VERSION)
> - **主题范围**：记录 `linx64` 块设备层 `attempt_merge` 写回内核 Oops 复现与根因修复、统一 QEMU 11.2.0 路径规范与 `0008` 原子中断加固、有界冷启动重试与 `flock` 串行隔离机制、`linx64` SMP/IPI/KGDB/EFI 能力探针评估，以及主流四架构 UEFI 与 `riscv64` OpenSBI `v1.8.1` 引导固件路线评估。
> 相关入口：[`scripts/qemu-test-lock.sh`](../scripts/qemu-test-lock.sh)、
> [`scripts/qemu-boot-retry.sh`](../scripts/qemu-boot-retry.sh)、
> [`scripts/check-qemu-paths.sh`](../scripts/check-qemu-paths.sh)、
> [`scripts/run-test-logged.sh`](../scripts/run-test-logged.sh)、
> [`scripts/diagnose-attempt-merge.sh`](../scripts/diagnose-attempt-merge.sh)、
> [`scripts/kernel-capability-probe.sh`](../scripts/kernel-capability-probe.sh)。

## 1. linx64 `attempt_merge` Oops：复现与根因定位

### 1.1 现象与复现

历史现象：`test-gdbserver` 等 guest 写回场景偶发：

```text
LINX_DIE msg=Oops ... bpc : attempt_merge+0x1fc/0x256
Workqueue: writeback wb_workfn (flush-254:0)
Unable to handle kernel paging request at virtual address ...
```

本阶段使用现有 linx64 内核/镜像，在 guest 中以 bash 作 init 写入 400 个 4 KiB 小文件后
`sync`，稳定复现（无需修改镜像，`snapshot=on`）：

```text
SCHED=
[   36.788119] Unable to handle kernel paging request at virtual address 000000088e8d77cd
LINX_DIE msg=Oops tpc=0xffffffff8032861c bpc=0xffffffff80328602
  a0=0x000000088e8d77b5 ... traparg0=0x000000088e8d77cd
[   36.806457] Oops [#1]
[   36.814803] bpc : attempt_merge+0x1fc/0x256
[   36.828803] [<ffffffff8032861c>] attempt_merge+0x216/0x256
[   36.838402] Workqueue: writeback wb_workfn (flush-254:0)
```

关键算术：

- `tpc = 0xffffffff8032861c`，`bpc = 0xffffffff80328602`（`attempt_merge+0x1fc`）；
- `a0 = 0x000000088e8d77b5`，故障地址 `traparg0 = 0x000000088e8d77cd = a0 + 0x18 (24)`；
- `a0` 的数值约 36.78 s（纳秒计数），与请求分配时间 `next->start_time_ns` 一致。

复现命令（等价于 [`tests/test-attempt-merge.sh`](../tests/test-attempt-merge.sh)）：

```bash
qemu-system-linx64 -display none -serial file:... -monitor none \
  -machine virt -m 512M -smp 1 \
  -kernel build/targets/linx64/lfs/boot/vmlinux-7.1.8-linx \
  -drive if=none,id=vd0,file=build/targets/linx64/lfs-build/chapter10-image/lfs-linx.img,format=raw,snapshot=on \
  -device virtio-blk-device,drive=vd0 \
  -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1 root=/dev/vda rw init=/usr/bin/bash -- -c "mkdir -p /tmp/io; i=0; while [ $i -lt 400 ]; do dd if=/dev/zero of=/tmp/io/f$i bs=4096 count=1 2>/dev/null; i=$((i+1)); done; sync; echo ATTEMPT_MERGE_IO_DONE; poweroff -f"' \
  -bios none
```

### 1.2 根因（代码生成）

反汇编 `vmlinux` 的 `attempt_merge`（`block/blk-merge.c:728`）：

```text
ffffffff803285f2: ldi  [s0, 96], ->a0       ; next->start_time_ns -> a0（line 785）
...
ffffffff803285fe: sdi  a0, [s1, 96]         ; req->start_time_ns = next->start_time_ns
ffffffff80328602: C.BSTART COND ...         ; .LBB10_25（line 788..）
...
ffffffff8032861c: lbui [a0, 24], ->t        ; 实际应为 req->cmd_flags (s1+24)
```

`attempt_merge` 参数为 `(q, req, next)`，反汇编中 `s1 = req`、`s0 = next`。
line 793 的 `blk_discard_mergable(req)` 内联后本应读取 `req->cmd_flags`（偏移 24，`s1`），
但基线 Linx clang 在 line 785 将 `next->start_time_ns` 装入 `a0` 后，错误地生成了
`lbui [a0, 24]`，于是读取 `next->start_time_ns + 24` 并触发页故障。这解释了：

- 为什么只在请求合并路径（写回小文件、`sync`）触发；
- 为什么故障地址总是约等于“当前启动时间（ns）+ 24”；
- 为什么历史日志中 `attempt_merge+0x1fc`（块首 `bpc`）与 `attempt_merge+0x216`
  （实际 `tpc`）一致。

结论：这是基线 Linx clang 的寄存器分配/块边界代码生成缺陷，不是 block 层逻辑错误；
`blk_discard_mergable(req)` 的结果在合并前后不变，可以在调用合并 helper 之前求值。

### 1.3 修复（内核源码 workaround）

新增补丁（`V1.0.0` `0019`，现已合入 `V1.1.0` `patches/targets/linx64/kernel-7.1.8/0004-linx-core-workarounds.patch`）：

```c
const bool discard_mergable = blk_discard_mergable(req);
...
if (!discard_mergable)
        elv_merge_requests(q, req, next);
```

在 `attempt_merge` 入口早期（任何调用/`next->start_time_ns` 使用之前）缓存结果，避免在
line 793 重新内联读取 `req`。该 workaround 不改变语义；后续仍建议在 Linx LLVM 后端修复
该寄存器分配缺陷并回归本补丁。

诊断与回归入口：

```bash
make attempt-merge-probe     # 反汇编检查 a0/req 误编译模式（要求已修复）
make attempt-merge-test      # guest 400x4KiB 写回 + sync 回归
```

### 1.4 验证结果

- 修复后内核：`build/targets/linx64/lfs/boot/vmlinux-7.1.8-linx`（已在 `Linux 7.1.8-linx` 基线上同步继承该修复并通过 `make attempt-merge-probe` 与 `make attempt-merge-test` **4/4** 复验；下方保留首次定位时的基线测量记录），
  SHA256 `abc5f8fd33d0a708166e76494658a179b9a19aadfff63a39cacdbdf8cf0ee2b8`
  （`chapter10-kernel` 重建 PASS，421s）；
- `make attempt-merge-probe`：`status: OK`，`pattern_lbui_a0_24: 0`（`blk-merge.o` 与
  链接后 `vmlinux` 均无 `lbui [a0, 24]` 误编译指令）；
- `make attempt-merge-test`：**4 passed, 0 failed**，QEMU exit 0，guest 写回 `sync`
  完成且无 Oops/`attempt_merge`（调度器 `none [mq-deadline] kyber`）；
- `make systemd-boot-test`：**20 passed, 0 failed**；
- `test-gdbserver`：首跑命中另一处既有间歇性内核 Oops（`kmem_cache_free+0x59c`，
  guest gdbserver SIGSEGV），`run-test-logged` 自动重试后 **13 passed, 0 failed**；
  该 Oops 与 `attempt_merge` 无关，列入后续内核稳定性排查；
- `make kernel-selftests-test`：**4 passed, 0 failed**；
- `make stability-test`：**3 passed, 0 failed**（冷启动 2/2 + CPU/IO 压力启动）；
- linx64 L4 已用新内核重跑（`CI_FORCE_STAGE=1`，102s PASS）：磁盘 SHA256
  `6bbd697115cfbca9c2f8e1ca07d2587965710579481f4edff0ac80f7efcdea60`，
  磁盘内核 ELF SHA256 `4d0d77260539ede9ee3e6ce3c716bf82a995a2e62e2068d1a36379208ec18bc1`；
  （追加 15 个生态包并重建 rootfs 后 L4 镜像哈希已同步刷新，最新结果见
  [`multi-target-l4-linx64.md`](multi-target-l4-linx64.md)。）
- `make verify-evidence`：五目标 **PASS**（各 31 stages，9 项 checks）。

## 2. 系统测试重试与负载隔离

### 2.1 QEMU 系统测试串行锁

新增 [`scripts/qemu-test-lock.sh`](../scripts/qemu-test-lock.sh)，由
`scripts/00-env.sh` 与 `scripts/lfs/00-env.sh` 统一 source。`qemu_test_lock`：

- 使用 `flock` 锁定 `$TMP_ROOT/qemu-system-test.lock`，所有 QEMU 系统测试/启动冒烟串行执行；
- 通过 `QEMU_TEST_LOCK_HELD=1` 在同一进程树内可重入（如 `test-stability.sh` 调用
  `test-reboot-loop.sh`）；
- 可选负载门限：`QEMU_TEST_MAX_LOAD`（默认 `0` 关闭；建议并行编译时设为 2）在 1 分钟
  loadavg 高于阈值时等待（`QEMU_TEST_LOAD_WAIT`，默认 300s）；
- 锁等待超时：`QEMU_TEST_LOCK_WAIT`（默认 600s）。

接入位置：

- `tests/test-systemd-boot.sh`、`tests/test-gdbserver.sh`、
  `tests/test-gdbserver-mainstream.sh`、`tests/test-stability.sh`、
  `tests/test-reboot-loop.sh`、`tests/test-kernel-selftests.sh`、
  `tests/test-qemu-gdbstub.sh`、`tests/test-attempt-merge.sh`；
- `scripts/lfs/stages/chapter10-kernel.sh`、`chapter10-image.sh`、
  `chapter11-diskboot.sh`、`chapter11-diskboot-uefi.sh` 的 QEMU 启动/冒烟路径；
- `scripts/lfs/target-riscv64-opensbi-probe.sh`、`target-loongarch64-firmware-probe.sh` 的 QEMU 固件探针路径。

### 2.2 测试重试

[`scripts/run-test-logged.sh`](../scripts/run-test-logged.sh) 增加失败重试：

- `TEST_RETRIES`（或 `RETRIES`/`CI_RETRY`）：失败后的重试次数，默认 `1`（最多 2 次尝试）；
  `0` 关闭；
- `RETRY_DELAY`（或 `CI_RETRY_DELAY`）：重试间隔，默认 5s；
- 每次尝试追加到同一日志（`attempt N/M`、`finish attempt`、`retrying`），便于区分瞬态失败
  与确定性失败；
- `scripts/ci.sh` 新增 `CI_RETRY`（默认 1）与 `CI_RETRY_DELAY`（默认 5）并导出。

推荐用法：并行编译时设置 `QEMU_TEST_MAX_LOAD=2`，或先完成编译再跑 QEMU 测试；
CI 中保持 `CI_RETRY=1`，若某测试确定性失败会重试一次后仍失败并记录完整日志。

## 3. linx64 SMP/IPI、KGDB、EFI stub/真实 UEFI 评估

运行 `make kernel-capability-probe` 生成
`logs/targets/linx64/lfs/kernel-capability-probe.txt`。当前结论（基于配置、源码与 QEMU 探针）：

### 3.1 SMP/IPI

- 内核配置：`CONFIG_SMP=n`（defconfig 未启用），当前仅单 PE 启动；
- QEMU linx `virt`：`-smp 2` 被拒绝（`DavinciOO supports either 1 PE or Core4 (-smp 4)`），
  仅接受 `-smp 1` 或 bounded Core4 `-smp 4`（`threads=1`）；
- FDT 生成：当前 `hw/linx/virt.c` 只生成 `/cpus/cpu@0`（未生成多 CPU 节点）；
- 内核侧脚手架：`arch/linx/kernel/smp.c`、`smpboot.c`、`cpu_ops.c` 等由 RISC-V 移植而来，
  仍含 `riscv_*` 命名与未完成路径（例如 `lisc_cpu_stop` 递归调用、`cpu_ops_lisc` 的
  hotplug 占位实现）；
- IPI：`drivers/irqchip/irq-linx-intc.c` 提供 `lxic_ipi_ops`，但 `lisc_init()` 仅在
  `CONFIG_LINX_INTC=y` 时注册（当前 INTC 已 graduation 为 `LINX_INTC_DRIVER`，该选项关闭），
  且 QEMU linx 未建模 lxic MMIO/IPI 注入寄存器。

结论：SMP 需要 QEMU 侧多 CPU FDT/IPI 模型 + 内核 SMP 编译修复/IPI 注册/启动路径 + 调度与
时钟广播验证，工作量较大，建议作为独立阶段（先做 QEMU `-smp 4` FDT/IPI 探针，再决定是否
投入完整 SMP）。

### 3.2 KGDB

- 配置：`CONFIG_KGDB` 未启用（`CONFIG_KGDB_SERIAL_CONSOLE`/`KGDB_KDB` 亦未启用）；
- 源码：存在 `arch/linx/include/asm/kgdb.h`，但内容为 RISC-V 派生（`ebreak`、`sstatus`、
  `riscv_gdb_stub_feature`），未适配 Linx 块 ISA/寄存器；
- 缺少 `arch/linx/kernel/kgdb.c`（Makefile 的 `obj-$(CONFIG_KGDB) += kgdb.o` 无对应文件）。

结论：当前可用调试链路是 QEMU gdbstub（`test-qemu-gdbstub`）、目标原生 gdb/gdbserver
（`test-gdbserver`）与 `vmlinux` DWARF4；KGDB 需先实现 Linx 版 kgdb 后端/断点指令与串口
驱动适配，优先级低于现有链路稳定性。

### 3.3 EFI stub / 真实 UEFI

- 配置：`CONFIG_EFI` 与 `CONFIG_EFI_STUB` 均未启用（defconfig `# CONFIG_EFI is not set`）；
- 源码：存在 `arch/linx/include/asm/efi.h` 与 `arch/linx/kernel/efi-header.S`（arm64 派生），
  但缺少 `arch/linx/kernel/efi.c`（`obj-$(CONFIG_EFI) += efi.o` 无对应实现）；
- QEMU linx `virt` 无内置 UEFI/BIOS 固件（`-bios default` 探测报 `missing -kernel ... no boot disk`）；
- GRUB 2.14 上游尚无 `linx64` 平台支持。

结论：linx64 L4 仍采用 QEMU virt 内置 MBR 磁盘引导 ROM（p1 裸 ELF 内核 + p2 ext4 根），
不等同真实 UEFI 链路；真实 EFI stub/真实 UEFI 需要 Linx UEFI 固件 + EFI 运行时实现 +
GRUB/loader 移植（或板卡 BSP），当前平台不具备。

## 4. 主流架构真实硬件/真实 UEFI 验证与 riscv64 U-Boot 评估

### 4.1 当前 L4 已验证范围

x86_64 / aarch64 / loongarch64：EDK2 UEFI pflash + GRUB standalone EFI + GPT（p1 FAT32 ESP +
p2 ext4 root）；riscv64：OpenSBI v1.8.1 + RISC-V EDK2 UEFI pflash + GRUB standalone；
`chapter11-diskboot-uefi.sh` 校验 GPT/FAT32/ext4、固件/GRUB 标记、guest `root=/dev/vda2`、
`systemd is-system-running=running`、无 Oops、QEMU exit 0。

这证明了完整 UEFI 固件→GRUB→Linux 引导链和 GPT 根盘在 QEMU/EDK2 上可工作，但**不是**
真实板卡/真实 UEFI 固件验证：

- 当前验证运行于宿主机 QEMU/EDK2 虚拟化环境，尚未在物理 `x86_64`/`aarch64`/`riscv64`/`loongarch64` 板卡上实测；
- 真实硬件还需要：真实固件版本/变量区行为、真实存储控制器（NVMe/SATA/USB/MMC）、
  网卡/显示/输入设备驱动、Secure Boot 策略（如需要）、板卡 BSP 与串口/显示验证；
- 建议后续：在可获得真实硬件时，直接复用同一 GPT/ESP/GRUB 根盘镜像，补充实机串口/显示
  启动日志与 `L4-real-hw.done` 证据，不改变现有 QEMU L4 证据链。

### 4.2 riscv64 U-Boot 选项

当前 riscv64 L4 已采用“OpenSBI v1.8.1 + RISC-V EDK2 UEFI + GRUB standalone”，满足
“U-Boot/OpenSBI+GRUB”路线中的 OpenSBI+GRUB 分支，且与其它主流架构共享同一 GPT/ESP/
GRUB 盘布局与验证脚本。

U-Boot 替代方案评估：

- 优点：U-Boot 生态成熟，可支持 extlinux/booti、网络/存储启动；部分真实板卡只提供
  U-Boot 或 OpenSBI+U-Boot 固件链；
- 成本：需要在工作区引入/登记 U-Boot 源码或固件（当前 `vendor/lfs13.1sd` 未包含），
  增加 U-Boot 配置/构建、boot script/extlinux、OpenSBI 打包与 QEMU 启动验证，且会偏离
  现有“统一 GPT+GRUB”证据模型；
- 建议：保持 OpenSBI+EDK2+GRUB 为当前 L4 主路线；将 U-Boot 作为可选真实板卡适配项，
  在有具体板卡/固件需求时按纯源码哈希锁定规范登记资源后单独接入。

## 5. 验证与后续

```bash
make attempt-merge-probe
make attempt-merge-test
make kernel-capability-probe
make qemu-paths-test
make stability-test
make verify-evidence
```

后续优先级建议：

1. 将 `attempt_merge` 与 `qemu-paths-test` 回归纳入完整 CI，并推动 Linx LLVM 后端修复寄存器分配代码生成缺陷；
2. 继续扩充冷启动/写回/IO 压力测试与日志诊断，保持 QEMU 测试串行锁与有界启动重试策略；
3. SMP/IPI 先做 QEMU 多 CPU FDT/IPI 最小探针，再评估内核 `CONFIG_SMP` 工作量；
4. 真实硬件可用时补主流架构真实 UEFI/硬件验证；riscv64 视板卡需求评估 U-Boot 分支。

## 6. 统一 QEMU 11.2.0 路径规范与启动稳定性治理（V1.2.0）

### 6.1 规范路径布局

由 `make qemu-paths-check`（[`scripts/check-qemu-paths.sh`](../scripts/check-qemu-paths.sh)，集成于 `make env-check`）自动校验：

| 用途 | 规范路径 | 构建入口 |
|---|---|---|
| 动态 `system` / `user`（五目标） | `build/host/qemu-11.2.0/qemu-system-<arch>`、`qemu-<arch>`（同步至 `vendor/qemu/bin/`） | `make qemu-unified`（[`scripts/build-qemu-unified.sh`](../scripts/build-qemu-unified.sh)） |
| 静态 `user`（`chroot` / `binfmt_misc`，五目标对称） | `build/targets/<t>/host/qemu-static/qemu-<arch>` | `make qemu-static`（[`scripts/build-qemu-static.sh`](../scripts/build-qemu-static.sh)） |
| 旧版兼容软链 | `build/targets/linx64/host/qemu-system-gtk/qemu-system-*` → 统一构建二进制 | `scripts/build-qemu-system-gtk.sh`（兼容包装器） |

- `scripts/00-env.sh` 与 `scripts/lfs/00-env.sh` 统一导出 `QEMU_BIN_DIR`、`QEMU_USER`、`QEMU_SYSTEM` 与 `QEMU_USER_STATIC`，五目标（含 `x86_64`）均具备完全对称的静态用户态模拟器路径；
- `build/host/qemu-11.2.0/qemu-bundle/usr/local/share/{qemu,qemu-firmware}` 软链至纯源码固件目录 `vendor/qemu/share/qemu`，保障 `-bios default`（如 `riscv64` 纯源码 OpenSBI `v1.8.1`）在无任何预编译二进制 blob 的前提下开箱可用。

### 6.2 `LINX_SSR_IPENDING` 原子中断加固与有界冷启动重试

- **QEMU 原子中断补丁（[`patches/bootstrap/qemu-11.2.0/0008-linx-irq-ipending-atomic.patch`](../patches/bootstrap/qemu-11.2.0/0008-linx-irq-ipending-atomic.patch)）**：将 timer、virtio 与 `EOIEI` 对 `LINX_SSR_IPENDING` 及 `irq_level_acr` 的读写升级为 `qatomic_*` 原子读改写，并在 `TIMECMP <= now` 立即置位分支补充 `timer_del()`，消除无 BQL timer 回调线程与 vCPU 线程并发更新导致的中断位丢失竞态；
- **有界冷启动重试包装器（[`scripts/qemu-boot-retry.sh`](../scripts/qemu-boot-retry.sh)）**：提供 `qemu_boot_retry <log> <timeout> <marker> -- <cmd...>`（默认最多 3 次尝试），每次冷启动保存独立尝试日志并严格拦截 `Oops`/`LINX_DIE`/`Unable to handle kernel`/`Kernel panic`，已接入 `chapter10-kernel.sh`、`chapter10-image.sh` 与 `tests/test-reboot-loop.sh`（由 `make qemu-paths-test` **4/4** 单测覆盖）。
