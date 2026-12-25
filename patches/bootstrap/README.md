<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# patches/bootstrap

引导构建底座专属补丁目录（由 `scripts/bootstrap/20-build-llvm.sh` 与 `40-build-musl.sh` 在 `--from-source` 模式应用，共 3 个补丁）：
- `llvm/0001-lld-linx-reloc-fixes.patch`：修复 LLD `LinxISA` 重定位求解；
- `llvm/0002-linx-mc-asm-info-dwarf-debug.patch`：启用 `LinxISAMCAsmInfo` 原生 DWARF4 调试段输出；
- `musl/0001-linx-musl-pto-0.58.6.patch`：对齐基线 `musl` `.note.pto.isa` 版本标识至 `0.58.6`。
