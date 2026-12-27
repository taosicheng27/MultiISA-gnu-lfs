<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# LinxISA 64-bit ELF psABI 工程规范（V1.1.0）

- 状态：**工程规范**，用于 GCC / Binutils / glibc / GDB 四方对齐。当前实现（`V1.1.0`）已通过 GCC/Binutils/glibc/GDB/LFS 全链路回归。
- 基线：LinxISA v0.58.6；LLVM fork `3d79447`；Linux `7.1.8-linx`（`arch/linx`）；musl `arch/linx64`；glibc Linx fork `34132ac`。
- 原则：**以 LLVM 后端代码、Linux UAPI 与仓内回归测试为准**，本规范与工具链实现严格保持同步。
- 参考：
  - `config/isa/linxisa-v0.58.json`（部署副本 `vendor/isa/linxisa-v0.58.json`）
  - 上游锁定参考源码（见 `config/upstream-repos.tsv` 与 `config/external-sources.tsv`）：`LinxISA/llvm-project`（`3d79447`：`llvm/lib/Target/LinxISA/`、`lld/ELF/Arch/LinxISA.cpp`）、官方 `linux-7.1.8.tar.xz` + `patches/targets/linx64/kernel-7.1.8/`（`arch/linx/include/uapi/asm/`、`fs/binfmt_elf.c`）、`LinxISA/musl`（`d99ce8f`：`arch/linx64/`）
  - 本工作区构建工作树：`src/targets/linx64/linux-7.1.8-linx/arch/linx/`、`patches/targets/linx64/glibc/`

---

## 1. 目标与对象格式

| 项 | 值 |
|---|---|
| 目标三元组 | `linx64-unknown-linux-gnu`（LFS 可用 `linx64-lfs-linux-gnu`） |
| 架构 | LinxISA 64-bit（linx64），小端 |
| 对象格式 | ELF64 LE |
| `e_machine` | `EM_LINXISA = 233`（`0xE9`） |
| `e_flags` | `0`（与 LLD 输出一致，当前无扩展 ABI 标志位） |
| 默认 ABI | LP64；`long double` 草案为 16 字节（当前 GCC 软浮点实现映射为 8 字节 DFmode，见 §6.1） |
| 浮点 ABI | **soft-float**（平台 `CONFIG_FPU=n`；f32/f64 放 GPR，调用 `__adddf3` 等） |
| 动态加载器 | `/lib/ld-linux-linx64.so.1`（clang `Linux.cpp` 的选择；GNU ld `.interp` 同值；glibc 2.44 已按此名安装并验证） |
| 代码模型 | `medlow`/`medany`（PC-relative `ADDTPC` + `ADDI` HI20/LO12 寻址，覆盖 ±2 GiB） |

---

## 2. 数据类型与对齐

| C 类型 | 字节 | 对齐 | 说明 |
|---|---:|---:|---|
| `char` / `unsigned char` | 1 | 1 | 在寄存器中：char 零扩展；signed char 符号扩展 |
| `short` / `unsigned short` | 2 | 2 | short 符号扩展；unsigned short 零扩展 |
| `int` / `unsigned int` | 4 | 4 | **在 64 位寄存器中符号扩展**（含 unsigned） |
| `long` / `unsigned long` | 8 | 8 | |
| `long long` | 8 | 8 | |
| `void *` | 8 | 8 | |
| `float` | 4 | 4 | 软浮点；放 GPR |
| `double` | 8 | 8 | 软浮点；放 GPR |
| `long double` | 8（bring-up） | 8 | 草案 ABI 为 16 字节 TFmode（GPR 对）；GCC bring-up 暂时等同 `double`（DFmode），见 §6.1 |
| `__int128` | 16 | 16 | TImode；GPR 对；libgcc `__multi3`/`__divti3` 等 |

规则：

