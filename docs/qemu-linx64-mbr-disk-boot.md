<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# QEMU (LFS-linx64) + QEMU virt 内置 MBR 磁盘引导 ROM 源码分析与启动全流程

> 版本：V1.1.0（2026-12-26）
> 目标：linx64（LFS 13.1-systemd，Linux 7.1.8-linx）
> 相关源码：`src/targets/linx64/qemu-linx/`、`src/targets/linx64/linux-7.1.8-linx/`、`patches/targets/linx64/qemu/0009-linx-disk-boot.patch`

本文从 **QEMU 源码、磁盘镜像布局、QEMU 复位/CPU 启动、Linux 内核入口、systemd/登录** 六个层面，用文本树说明 `QEMU (LFS-linx64)` 通过 **QEMU virt 内置 MBR 磁盘引导 ROM** 启动 LFS-linx64 的全流程。

## 1. 相关源码与补丁总览

```text
$WORKSPACE/
├── patches/targets/linx64/qemu/
│   ├── 0001-linux-user-sigtramp-a7.patch
│   ├── 0002-target-linx-nonfaulting-lookahead-peek.patch
│   ├── 0003-target-linx-preserve-icall-target-on-irq.patch
│   ├── 0004-target-linx-task-block-snapshot.patch
│   ├── 0005-target-linx-avoid-zero-size-tb-on-lookahead.patch
│   ├── 0006-linx-gdbstub.patch
│   ├── 0007-linx-gdbstub-breakpoint-bstart.patch
│   ├── 0008-linx-debugger-resume-pc-and-icall-target.patch
│   └── 0009-linx-disk-boot.patch                 # MBR 磁盘引导 ROM 核心补丁
├── scripts/
│   ├── build-qemu-static.sh                      # 打补丁 + 构建静态 qemu-linx64
│   ├── build-qemu-system-gtk.sh                  # 构建 GTK qemu-system-linx64
│   └── lfs/stages/chapter11-diskboot.sh          # 制作 lfs-linx-disk.img + L4 启动验证
├── src/targets/linx64/qemu-linx/                 # 已打补丁的 QEMU 源码树
│   ├── system/main.c                             # main()
│   ├── system/vl.c                               # qemu_init / qemu_init_board
│   ├── system/runstate.c                         # qemu_main_loop()
│   ├── accel/tcg/cpu-exec.c                      # cpu_exec / cpu_exec_loop
│   ├── hw/linx/virt.c                            # Linx virt 机器 + 磁盘引导 ROM
│   ├── target/linx/cpu.c                         # Linx CPU reset / exception / interrupt
│   ├── target/linx/translate.c                   # Linx 块 ISA TCG 翻译
│   ├── target/linx/helper.c                      # 特权/异常/系统指令辅助
│   └── target/linx/opcode_meta.h 等              # 指令解码/编码元数据
├── build/targets/linx64/host/qemu-system-gtk/
│   └── qemu-system-linx64                        # 当前运行窗口使用的 QEMU
├── build/targets/linx64/lfs-build/chapter11-diskboot/
│   ├── vmlinux-7.1.8-linx                       # strip-debug 内核 ELF（p1）
│   ├── rootfs-disk.img                           # fstab=/dev/vda2 的 rootfs 副本（p2）
│   └── lfs-linx-disk.img                         # MBR 根盘镜像
└── src/targets/linx64/linux-7.1.8-linx/         # 客体内核源码
    ├── arch/linx/kernel/head.S                   # _start / _start_kernel
    ├── arch/linx/kernel/setup.c                  # setup_arch / DTB/cmdline
    └── init/main.c                               # start_kernel -> kernel_init -> /sbin/init
```

## 2. 补丁 0009：内置 MBR 磁盘引导 ROM 的源码修改

