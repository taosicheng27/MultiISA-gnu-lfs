<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# Binutils `linx64` 移植技术说明（V1.0.0）

- **适用版本**：[`V1.0.0`](../VERSION)
- **上游基线**：GNU Binutils 2.47（`vendor/lfs13.1sd/binutils-2.47.tar.xz`）
- **核心补丁**：[`patches/targets/linx64/binutils/0001-linx-port.patch`](../patches/targets/linx64/binutils/0001-linx-port.patch)（38 个文件）

## 1. 子系统支持状态

| 组件 | 状态 |
|---|---|
| `config.sub` | 接受 `linx64-*` 目标三元组 |
| BFD | `linx_elf64_vec`、`bfd_linx_arch`、`EM_LINXISA=233`（`0xE9`）、全套 `R_LINX_*` 重定位 |
| `readelf`/`nm`/`ar`/`strip`/`objcopy` | 完整读写 `linx64` ELF64 对象与归档 |
| `ld` | `elf64linx` emulation、默认链接脚本、静态/动态/PIE/static-PIE 与 `.note.pto.isa` 去重保留 |
| `opcodes` | 全量 773 条指令形式反汇编表（mask/match/split 字段，最长指令优先匹配） |
| `gas` | 全 773 条指令编码差分回归 0 差异（764 条可汇编形式：217 条手写模板 + 547 条自动派生，另 9 条特权/系统编码仅用于反汇编）+ 184B `.note.pto.isa` 自动注入 + `--profile=0.58\|0.59.2` 演进门禁（`tests/test-isa-forms.sh`、`tests/test-isa-profile.sh`） |
| `objdump` | 表驱动反汇编；寄存器、立即数、索引内存、队列、块目标与原子后缀输出与 `llvm-objdump` 对齐 |

## 2. 差分与端到端验证基线

```text
# 编码差分
gas .text == clang .text   : C 语料 + .S 语料 + 773 形式全表逐字节一致（GNU 侧 0 差异）
objdump 操作数文本          : 与 llvm-objdump 对齐（含 aq/rl 后缀、<<N、[reg,0]）
broad scalar corpus        : 538/538 字节一致（-O1 的 switch/循环/指针/位运算）
atomic corpus              : 88/88 字节一致（__atomic_* 形式）

# 交叉混链与运行验证
GNU as + GNU ld + qemu-linx64   -> exit 42
GNU as + lld     + qemu-linx64  -> exit 42
clang  + GNU ld  + qemu-linx64  -> exit 42
```

## 3. 关键实现机制

1. **opcode 表由权威 ISA JSON 自动派生**（[`tools/gen_linx_binutils.py`](../tools/gen_linx_binutils.py)）：
   773 条形式的 mask/match/字段（含 split field）直接从 [`config/isa/linxisa-v0.58.json`](../config/isa/linxisa-v0.58.json) 生成，杜绝手工抄写偏差。
2. **`.note.pto.isa` 自动注入与规范化**：`gas` 在首条指令前自动创建 `.note.pto.isa`（内容由 `gas/config/linx-note.h` 生成），用户手工定义同名段直接报错。
   - 规范记录固定 **184B**：`namesz=4`、`descsz=165`、`type=1`、`PTO\0`、JSON 描述 165B + 3B 对齐；身份字段由 [`config/components.lock`](../config/components.lock) 的 `[isa]` 段派生。
   - BFD 对 `.note.pto.isa` 设置 `SEC_MERGE` + `entsize=section size`，最终链接（`ld` / `ld -shared`）按定长合并去重为单条记录。
   - **部分链接（`ld -r`）补充规范化**：`ld -r` 按标准 ELF 语义不触发 `SEC_MERGE`，导致 `glibc` 的 `libc_pic.os` / `librtld.os` / `gcrt1.o` 拼接多条重复记录。[`scripts/normalize-pto-note.py`](../scripts/normalize-pto-note.py) 使用 `objcopy --update-section` 将重复记录无损折叠为单条 184B 规范记录（身份不匹配时拒绝改写），由 `make pto-note-test` 覆盖验证。