1. 自然对齐。
2. 32 位值（包括 `unsigned int`）在寄存器中必须是 64 位符号扩展；GCC 必须在 32 位运算后显式做符号扩展。
3. 小于指针宽度的参数放在参数寄存器的低位；栈上传参时，在小端下放在指针字的低地址。
4. 2×XLEN 的基本类型在栈上自然对齐；在寄存器中占用**对齐的奇偶寄存器对**，偶寄存器放低位。
5. 所有结构体/联合体（无论大小）统一按不可见引用传递（对齐 LLVM `DefaultABIInfo` 的 `byval`/`sret` 规则，见 §5.1–§5.2）。

---

## 3. 寄存器

### 3.1 标量 GPR（24 个）

| 编号 | ABI 名 | DWARF | 角色 | 保存方 |
|---:|---|---:|---|---|
| 0 | `zero` | 0 | 常量 0 | — |
| 1 | `sp` | 1 | 栈指针，16B 对齐 | callee |
| 2–9 | `a0`–`a7` | 2–9 | 参数/返回（a0,a1） | caller |
| 10 | `ra` | 10 | 返回地址 | caller（被调用者按需保存） |
| 11–19 | `s0`–`s8` | 11–19 | callee-saved | callee |
| 20–23 | `x0`–`x3` | 20–23 | caller scratch；也是 ICALL 合法目标 | caller |

注意：

- LLVM 的 `CSR_Linx = ra + s0..s8`；`setjmp` 保存 9 个 s 寄存器 + sp/ra。
- 文档把 `r11` 称为 `fp(s0)`，但 **LLVM 实际用 `r18 (s8)` 作 frame pointer**（`LinxISARegisterInfo.cpp`）。GCC 需要 FP 时与 LLVM 对齐；不需要时不要固定占用 r18。
- `x0–x3` 被 libc syscall stub 用作 scratch；调用方必须视为 clobbered。
- 没有 GP（global pointer）寄存器；没有 TP GPR（见 §6）。

### 3.2 队列伪寄存器（不在 C ABI 中）

`t#1..t#4`（编码 24–27）、`u#1..u#4`（编码 28–31）是块内数据流队列快照；作为目标是 push（`->t`/`->u`），作为源是 snapshot。它们是**块内临时资源**，不是跨函数 ABI 的一部分。GCC 第一版不使用；如需使用，必须理解块继承规则。

### 3.3 Tile/共享寄存器

32 个 tile 寄存器（T/U/M/N × 8）和 64 个 Shared 寄存器（S0–S63）属于 tile/vector 扩展，不在标量 C ABI 中。GCC 第一版不支持。

---

## 4. 栈与帧

- 栈向下增长；`sp` 在调用边界始终 **16B 对齐**。
- **无 red zone**。
- 无 delay slot。
- 参数区：前 8 个整型/指针参数走 a0–a7；其余在栈上，8B 槽/8B 对齐；`sp` 指向第一个未入寄存器参数（进入函数时）。
- 返回地址 `ra` 是普通 GPR；调用 header 会写 `ra`。函数若自身再调用，需要在序言保存 `ra`。
- 帧指针可选；LLVM 在 `hasFP`（var-size/frame-address-taken）时用 `r18 (s8)`，并 `ADDIri r18, sp, 0`。
- 第一版 GCC 建议：常规 prologue/epilogue + `C.BSTART.STD RET` + `setc.tgt ra` + `C.BSTOP`；**不需要** `FENTRY`/`FRET.STK`（已实测可行，见 §7）。
- 后续为性能/ABI 一致性可改用 `FENTRY [ra ~ sN], sp!, size` / `FRET.STK`；届时需精确复刻其保存区布局与 CFI。

---

## 5. 调用约定

以下结论以锁定上游 `LinxISA/llvm-project`（`3d79447`）源码 `llvm/lib/Target/LinxISA/LinxISACallingConv.td`
（`CC_Linx64`/`RetCC_Linx64`）为准，并用 Linx Clang 23 生成的 `-O1` 目标文件与 `tests/test-gcc-cc1.sh` 双向混链测试逐项核对。

### 5.1 参数