```text
patches/targets/linx64/qemu/0009-linx-disk-boot.patch
├── hw/linx/virt.c
│   ├── 新增 #include "system/block-backend.h"
│   ├── 拆分 ELF 装载逻辑：
│   │   ├── 原 linx_load_elf(filename,...)
│   │   │   ├── g_file_get_contents(filename) 读文件
│   │   │   └── 调用 linx_load_elf_buf(buf,len,...)
│   │   └── 新 linx_load_elf_buf(buf,len,...)
│   │       ├── linx_validate_pto_isa_identity(buf,len,...) 校验 .note.pto.isa
│   │       └── ET_REL -> linx_load_elf64_rel / 其它 -> linx_load_elf64_exec
│   ├── 新增 linx_load_elf_disk(ram, ram_size, env, load_base, entry, image_end, errp)
│   │   ├── BlockBackend *blk = blk_by_name("vd0")
│   │   ├── blk_pread(blk, 0, 512, mbr, 0) 读取 MBR
│   │   ├── 校验 MBR 签名 0x55aa
│   │   ├── 读取 MBR 分区 1 表项（偏移 446）：
│   │   │   ├── type = mbr[446 + 4]（非 0）
│   │   │   ├── start_lba = ldl_le_p(mbr + 446 + 8)
│   │   │   └── sectors   = ldl_le_p(mbr + 446 + 12)
│   │   ├── boot_off = start_lba * 512
│   │   ├── boot_len = sectors * 512，上限 256 MiB
│   │   ├── g_try_malloc(boot_len)
│   │   ├── blk_pread(blk, boot_off, boot_len, buf, 0)
│   │   └── linx_load_elf_buf(buf, boot_len, ram, ram_size, env, load_base, ...)
│   ├── linx_virt_init() 修改：
│   │   ├── bool disk_boot = !machine->kernel_filename
│   │   ├── trace_linx_virt_load_kernel("<disk:vd0>") 或 kernel 文件名
│   │   ├── 每个 PE 的装载分支：
│   │   │   ├── disk_boot == true -> linx_load_elf_disk(...)
│   │   │   └── 否则 -> linx_load_elf(machine->kernel_filename,...)
│   │   └── 各 PE 的 entry/image_end 必须一致（Core4 检查）
└── system/vl.c
    └── qemu_validate_options()
        ├── 原逻辑：kernel_filename == NULL 时禁止 -append
        └── 新逻辑：仅当 machine_type != "virt" 时才禁止 -append
            （允许 Linx virt 无 -kernel 时用 -append 传磁盘启动 cmdline）
```

## 3. QEMU 启动主流程源码树

```text
QEMU (LFS-linx64) 进程
└── system/main.c: main(argc, argv)
    ├── qemu_init(argc, argv)                         # system/vl.c
    │   ├── qemu_init_subsystems()
    │   ├── 解析命令行 / machine_opts
    │   │   ├── -machine virt
    │   │   ├── -m 512M
    │   │   ├── -smp 1
    │   │   ├── -drive if=none,id=vd0,file=lfs-linx-disk.img,format=raw,snapshot=on
    │   │   ├── -device virtio-blk-device,drive=vd0
    │   │   ├── -netdev user,id=n0 -device virtio-net-device,netdev=n0
    │   │   ├── -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1
    │   │   │           root=/dev/vda2 rw init=/sbin/init'
    │   │   ├── -bios none
    │   │   └── -display gtk -serial chardev:serhub
    │   ├── qemu_validate_options(machine_opts)
    │   │   ├── kernel_filename == NULL
    │   │   ├── machine_type == "virt" -> 允许 -append（patch 0009）
    │   │   └── -initrd / -shim 仍要求 -kernel（本次未使用）
    │   ├── qemu_create_machine(machine_opts_dict)
    │   │   └── 创建 LinxVirtMachineState（TYPE_LINX_VIRT_MACHINE = "virt"）
    │   ├── qemu_init_board()
    │   │   └── machine_run_board_init()
    │   │       └── MachineClass::init = linx_virt_init()   # hw/linx/virt.c
    │   └── qemu_init_displays()
    │       └── GTK 窗口 + serial VC（显示 serial0 文本控制台）
    ├── qemu_default_main()
    │   └── qemu_main_loop()                          # system/runstate.c
    │       └── while (!main_loop_should_exit())
    │           └── main_loop_wait()                  # vCPU/IO/定时器事件循环
    └── qemu_cleanup(status)
```

