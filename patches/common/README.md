<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
# patches/common

跨目标共享的上游修复补丁目录，按组件分子目录：

```
patches/common/<component>/<NNNN>-<slug>.patch
```

应用顺序（`scripts/lfs/00-env.sh` 的 `lfs_apply_patches`）：

1. `<TARGET_PATCH_DIR>/<component>/*.patch`（目标专属；如 linx64: `patches/targets/linx64/`）
2. `patches/common/<component>/*.patch`（所有目标）

每个补丁先 `patch -Np1 --dry-run`，可正向则应用，可反向则视为已应用，否则失败。

当前内容：

- `glibc/0001-static-build-headers.patch`：从
  `patches/targets/linx64/glibc/0001-linx-overlay.patch`
  提取的 Makeconfig/Makefile/Makerules 构建系统修复，使 glibc 2.44 的
  `--disable-shared` 静态阶段也生成 `libc-modules.h` 等头（x86_64 的
  chapter05 静态 bring-up 需要）。linx64 的 overlay 已包含同样 hunk，
  helper 反向 dry-run 判定为“已应用”，行为不变。
- `gcc/0001-libstdcxx-ignore-newlib-on-linux.patch`：从
  `patches/targets/linx64/gcc/0001-linx-skeleton.patch` 提取的 libstdc++ configure 修复：
  pass1 gcc 带 `--with-newlib` 时，`*-*-linux*` 目标不应继承 newlib 的
  `os/newlib` 配置，应选 `os/gnu-linux`。linx64 已包含同样 hunk（反向判定已应用）。
- `systemd/0001-meson-skip-unused-symbols-test.patch`：在 `-Dtests=false` 时跳过
  `libshared-unused-symbols` 测试目标，避免宿主机 Meson < 1.4 将非默认的
  `test-*` / `fuzz-*` 可执行文件拉入 Ninja 默认构建图。

linx64 的补丁位于 `patches/targets/linx64/<component>/`，其它目标在
`patches/targets/<target>/<component>/`（统一目录治理，旧 `patches/<component>/`
已删除）。