- 前 8 个整型/指针参数：`a0`–`a7`（`R2`–`R9`）。
- 溢出参数：栈，8B 槽、8B 对齐（`CCAssignToStack<8,8>`）。
- `i1/i8/i16/i32` 在 linx64 提升为 i64（`CCPromoteToType<i64>`）；
  GCC 中对应 `PROMOTE_FUNCTION_MODE` 全量提升到 DImode。
- 浮点参数：**走整数寄存器**（soft-float，`f32→i32`、`f64→i64`
  bitcast），不占用独立 FP 寄存器。
- 结构体/union：**全部按不可见引用传递**（LLVM `DefaultABIInfo` 对
  aggregate 统一 `byval`）：
  - 调用者复制实参，把地址放进下一个整型参数寄存器（或栈槽）；
  - GCC 侧 `TARGET_PASS_BY_REFERENCE` 对所有 `AGGREGATE_TYPE_P` 返回真，
    callee 不复制（`callee_copies = false`）；
  - 任何大小（包括 1 字节）都走这条路径，没有“小结构体进寄存器”的特例。
- `varargs`：**整个参数表**都在栈上，固定参数也不例外——LLVM 的
  `CCIfVarArg` 以“函数是变参”为条件，作用于所有参数。实测
  `int sum(int n, ...)` 的 callee 从 `[sp+24]`（incoming+0）读 `n`。
  - 槽位按自然大小/对齐：i32 4B/4B 对齐（`CCAssignToStack<4,4>`），
    i64/指针 8B/8B；
  - `i8/i16` 先提升到 i32；
  - GCC 侧 `CUMULATIVE_ARGS` 记录 `variadic`，此类调用的
    `FUNCTION_ARG` 一律返回空（全部走栈），`FUNCTION_ARG_BOUNDARY`
    对 ≤4B 的模式返回 32；
  - 因此变参函数的固定 `int` 参数也占 4B 槽（与 GCC 非变参函数的
    8B 提升槽不同）。
- 2×XLEN 参数在寄存器中需对齐的奇偶寄存器对，偶寄存器放低位
  （LLVM 侧 `CCAssignToReg` 无此规则，待后续按实测补充）。

### 5.2 返回

- 标量返回值在 `a0`（第二个值 `a1`）。
- **所有聚合返回都走 sret**：调用者分配缓冲区，隐藏指针作为隐式第一
  参数放入 `a0`（LLVM `DefaultABIInfo` 的 sret 行为；1 字节结构体也
  一样）。GCC 侧 `TARGET_RETURN_IN_MEMORY` 对所有 aggregate 返回真，
  `FUNCTION_VALUE` 对聚合返回 Pmode 的 `a0`。
- 隐藏指针与普通参数一起排序：`struct S give(int x)` 的 callee 看到
  `a0 = &buf`、`a1 = x`。

### 5.3 寄存器保存

- callee-saved：`ra`、`s0`–`s8`、`sp`（按需）。
- caller-saved：`a0`–`a7`、`x0`–`x3`、条件标志。
- `ra` 由调用 header 写入；被调用者若再调用需要保存。

### 5.4 变参

- `va_list` = `void *`（LLVM `clang/lib/Basic/Targets/LinxISA.h`）。
- `va_start` 指向最后一个具名参数的**自然尺寸槽**之后的第一个字节
  （clang 实测：`sum(int n,...)` 的 `ap = incoming + 4`；
  `vmix(int a, long b, ...)` 的 `ap = incoming + 16`）。
- `va_arg` 按类型自然对齐推进：i32 4B/4B，i64/指针 8B/8B，
  聚合按 byval 指针（8B）读取后解引用。
- GCC 侧：`PARM_BOUNDARY = 32` 给出 4B 的基准步长，
  `TARGET_FUNCTION_ARG_BOUNDARY` 对 8B 类型返回 64 触发动态 8B 对齐；
  `va_list` 与 `va_start` 用标准实现（`std_expand_builtin_va_start` /
  `std_gimplify_va_arg_expr`）。
- `long double`/`__int128` 未实现（后端无对应模式）。

### 5.5 栈对齐