## 4. `linx_virt_init()`：机器初始化与磁盘引导核心

```text
hw/linx/virt.c
├── MachineClass 注册
│   ├── TYPE_LINX_VIRT_MACHINE = MACHINE_TYPE_NAME("virt")
│   ├── mc->init = linx_virt_init
│   ├── mc->default_cpu_type = TYPE_LINX_CPU_LINX
│   ├── mc->default_cpus = 1
│   ├── mc->max_cpus = 4
│   ├── mc->default_ram_id = "linx.virt.ram"
│   └── mc->default_ram_size = 128 MiB（命令行 -m 512M 覆盖）
│
└── linx_virt_init(MachineState *machine)
    ├── 检查 -smp
    │   ├── 只允许 1 PE 或 Core4（4）
    │   └── Core4 要求 threads==1
    ├── 设置 pe_count = machine->smp.cpus
    ├── load_base = 0x10000
    ├── disk_boot = (machine->kernel_filename == NULL)
    │   └── 本窗口无 -kernel -> disk_boot = true
    ├── 内存：
    │   └── memory_region_add_subregion(get_system_memory(), 0, machine->ram)
    │       s->dfx_ram_ptr = memory_region_get_ram_ptr(machine->ram)
    ├── 可选 DFX 区域：
    │   ├── cross_model_dump / cross_model_tile_dump
    │   └── dfx_memwatch MMIO region
    ├── 创建 CPU（每个 PE）：
    │   ├── cpu_create(machine->cpu_type) -> LinxCPU
    │   ├── s->cpu[pe]->boot_pe_id = pe
    │   └── s->cpu[pe]->core4 = &s->core4
    ├── 初始化 UART：
    │   └── linx_uart_init(&s->uart, s->cpu[0])
    │       ├── MMIO 0x10000000 / size 0x100
    │       ├── chardev = serial_hd(0)（即 -serial chardev:serhub）
    │       ├── qemu_chr_fe_set_handlers(..., linx_uart_can_receive,
    │       │                              linx_uart_receive, ...)
    │       └── qemu_chr_fe_set_echo(..., false)
    ├── 初始化 4 个 virtio-mmio 槽：
    │   ├── 基址 LINX_VIRTIO_MMIO_BASE = 0x30001000
    │   ├── stride 0x200，size 0x200，IRQ base 8
    │   ├── qdev_new(TYPE_VIRTIO_MMIO)
    │   ├── force-legacy=false, ioeventfd=false, format_transport_address=true
    │   ├── sysbus_realize_and_unref / sysbus_mmio_map
    │   └── sysbus_connect_irq(..., linx_virt_set_irq)
    │       （-device virtio-blk-device,drive=vd0 挂接到 virtio-mmio 总线）
    ├── 装载内核（每个 PE）：
    │   ├── disk_boot == true
    │   │   └── linx_load_elf_disk(ram, ram_size, &s->cpu[pe]->env,
    │   │                           load_base, &pe_entry, &pe_image_end, &error_fatal)
    │   └── disk_boot == false
    │       └── linx_load_elf(machine->kernel_filename, ...)
    ├── 记录 entry / image_end；多 PE 时校验一致
    ├── 可选 initrd：
    │   ├── 仅 machine->initrd_filename 存在时加载（本次无 -initrd）
    │   └── initrd_base = align_up(image_end, 2 MiB)
    ├── 构建 FDT：
    │   └── linx_virt_get_fdt() -> linx_virt_build_fdt()
    │       ├── / compatible = "qemu,linx-virt"
    │       ├── /chosen
    │       │   ├── bootargs = machine->kernel_cmdline（即 -append）
    │       │   ├── stdout-path = "serial0"
    │       │   └── rng-seed
    │       ├── /memory@0 reg：按 UART / finisher / virtio-mmio 挖洞
    │       ├── /cpus/cpu@0：compatible="linx"，timebase=1 GHz
    │       ├── /cpus/cpu@0/interrupt-controller：phandle=1
    │       ├── /soc/serial@10000000：compatible="linx,virt-uart"
    │       ├── /soc/timer：compatible="linx,linx-timer"
    │       ├── /soc/virtio_mmio@30001000..：compatible="virtio,mmio"
    │       └── /aliases/serial0 = serial 节点
    ├── RAM 布局计算：
    │   ├── cur = align_up(image_end, 2 MiB)
    │   ├── tramp = (ram_size - 8) & ~0xf
    │   ├── sp = (tramp - 64 KiB) & ~0xf       # LINX_VIRT_PE_STACK_SIZE=0x10000
    │   ├── stack_bottom = sp - pe_count * 64 KiB
    │   ├── fdt_addr = (stack_bottom - fdt_size - 64 KiB) & ~0xf
    │   ├── memcpy(ram + fdt_addr, fdt, fdt_size)
    │   └── qemu_fdt_randomize_seeds 注册
    ├── 写退出 trampoline（ram + tramp）：
    │   └── C.BSTART (FALL); EBREAK imm=0; C.BSTOP
    ├── 保存机器状态：
    │   ├── s->entry = entry
    │   ├── s->initial_sp = sp
    │   ├── s->exit_trampoline = tramp
    │   ├── s->fdt_addr = fdt_addr
    │   └── 各 CPU 的 boot_pc / boot_sp / boot_ra / boot_a0 / boot_a1 / boot_a2
    └── qemu_register_reset(linx_virt_reset, s)
```

