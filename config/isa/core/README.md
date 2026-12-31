<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# ISA 配置管理公共核心（isa-core）

本目录定义五指令集配置子模块的公共契约与校验规则：

- `schema/isa-module.schema.json`：每个 ISA 子模块必须提供的 8 个 TOML 文件、`isa-config-table.tsv` 配置表、`isa-instruction-list.tsv` 指令清单与 `isa-eval-checklist.tsv` 覆盖度评测清单及必需字段。
- `config/isa/<isa>/`：五个 ISA 子模块；只保存该 ISA 的扩展差异，不复制 LFS 公共基线。
- `config/isa/common/`：LFS 13.1-systemd 公共基线、补丁策略、全局默认值。
- `config/targets/<t>/isa.toml`：目标绑定文件，把 target 绑定到 ISA 模块和现有 `target.env`。

## 设计原则

1. LFS 公共层（包版本、31 个 LFS 阶段、公共补丁）与 ISA 无关。
2. ISA 子模块只描述指令集扩展差异：ABI/ELF/loader、工具链、内核、QEMU、启动链、LFS 覆盖、符合性、补丁。
3. ISA 子模块通过 `isa-config-table.tsv` 固化配置参数，通过 `isa-instruction-list.tsv` 固化指令/扩展清单，通过 `isa-eval-checklist.tsv` 定义 L0-L4 LFS 覆盖度评测项。
4. target 层只做路径、版本锁和兼容入口绑定。
5. `target.env` 继续作为 `scripts/lfs/*` 的兼容入口；`isa_config.py validate` 校验其关键字段与 ISA 子模块一致。

## 常用命令

```bash
python3 scripts/isa_config.py validate
python3 scripts/isa_config.py matrix
python3 scripts/isa_config.py resolve --target linx64
python3 scripts/isa_config.py env --target linx64
python3 scripts/isa_coverage.py check --write
```

`make isa-coverage` 会评测五架构 L0-L4 覆盖度并写入
`logs/isa-coverage.{tsv,json}`。