- 调用点 `sp` 16B 对齐（LLVM `alignTo(NumBytes, 16)`；`TargetFrameLowering(..., Align(16), 0)`）。
- 叶子函数若无需栈，可不动 sp。

---

## 6. 浮点与 TLS

### 6.1 浮点

- 平台 `CONFIG_FPU=n`；GCC 使用软浮点。SF/DF 值就是 GPR 里的原始位模式
  （`movsf`/`movdf` 走整数搬移，常量物化为位模式）。
- **Bring-up 差异**：GCC 侧 `long double` 目前与 `double` 同为 64 位
  （`TARGET_C_MODE_FOR_FLOATING_TYPE` 返回 DFmode，glibc 以
  `long-double-fcts=no` 构建，见 `sysdeps/linx/Makefile`）。clang ABI 的
  `long double` 是 binary128；后端还没有 128 位模式，待后续补齐
  （TImode/TFmode + Q soft-fp）。`long double` 参数的跨编译器互操作因此
  暂不支持。
- LLVM 对 `double` 运算发 `__muldf3`/`__adddf3`/`__divdf3` 等；GCC 的
  libgcc soft-fp 提供同名符号（`libgcc/config/linx/sfp-machine.h` +
  `t-softfp-sfdf`）。
- glibc `sysdeps/linx/bits/fenv.h` 针对无硬件 FPU 配置仅定义 `FE_TONEAREST` 与 `FE_ALL_EXCEPT=0`。
- `float`/`double` 参数仍走整数寄存器；返回也走 a0（DF 在 a0）。

### 6.2 线程局部存储（TLS）

- 没有通用寄存器 TP；线程指针固定为系统状态寄存器 **SSR index `0x0000`（TP）**，通过 `ssrget 0, ->rd` / `ssrset 0, rs` 访问。
- 内核在 `clone`/`clone3`（`CLONE_SETTLS`）与上下文切换中自动维护 `SSR 0`；glibc `sysdeps/linx/thread_pointer.h` 与 `TLS_INIT_TP`（`TLS_DTV_AT_TP` 布局）均直接读写 `SSR 0`。
- **GCC `V1.0.0` 多线程 TLS 实现**（`patches/targets/linx64/gcc/0003-linx-jump-table-tls.patch`）：
  - 主程序与静态/PIE/static-PIE 模块原生支持 **`local-exec` 与 `initial-exec`** 模型：可执行文件主 TLS 块起始于 `TP + 0`，符号地址由 `ssrget 0` 加模块内 PC-relative 偏移 `(symbol - __tdata_start)` 直接计算，已通过 `tests/test-tls.sh`（11/11，含 `pthread` 多线程并发隔离）验证；
  - 跨 `dlopen` 共享库的 `global-dynamic` / `local-dynamic`（`__tls_get_addr`）留待后续扩展，当前共享 `libc.so` 内部采用 `initial-exec` / 模块内直接寻址过渡。

### 6.3 原子与帧指针（bring-up）

- `__atomic_*` 由原生 `casw/casd.aqrl` 实现（`atomic_compare_and_swap` 模式，
  4/8B）；exchange/fetch-op 由中端用 CAS 循环合成。所有内存序按 `.aqrl`
  （顺序一致）编码。
- 普通函数按 sp 相对寻址、无硬帧指针；当 GCC 认为需要稳定帧指针
  （`alloca`、`__builtin_frame_address`、EH return）时，序言在保存现场后
  置 `s8 = sp`，伪帧指针改消除到 `s8`；`EH_RETURN_DATA_REGNO` 用 a0/a1，
  栈调整寄存器为 a2。

---

## 7. 块结构与控制流 ABI

### 7.1 基本模型

- 每个基本块 = **header + body**；header 在块首，branch/call 在块尾生效。
- header 类型：
  - `C.BSTART.STD`：fallthrough
  - `C.BSTART DIRECT, target`：无条件跳转
  - `C.BSTART COND, target`：条件跳转（条件由块尾 `setc` 设置）
  - `HL.BSTART.STD CALL, target, ra=retlabel`：直接调用
  - `C.BSTART.STD ICALL`：间接调用
  - `C.BSTART.STD RET`：返回
  - `C.BSTART.STD IND`：间接跳转