## 5. `linx_load_elf_disk()` 与 ELF 装载源码树

```text
hw/linx/virt.c
├── linx_load_elf_disk(ram, ram_size, env, load_base, entry, image_end, errp)
│   ├── BlockBackend *blk = blk_by_name("vd0")
│   ├── blk_pread(blk, 0, 512, mbr, 0)
│   ├── 校验 mbr[510]==0x55 && mbr[511]==0xaa
│   ├── 读取 p1（偏移 446）：
│   │   ├── if mbr[446+4] == 0 -> 报错 "boot disk partition 1 is empty"
│   │   ├── start_lba = ldl_le_p(mbr + 446 + 8)
│   │   └── sectors   = ldl_le_p(mbr + 446 + 12)
│   ├── boot_off = start_lba * 512
│   ├── boot_len = sectors * 512
│   │   └── 范围校验：0 < boot_len <= 256 MiB
│   ├── buf = g_try_malloc(boot_len)
│   ├── blk_pread(blk, boot_off, boot_len, buf, 0)
│   ├── linx_load_elf_buf(buf, boot_len, ram, ram_size, env, load_base,
│   │                    entry, image_end, errp)
│   └── g_free(buf)
│
├── linx_load_elf_buf(buf, len, ram, ram_size, env, load_base, entry, image_end, errp)
│   ├── linx_validate_pto_isa_identity(buf, len, errp)
│   │   ├── 查找 .note.pto.isa / PTO note
│   │   ├── 要求 release=0.58.6、encoding_abi=pto-isa-0.58.6-mode-function-v1
│   │   └── identity 缺失/混合/不匹配 -> fail-closed 拒绝装载
│   └── 按 ELF 类型分支（TARGET_LONG_BITS==64）：
│       ├── ET_REL -> linx_load_elf64_rel(...)
│       └── 其它（ET_EXEC/ET_DYN）-> linx_load_elf64_exec(...)
│
└── linx_load_elf64_exec(buf, len, ram, ram_size, load_base, entry, image_end, errp)
    ├── 检查 ELF header：ELF64、小端、ET_EXEC/ET_DYN、program header 范围
    ├── 扫描 PT_LOAD：
    │   ├── p_paddr != 0 或 p_vaddr != p_paddr -> use_phys_layout=true
    │   ├── 计算 min_load
    │   └── ET_DYN 且 min_load < load_base -> 计算 load bias
    ├── 复制每个 PT_LOAD 段：
    │   ├── 校验 p_offset+p_filesz 与 filesz<=memsz
    │   ├── seg_start = (p_paddr 或 p_vaddr) + bias
    │   ├── memcpy(ram + seg_start, buf + p_offset, p_filesz)
    │   └── memset(ram + seg_start + p_filesz, 0, memsz - filesz)
    ├── 解析 entry：
    │   ├── ET_EXEC/ET_DYN：e_entry + bias
    │   ├── use_phys_layout：按 p_vaddr 所在段映射到 p_paddr
    │   └── 边界检查 entry + 2 <= ram_size
    ├── 定位 entry 所在段
    ├── *entry = linx_ensure_bstart(ram, ram_size, entry_addr, entry_seg_start)
    │   └── 必要时向前找块头；校验入口为 BSTART/合法块指令
    ├── *image_end = end
    └── 返回 true
```

