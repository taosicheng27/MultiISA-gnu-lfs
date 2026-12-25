<!-- SPDX-License-Identifier: BSD-3-Clause -->
<!-- SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors -->
## 变更说明

<!-- 说明本次改动的目标、原因与影响的架构范围 -->

## 关联 Issue

Closes #

## 测试与验证

- [ ] `make static-check`
- [ ] `bash tests/test-note-tools.sh`
- [ ] 相关子系统回归（`binutils-test` / `isa-forms-test` / `gcc-test` / `tls-test` / `static-pie-test` / `gdb-test` / `gdbserver-test` / `chroot-test` / `systemd-boot-test` / `lfs-ecosystem-test` / `matrix`）

```text
<!-- 粘贴关键测试输出（请先确认无个人主机绝对路径） -->
```

## 合规检查清单

- [ ] 补丁包含标准 `git format-patch` 头部与 `Signed-off-by`，补丁内新增文件已标注与上游一致的许可证且未越权使用 FSF 版权署名
<!-- REUSE-IgnoreStart -->
- [ ] 新增原创脚本/工具/测试/文档文件已标注 `SPDX-License-Identifier: BSD-3-Clause` 与 `SPDX-FileCopyrightText`（派生自上游的内核配置、ISA 规范表或独立测试夹具按分层许可标注对应上游 SPDX 标识）
<!-- REUSE-IgnoreEnd -->
- [ ] 未提交任何预编译二进制、源码压缩包、本地缓存或临时日志
- [ ] 仓库全部文本不含宿主机个人绝对路径、主机名或私有凭据
- [ ] 未引入未在 `config/external-sources.tsv` 或 `config/upstream-repos.tsv` 锁定的外部下载