- 条件块：`setc.<cond>` 必须是块体最后一条非 header 指令；header 的 `COND` 消费该条件。
- 调用是块终止符：调用前切块，返回点是一个新的块；`ra=retlabel`。
- 返回/间接块必须以 `C.BSTOP` 结束：
  ```asm
  C.BSTART.STD RET
      setc.tgt ra
      c.bstop
  ```
  实测缺少 `c.bstop` 会 SIGILL。
- 直接调用/条件/直接分支块不需要额外 `C.BSTOP`；下一个 header 终止当前块。
- `setc.tgt` 的目标必须是合法 GPR；间接目标必须落在 block-start marker 上，否则 fault。
- `FENTRY`/`FRET.STK` 是硬件宏；LLVM 使用它们。手工 `C.BSTART.STD` + 常规序言 + `RET` 块也可行（已实测）。
- 队列 `t/u` 可选；GCC 第一版使用直接 GPR 目标，避免队列状态。

### 7.2 GCC 建议

- 第一版：函数入口 `C.BSTART.STD`，常规序言，`RET` 块 + `setc.tgt ra` + `C.BSTOP`。
- 块化 pass 在 `final` 前完成切块/header/`setc`/`BSTOP`。
- 后续：`FENTRY`/`FRET.STK` 作为性能/ABI 选项。

---

## 8. 系统调用 ABI

| 项 | 规则 |
|---|---|
| 编号寄存器 | `a7` |
| 参数 | `a0`–`a5` |
| 返回 | `a0`（负 errno 表示错误） |
| 陷入指令 | `acrc 1` |
| 强制序列 | `acrc 1` 后必须紧跟 `c.bstop`；随后新开 `C.BSTART` 块 |
| 编号表 | generic asm-generic（RISC-V 形状）；`__NR_syscalls=470`；`__NR_riscv_flush_icache=259` |
| 32-bit compat | 无 |
| 主要编号 | `openat=56`, `close=57`, `read=63`, `write=64`, `exit=93`, `exit_group=94`, `clone=220`, `clone3=435`, `futex=98`, `epoll_create1=20`, `epoll_ctl=21`, `epoll_pwait=22`, `eventfd2=19`, `timerfd_create=85`, `signalfd4=74`, `inotify_init1=26`, `mmap=222`, `mprotect=226`, `execve=221`, `wait4=260`, `getrandom=278`, `statx=291`, `rseq=293`, `openat2=437` |

注意：

- libc 的 syscall stub 必须用块结构（`acrc` + `c.bstop` + 新块）；GCC 生成的 C 代码不直接发 syscall。
- 内核 `entry.S` 要求 `PT_TPC` 指向 `acrc` 后的 16-bit `C.BSTOP`。
- `clone`/`clone3` 的 TLS/TP 参数遵循 Linux generic `CLONE_SETTLS` 布局，由内核与 glibc `NPTL` 协同写入 `SSR 0`。

---

## 9. ELF、note 与重定位

### 9.1 Section

- 当前 LLVM 只发 `.text`（不再使用旧文档的 `.text` header + `.text.body` 拆分）；`.text.body`/`.linx.attributes` 视为 legacy，不应作为新实现依据。
- `.note.GNU-stack`：非可执行栈标记。
- `.note.pto.isa`：**强制**，SHF_ALLOC，SHT_NOTE，4B 对齐。
- 函数对齐：LLVM 输出 `.p2align 1`（2B）；section 对齐 4B（以实际对象为准）。

### 9.2 `.note.pto.isa`

- name：`PTO\0`（namesz=4），type=`1`（`PTO_NT_ISA_IDENTITY`）。
- 0.58.6 描述：
  ```json
  {"encoding_abi":"pto-isa-0.58.6-mode-function-v1","encoding_projection_sha256":"a757f2e50ec8050d2131b6b9ad38657511df80cf3f9424d5f009ea6e0cc35839","release":"0.58.6"}
  ```