## 6. 复位与 CPU 首次执行

```text
linx_virt_reset(void *opaque)                # hw/linx/virt.c
├── 校验 s->entry_valid
├── linx_core4_reset(&s->core4)
└── for pe = 0 .. pe_count-1:
    ├── CPULinxState *env = &s->cpu[pe]->env
    ├── cpu_reset(CPU(s->cpu[pe]))
    │   └── target/linx/cpu.c: linx_cpu_reset_hold()
    │       ├── memset(env, 0, ...)
    │       ├── linx_first_use_reset(env)
    │       ├── env->pc = cpu->boot_pc
    │       ├── env->gpr[SP] = cpu->boot_sp
    │       ├── env->gpr[RA] = cpu->boot_ra
    │       ├── env->gpr[A0/A1/A2] = cpu->boot_a0/a1/a2
    │       ├── env->pe_id = cpu->boot_pe_id
    │       ├── fcsr/acr = 0；浮点异常/舍入/NaN 复位
    │       └── 取消 pending timer
    ├── env->pc = s->entry
    ├── env->gpr[SP] = s->initial_sp - pe * 64 KiB
    ├── env->gpr[RA] = s->exit_trampoline
    ├── env->gpr[ZERO] = 0
    ├── env->gpr[A0] = pe
    ├── env->gpr[A1] = s->fdt_addr
    ├── env->gpr[A2] = 0
    └── env->pe_id = pe

CPU 执行路径：
└── accel/tcg/cpu-exec.c
    ├── cpu_exec(CPUState *cpu)
    ├── cpu_exec_loop()
    │   ├── tb_find() / tb_lookup() 查找 TranslationBlock
    │   ├── 未命中 -> target/linx/translate.c 生成 TCG
    │   └── cpu_loop_exec_tb() 执行 TB
    ├── Linx CPU 异常/中断：
    │   ├── target/linx/cpu.c: linx_cpu_exec_interrupt()
    │   └── 通过 SSR_IPENDING / CPU_INTERRUPT_HARD 注入
    └── MMIO 访问：
        ├── UART 0x10000000 -> hw/linx/virt.c: linx_uart_read/write
        ├── virtio-mmio 0x30001000.. -> virtio-blk 后端 vd0
        └── 中断 IRQ 8..11 -> linx_virt_set_irq()
```

## 7. 磁盘镜像与 MBR 布局