3. **split imm 编码**：`simm12` 等拆分字段按规范表顺序（低位片段在前）写入，已验证 `ldi`/`sdi` 与 Clang 逐字节一致。
4. **load/store 立即数按访问宽度缩放**：`lbi/sbi` 1、`lhi/shi` 2、`lwi/swi` 4、`ldi/sdi` 8、`c.lwi` 4、`c.ldi` 8；`gas` 从模板 `M:<base>:<imm>:<log2>` 读取缩放因子。寄存器索引形式 `[base, index<<N]` 采用 `M2:` 模板，`shamt` 直接取 `<<N`。
5. **`SrcRType` 默认值**：标量 ALU/比较指令默认 `identity`（3），与 LLVM MC 一致。
6. **本地分支解析**：同段已定义符号在汇编期解析为 PC 相对偏移，与 LLD 的 `R_LINX_*_PCREL` 公式一致。
7. **行首/行内注释约定**：`#` 仅在行首作为注释（行内 `#` 属于队列寄存器语法 `t#1`/`u#1`）；行内注释使用 `//`（`DOUBLESLASH_LINE_COMMENTS`），GCC 后端同步将 `ASM_COMMENT_START` 设为 `" //"`。
8. **融合调用块头**：支持 `HL.BSTART.CALL <sym>, <ret>, ->ra`（48 位）与 `BSTART.CALL/ICALL`（32 位）。调用目标位于 `simm25`/`simm12`（重定位 `B25_PCREL`/`CBSTART12_PCREL`），返回标签位于同一指令 `uimm5` 字段并以 `CSETRET5_PCREL` 就地重定位。
9. **返回标签融合语法**：`ra=<label>` 融入 `HL.BSTART.STD CALL` 后由汇编器自动补发 `C.SETRET`。
10. **原子修饰后缀**：`lr.w.aqrl` 等后缀设置 `aq`(bit26)/`rl`(bit25)/`far`(bit27)；`SrcZero` 为固定选择位（`jr`/`lr.*` 为 1，其余为 0）。
11. **立即数移位因子**：`setc.*i`/`cmp.*i` 的 12 位立即数提取尾随零至 `shamt`，与 LLVM MC 编码规则一致。
12. **`*.PCR` 远近提升**：32 位 `lw.pcr` 等在同段已定义目标上保持短形式，其余情况自动提升为 48 位 `hl.*.pcr`；块头指令越界直接报错而不做静默改写。
13. **数据伪指令**：完整支持 `.dword`/`.half`/`.byte`，`.data` 段输出与 Clang 逐字节一致。

## 4. 内核汇编与 `%tpcrel_hi` / `%tpcrel_lo` 地址对

- Linux `6.18.8-linx` 内核 `arch/linx/**/*.S` 使用的块头、系统特权指令（`SSRGET/SSRSET/HL.SSRSET/SSRSWAP`、`ACRC/ACRE`、`ADDTPC`、`BWI`、`TLB.IALL`、`FENCE.I/D`、`MSET`）、间接访存与 PCR 访存全部覆盖。
- `gas` 将 `%tpcrel_hi(...)`/`%pcrel_hi(...)` 编码为 `R_LINX_PCREL_HI20`，将 `%tpcrel_lo(...)`/`%pcrel_lo(...)` 编码为 `R_LINX_LO12`；GNU `ld` 在求解 `LO12` 时取配对 `HI20` 指令地址作为基准（对齐 LLD `RE_LINX_PC_INDIRECT` 语义）。

## 5. 指令语义与伪指令约定（QEMU 实测校准）

| 指令 / 伪指令 | 语义与展开规则 |
|---|---|
| `lui imm, ->rd` | `rd = sext20(imm) << 12`（操作数为高 20 位，GCC 输出使用 `%h` 右移 12 位） |
| `hl.lui imm, ->rd` | `rd = imm32 << 32`（写入高 32 位，低 32 位清零） |
| `hl.lis imm, ->rd` | `rd = sext32(imm32)`（反汇编已支持；汇编侧 32 位常量由 `lui + addi` 合成） |
| `addi zero, 0x801, ->rd` | `uimm12` 零扩展（`subi` 取负） |
| `nop` / `ret` / `mv rd, rs` | `c.movr zero, ->zero` / `C.BSTART.STD RET` / `c.movr rs, ->rd` |
| `li rd, imm` | `0..4095` → `addi zero`；`-1..-2048` → `subi zero`；12 位对齐 → `lui` |
| `la rd, sym` | `addtpc %tpcrel_hi(sym)` + `addi rd, %tpcrel_lo(1b)` |

## 6. 动态链接与 24 字节 PLT 契约

`bfd/elf64-linx.c` 完整实现静态、共享库（`-shared`）、PIE（`-pie`）与静态 PIE（`-static-pie`）链接，动态加载器路径为 `/lib/ld-linux-linx64.so.1`：

```text
BSTART.STD IND
addtpc  %pcrel_hi(.got.plt slot), ->x0
addi    x0, %pcrel_lo(...), ->x0
ldi     [x0, 0], ->x0
setc.tgt x0
BSTOP
```

- 采用 GPR `x0` 寻址的 24 字节 PLT entry（无 PLT header，非惰性 `-z now` 绑定），规避了被 `CALL` 进入的 `IND` 块在 `qemu-linx64` 中清空 `T/U` 队列的特性；
- `.quad sym` 统一生成 `R_LINX_64` 重定位，确保函数指针表、C++ vtable 与 `.init_array`/`.fini_array` 在 PIE / static-PIE 下正确重定位。

## 7. 架构边界与后续可选扩展

1. `objdump` 块头助记符采用小写输出（`c.bstart cond`），与 LLVM 大写风格仅存在大小写显示差异，二进制编码完全一致。
2. 伪指令目前已支持 `li`/`la`/`mv`/`ret`/`nop`；更多复合分支伪指令与链接期 relaxation 可在后续版本按需扩展。

## 8. 复现命令与参考

```bash
cd MultiISA-gnu-lfs
make binutils
make binutils-test
make isa-forms-test
make isa-profile-test
out/targets/linx64/binutils/bin/linx64-unknown-linux-gnu-as --version
```

- 权威指令编码规范表：[`config/isa/linxisa-v0.58.json`](../config/isa/linxisa-v0.58.json)
- 对照参考实现：[`config/upstream-repos.tsv`](../config/upstream-repos.tsv) 锁定的 `LinxISA/llvm-project`（`3d79447`：`lld/ELF/Arch/LinxISA.cpp` 与 `llvm/lib/Target/LinxISA/`）