- 生产者：LLVM MC 自动注入；**汇编输入不允许自定义**。
- 消费者：Linux `fs/binfmt_elf.c` 校验主程序；glibc `sysdeps/linx/dl-prop.h` 校验主程序、每个 `DT_NEEDED`、每个 `dlopen`。
- GNU as/ld 要求：自动注入、拒绝用户定义、输入校验、合并唯一 note、放入 PT_NOTE。
- 版本必须与组件锁一致；禁止手写漂移（见 `config/components.lock`）。

### 9.3 重定位

以 `llvm/include/llvm/BinaryFormat/ELFRelocs/LinxISA.def` 为准：

```
R_LINX_NONE 0
R_LINX_B12_PCREL 1
R_LINX_J22_PCREL 2
R_LINX_CBSTART12_PCREL 3
R_LINX_B17_PCREL 4
R_LINX_HL_BSTART30_PCREL 5
R_LINX_CSETRET5_PCREL 6
R_LINX_SETRET20_PCREL 7
R_LINX_HL_SETRET32_PCREL 8
R_LINX_RELATIVE 9
R_LINX_64 10
R_LINX_32 11
R_LINX_JUMP_SLOT 12
R_LINX_GLOB_DAT 13
R_LINX_COPY 14
R_LINX_PCREL_HI20 15
R_LINX_B17_PLT 16
R_LINX_LO12 17
R_LINX_PCR17_LOAD 18
R_LINX_PCR17_STORE 19
R_LINX_HL_PCR29_LOAD 20
R_LINX_HL_PCR29_STORE 21
R_LINX_B25_PCREL 22
R_LINX_GOT_HI20 23
R_LINX_GOT_LO12 24
R_LINX_32_PCREL 25
R_LINX_L_BSTART42_PCREL 26
R_LINX_TLS_DTPMOD64 28
R_LINX_TLS_DTPREL64 29
R_LINX_TLS_TPREL64 30
R_LINX_TLSDESC 31
R_LINX_IRELATIVE 32
```

- 公式/PLT/GOT/TLS 的权威实现：`lld/ELF/Arch/LinxISA.cpp`。
- 第一版 binutils 可**不实现 relaxation**：GCC 发长形式（B25/J22/HL_BSTART30），避免 17/12-bit 范围问题；relax 后置。

### 9.4 动态链接

- PLT/GOT/TLS/RELRO/COPY/IRELATIVE 的参考实现：`lld/ELF/Arch/LinxISA.cpp`（20 字节 PLT）
  与 `bfd/elf64-linx.c`（GNU ld，24 字节 PLT）。
- 动态加载器：`/lib/ld-linux-linx64.so.1`（与 clang `Linux.cpp` 一致；glibc/musl
  的 Linx fork 需提供该名字）。
- **GNU ld 的 PLT 契约**（已在 qemu-linx64 上验证执行）：

  ```text
  .plt entry = 24 字节，无 PLT header，入口对齐 16：
  +0x00  BSTART.STD IND
  +0x04  addtpc  hi, ->x0       ; hi = floor((slot - (P+4)) / 4096)
  +0x08  addi    x0, lo, ->x0   ; lo = (slot - (P+4)) & 0xfff
  +0x0c  ldi     [x0, 0], ->x0
  +0x10  setc.tgt x0
  +0x14  BSTOP
  ```

  对应 `.got.plt` 槽 8 字节，初始为 0；`R_LINX_JUMP_SLOT` 指向该槽。
  非惰性绑定（`-z now` 语义），加载器必须在跳入前完成 `JUMP_SLOT`。
- 为什么不用 lld 的 `t#1`/`u#1`：qemu-linx64 实测被 `CALL` 进入的 IND 块
  会清零 T/U 队列，`setc.tgt u#1` 读到 0；`x0` 路径在同一测试下返回 77。
- `.rela.plt` 与 `.rela.dyn` 分开：`DT_RELA/DT_RELASZ` 不含 PLT 槽
  （`elf_backend_dtrel_excludes_plt=1`），`DT_JMPREL/DT_PLTRELSZ` 指向 `.rela.plt`。