```text
build/targets/linx64/lfs-build/chapter11-diskboot/lfs-linx-disk.img
├── LBA 0：512 字节 MBR
│   ├── [446..461] 分区 1 表项
│   │   ├── type = 0xea（raw ELF kernel）
│   │   ├── start_lba = 2048
│   │   ├── sectors   = 131072（64 MiB）
│   │   └── 内容：strip-debug 的 vmlinux-7.1.8-linx ELF
│   ├── [462..477] 分区 2 表项
│   │   ├── type = 0x83（Linux ext4）
│   │   ├── start_lba = 133120
│   │   ├── sectors   = 8388608（4 GiB）
│   │   └── 内容：rootfs-disk.img（fstab 根=/dev/vda2）
│   └── [510..511] = 0x55 0xaa
├── LBA 2048 .. 133119：内核 ELF 分区（p1）
└── LBA 133120 ..：ext4 根分区（p2）
    ├── /sbin/init -> /usr/lib/systemd/systemd
    ├── /etc/systemd/system/serial-getty@ttyS0.service.d/login.conf
    ├── /etc/systemd/system/multi-user.target.wants/systemd-networkd.service
    ├── /etc/systemd/system/sysinit.target.wants/systemd-resolved.service
    ├── /etc/systemd/network/10-eth0.network、10-lo.network
    ├── /etc/fstab：/dev/vda2 / ext4 defaults 0 0
    └── 目标 gcc/g++、gdb/gdbserver、vim、psmisc、网络工具等
```

## 8. 客体内核到登录：完整启动链

```text
QEMU 装载并复位 CPU
└── env->pc = vmlinux _start；A1 = FDT 地址；SP = 初始栈
    │
    ▼
arch/linx/kernel/head.S
├── ENTRY(_start)                       # 偏移 20
│   └── block_next_direct _start_kernel
└── ENTRY(_start_kernel)                # 偏移 240
    ├── 屏蔽中断：SSR_ECONFIG / SSR_IPENDING 清零
    ├── 设置全局指针 GP = __global_pointer$
    ├── 保存 A0(hart id) -> s0 -> boot_cpu_hartid
    ├── 保存 A1(DTB 地址) -> s1
    ├── setup_vm：建立早期页表
    ├── 设置 init_thread_union + THREAD_SIZE 栈
    ├── 处理 MMU 重定位（linx_relocate_inline / 页表切换）
    ├── 设置 SSR_EVBASE = handle_exception
    ├── 设置 SSR_TP = init_task
    ├── 切换到高内核虚拟地址别名
    └── 跳转 start_kernel（init/main.c）
        │
        ▼
init/main.c: start_kernel()
├── setup_arch()                         # arch/linx/kernel/setup.c
│   ├── early_init_dt_scan(dtb_early_va, dtb_early_pa)
│   ├── 解析 /chosen/bootargs：
│   │   "lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1
│   │    root=/dev/vda2 rw init=/sbin/init"
│   ├── 解析 /memory@0、/cpus、/soc/serial@10000000、
│   │   /soc/timer、/soc/virtio_mmio@...
│   └── 初始化中断/定时器/内存管理
├── mm_init / sched_init / rest_init
└── kernel_init()
    ├── 执行 /sbin/init（符号链接 -> /usr/lib/systemd/systemd）
    └── PID 1 = systemd
        │
        ▼
systemd
├── 读取内核 cmdline：root=/dev/vda2 rw init=/sbin/init
├── 挂载 /dev/vda2（virtio-blk-device 驱动）
│   └── virtio-mmio@0x30001000 -> QEMU virtio-blk 后端 vd0
├── 启动基础 target / 服务：
│   ├── systemd-networkd（10-eth0 / 10-lo）
│   ├── systemd-resolved（stub 127.0.0.53）
│   ├── systemd-logind / D-Bus
│   └── serial-getty@ttyS0.service
│       └── /usr/sbin/agetty -> /bin/login
├── 串口输出/输入：
│   ├── guest 写 UART 0x10000000 -> hw/linx/virt.c linx_uart_write
│   │   -> qemu_chr_fe_write_all -> chardev hub
│   │   -> GTK serial VC + console.sock + serial.log
│   └── 键盘/控制台输入 -> linx_uart_receive -> guest ttyS0
└── 登录提示：linx login:
    └── 输入 root / linx -> /bin/login -> bash-5.3#
```