- 默认 PIE/静态 PIE：LFS 支持 `-fPIE`/`-pie` 与 `-static-pie`（依赖 glibc `rcrt1.o`、`--eh-frame-hdr` 与 `-fPIC` `libstdc++.a`）。

---

## 10. 异常、CFI 与 unwind

- DWARF 寄存器号：r0–r23 = 0–23；`ra=10`、`sp=1`。
- GCC 生成 `.eh_frame`；gas 需支持 `.cfi_startproc`、`.cfi_def_cfa`、`.cfi_offset`、`.cfi_remember_state` 等通用 CFI 指令。
- libgcc 的 DWARF2 unwinder 是通用代码；需要：
  - `DWARF_FRAME_RETURN_COLUMN`（=10）；
  - `DWARF_ALT_FRAME_RETURN_COLUMN`（如需）；
  - `INCOMING_FRAME_SP_OFFSET`；
  - 可选的 `MD_FALLBACK_FRAME_STATE_FOR`；
  - `__builtin_eh_return`/`__builtin_dwarf_cfa` 的 target 支持。
- 如果使用 `FENTRY`/`FRET.STK`，必须为其保存区生成正确的 CFI；第一版手工序言更简单。
- C++ 异常/RTTI：已通过 `PT_GNU_EH_FRAME`（`--eh-frame-hdr`）与 DWARF2 unwinder 在 static / dynamic / PIE / static-PIE 四种模式下完整支持 C++17 `throw`/`catch`（`make cxx-eh-test`、`make static-pie-test`）。
- 信号返回蹦床（`sigtramp`）：用户态信号恢复通过 `a7 = __NR_rt_sigreturn (139)` + `acrc 1` + `c.bstop` 完成（见 `glibc/0003-linx-signal-restorer.patch` 与 `qemu/0001-linux-user-sigtramp-a7.patch`）。

---

## 11. 一致性测试清单

GCC/binutils/glibc 必须共同通过：

1. **整数/指针**：参数 0–10 个、返回值、32 位符号扩展、`char/short` 扩展、`__int128`。
2. **结构体/union/bitfield**：按值/指针/返回、大小 1..32B、FP 字段、对齐（已覆盖 `byval`/`sret` 场景）。
3. **varargs**：混合 int/long/指针/结构体；`va_copy`/`va_end`（已覆盖 4/4、8/8 槽与 `va_start` 偏移）。
4. **浮点**：float/double/long double 四则、比较、转换、printf；软浮点函数符号。
5. **TLS**：`__thread` 静态/PIE/static-PIE、`local-exec`/`initial-exec`、`pthread` 多线程隔离（`make tls-test`）。
6. **块结构**：条件/直接/调用/返回/间接；`setc` 最后；`C.BSTOP`；深调用/大栈帧/64 位块偏移 `switch` 跳转表与计算 goto `IND` 块。
7. **syscall**：read/write/openat/exit/futex/clone/epoll/eventfd/timerfd/signalfd/inotify。
8. **动态链接**：PIE、共享库、PLT/GOT、RELRO、COPY、IRELATIVE、dlopen。
9. **异常**：throw/catch、跨共享库、pthread cancel。
10. **note**：主程序/依赖/dlopen 的 note 缺失/错误/重复；内核与 ld.so 的拒绝路径。
11. **互操作**：clang 编译库 + GCC 主程序，反之；musl/glibc 两种 libc
    （`tests/test-gcc-cc1.sh` 的 interop 用例已覆盖结构体/varargs 双向混链）。

---

## 12. 当前 ABI 闭环范围与后续扩展边界

- **已闭环契约（`V1.1.0`）**：
  - 结构体/联合体统一 `byval`/`sret` 传递，`varargs` 全栈槽布局与 Clang 双向混链兼容；
  - `e_flags = 0`、动态加载器 `/lib/ld-linux-linx64.so.1`、184 字节规范 `.note.pto.isa`；
  - `SSR 0` 线程指针（`TLS_DTV_AT_TP`）与 `local-exec`/`initial-exec` 多线程 TLS；
  - C/C++17 动态/静态/PIE/static-PIE 自重定位、DWARF 异常展开与信号恢复帧。
- **后续可选扩展边界**：
  - 128 位整数/软浮点（`TImode`/`TFmode` `long double` binary128 跨编译器互操作）；
  - 共享库 `dlopen` 场景下的 `global-dynamic` / `local-dynamic` TLS（`__tls_get_addr` / TLSDESC）；
  - `FENTRY`/`FRET.STK` 硬件帧宏可选代码生成与对应 CFI 描述。

---

## 13. 参考实现位置

以下上游参考源码对应 `config/upstream-repos.tsv` 锁定的公开仓库，本地构建源码位于 `$WORKSPACE/src/targets/linx64/` 与 `patches/`：

```text
上游锁定仓库参考路径（LinxISA/llvm-project @ 3d79447, LinxISA/musl @ d99ce8f）:
LLVM ABI:      llvm/lib/Target/LinxISA/LinxISACallingConv.td
LLVM lowering: llvm/lib/Target/LinxISA/LinxISAISelLowering.cpp
LLVM frame:    llvm/lib/Target/LinxISA/LinxISAFrameLowering.cpp
LLVM regs:     llvm/lib/Target/LinxISA/LinxISARegisterInfo.td
LLD reloc:     lld/ELF/Arch/LinxISA.cpp
ELF relocs:    llvm/include/llvm/BinaryFormat/ELFRelocs/LinxISA.def
musl:          arch/linx64/

本仓库补丁与可写工作树:
Kernel note:   src/targets/linx64/linux-7.1.8-linx/fs/binfmt_elf.c
Kernel syscall:src/targets/linx64/linux-7.1.8-linx/arch/linx/include/asm/syscall.h
Kernel entry:  src/targets/linx64/linux-7.1.8-linx/arch/linx/kernel/entry.S
GCC backend:   patches/targets/linx64/gcc/0001..0003-*.patch
glibc port:    patches/targets/linx64/glibc/0001..0004-*.patch
GDB port:      patches/targets/linx64/gdb/0001..0005-*.patch
```

---

## 14. 规范演进摘要

- **基础标量与块结构契约（`v0.58.6`）**：确立 64 位小端 ELF（`EM_LINX = 0xe9`）、动态加载器 `/lib/ld-linux-linx64.so.1`、184 字节规范 `.note.pto.isa` 记录、软浮点与聚合隐式指针调用约定，以及每基本块入口 `BSTART` / 块尾 `C.BSTOP` 结构化控制流契约。
- **静态 PIE、C++ 异常展开与块跳转表 / TLS（`V0.7.0` → `V1.0.0`）**：
  - 启用 `glibc` `SUPPORT_STATIC_PIE` 与 `rcrt1.o` PC-relative 自举，静态 `libstdc++.a` 采用 `-fPIC` 并配合 `--eh-frame-hdr`（`PT_GNU_EH_FRAME`）打通静态/动态/PIE/static-PIE C++17 DWARF 异常展开；
  - `switch` 多路分支采用 `.text` 内 64 位 PC-relative 块偏移差表（`CASE_VECTOR_PC_RELATIVE` + `C.BSTART.STD IND`）；
  - 多线程 TLS 采用 `SSR 0` 作为线程指针（TP，`TLS_DTV_AT_TP`），完整支持 `local-exec` 与 `initial-exec` 重定位模型；
  - 对齐内核 `ptrace` 25 寄存器通用寄存器集与 `NT_LINX_BLOCKSTATE` 块状态寄存器集，支撑宿主机/客户机 GDB 18.1 与 QEMU `gdbstub` 块级软件单步调试；
  - 全 773 指令形式 GNU / LLVM 编码反汇编差分收敛（GNU 侧 0 差异），并支持 `gas --profile=0.59.2` 拒绝全部 193 个废弃编码形式。