## 9. GTK 图形窗口交互启动参考命令与源码路径对应关系

```text
GTK 窗口交互启动参考（参见 scripts/run-lfs-gtk.sh）
└── build/targets/linx64/host/qemu-system-gtk/qemu-system-linx64
    ├── -machine virt
    │   └── hw/linx/virt.c: TYPE_LINX_VIRT_MACHINE("virt") -> linx_virt_init
    ├── -m 512M / -smp 1
    │   └── machine->ram=512M；pe_count=1
    ├── -drive if=none,id=vd0,file=lfs-linx-disk.img,format=raw,snapshot=on
    │   └── BlockBackend 名称 "vd0"
    ├── -device virtio-blk-device,drive=vd0
    │   └── virtio-mmio 总线 + IRQ 8..11
    ├── -netdev user,id=n0 -device virtio-net-device,netdev=n0
    ├── -append 'lpj=1000000 loglevel=2 console=ttyS0 earlycon panic=-1
    │           root=/dev/vda2 rw init=/sbin/init'
    │   └── system/vl.c patch 0009 允许无 -kernel 时传入
    │       -> FDT /chosen/bootargs
    ├── -bios none
    │   └── 无 UEFI/BIOS；走 linx virt 内置 MBR 磁盘引导 ROM
    ├── -display gtk
    │   └── QEMU GTK 窗口（serial0 VC，100x40）
    ├── -serial chardev:serhub
    │   └── hub = vc + socket(console.sock) + logfile(serial.log)
    └── -monitor unix=monitor.sock
        └── QEMU monitor（可选调试）

最终启动结果：
  OVMF/GRUB 不存在
  -> QEMU linx_virt_init: 无 kernel_filename -> disk_boot
  -> linx_load_elf_disk(): vd0 MBR p1 -> vmlinux-7.1.8-linx ELF
  -> CPU reset: PC = kernel _start, A1 = FDT
  -> Linux 7.1.8-linx -> systemd -> serial-getty -> root/linx 登录 -> bash-5.3#
```

## 10. 关键源码位置索引

```text
hw/linx/virt.c
├── linx_uart_read/write / linx_uart_init                 # UART MMIO 与 chardev
├── linx_virt_set_irq                                     # virtio IRQ -> SSR_IPENDING
├── linx_fdt_set_memory_reg / linx_virt_build_fdt         # FDT 生成
├── linx_load_elf_disk                                    # MBR 分区 1 -> ELF buffer
├── linx_load_elf_buf / linx_load_elf64_exec              # PTO note 校验 + ELF 装载
├── linx_virt_reset                                       # CPU PC/SP/RA/A0-A2 初始化
├── linx_virt_init                                        # 机器初始化主流程
└── linx_virt_machine_class_init / type_init              # "virt" 机器注册

system/main.c: main -> qemu_init -> qemu_main_loop
system/vl.c: qemu_init / qemu_validate_options / qemu_init_board
system/runstate.c: qemu_main_loop
accel/tcg/cpu-exec.c: cpu_exec / cpu_exec_loop / cpu_loop_exec_tb
target/linx/cpu.c: linx_cpu_reset_hold / linx_cpu_exec_interrupt
target/linx/translate.c: Linx 指令 TCG 翻译
src/targets/linx64/linux-7.1.8-linx/arch/linx/kernel/head.S: _start / _start_kernel
src/targets/linx64/linux-7.1.8-linx/arch/linx/kernel/setup.c: setup_arch
src/targets/linx64/linux-7.1.8-linx/init/main.c: start_kernel -> kernel_init
scripts/lfs/stages/chapter11-diskboot.sh: 生成 lfs-linx-disk.img 并验证 L4 启动
patches/targets/linx64/qemu/0009-linx-disk-boot.patch: 磁盘引导 ROM 补丁
```
