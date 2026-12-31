# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
SHELL := /bin/bash
ROOT := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
export PYTHONDONTWRITEBYTECODE := 1

.PHONY: help version static-check bootstrap-source bootstrap-release bootstrap-verify \
        check env-check isa-config-check isa-coverage targets-check lfs relocate release release-deps release-verify \
        ext-fetch assets isa demos note-check note-fix pto-note-test \
        qemu-static qemu-system qemu-system-gtk qemu-unified qemu-paths-check qemu-paths-test run-gtk firmware grub-efi \
        clean-logs archive-logs binutils binutils-test isa-forms-test isa-profile-test \
        gdb gdb-test gdb-target gdbserver gdbserver-test qemu-gdbstub-test \
        gcc gcc-test cxx-eh-test dynamic-test static-pie-test tls-test chroot-test \
        systemd-boot-test kernel-selftests-test stability-test attempt-merge-test \
        attempt-merge-probe kernel-capability-probe lfs-completeness lfs-ecosystem-test \
        elf-test ci ci-quick ci-matrix matrix reboot-loop-test verify-evidence \
        clean-target clean-tmp disk-check

help:
	@printf '%s\n' \
	  'make version               显示当前工程版本号（VERSION）' \
	  'make static-check          离线静态合规门禁（策略/五目标隔离/补丁头/SPDX/零二进制源/零路径泄漏）' \
	  'make bootstrap-source      从官方锁定 Commit 与 76 个官方纯源码包全量构建五架构依赖与虚拟固件' \
	  'make bootstrap-release     从 GitHub Release 下载校验 5 个模块化基础依赖归档包' \
	  'make bootstrap-verify      对比源码引导产物与参考基线的一致性（test-bootstrap-equivalence.sh）' \
	  'make release-deps          打包并审计供 --from-release 使用的 5 个模块化依赖归档包' \
	  'make release               生成当前版本分卷 repro 包与已完成 L4 目标的 target-<arch> 归档包' \
	  'make release-verify        校验 release/ 下的模块化依赖包或分卷发布包与路径中性' \
	  'make env-check             运行工作区策略、五目标隔离、ISA 配置、QEMU 路径与磁盘预算检查' \
	  'make isa-config-check      五指令集声明式配置子模块一致性校验（config/isa/<isa> 与 target.env）' \
	  'make isa-coverage          五指令集 L0-L4 覆盖度评测（输出 logs/isa-coverage.{tsv,json}）' \
	  'make qemu-unified          从纯源码一次编译五架构 10 个 QEMU 11.2.0 模拟器（零预编译 blob）' \
	  'make qemu-paths-check      校验五目标动态/静态 QEMU 11.2.0 规范路径' \
	  'make targets-check         五指令集（x86_64/aarch64/riscv64/loongarch64/linx64）路径/三元组/阶段校验' \
	  'make lfs [TARGET=linx64]   按目标执行 31 个 LFS 阶段（支持 RUN_LFS_ARGS="--only ..."）' \
	  'make relocate              异地目录移动后同步五目标已构建工具链 specs 与元数据路径' \
	  'make firmware [TARGET=...] 从锁定 EDK2 源码树构建指定主流架构的 UEFI 固件' \
	  'make grub-efi [TARGET=...] 从官方 grub-2.14.tar.xz 纯源码构建指定主流架构的 UEFI standalone 引导器' \
	  'make check                 策略 + 资产 + note + ISA + binutils + 773形式差分 + GCC/C++/TLS/static-pie 回归' \
	  'make binutils / binutils-test / isa-forms-test / isa-profile-test' \
	  'make gcc / gcc-test / cxx-eh-test / dynamic-test / static-pie-test / tls-test' \
	  'make gdb / gdb-test / gdb-target / gdbserver / gdbserver-test / qemu-gdbstub-test' \
	  'make chroot-test / systemd-boot-test / kernel-selftests-test / stability-test / reboot-loop-test' \
	  'make attempt-merge-test / attempt-merge-probe / kernel-capability-probe' \
	  'make lfs-completeness / lfs-ecosystem-test / elf-test' \
	  'make matrix / verify-evidence / ci / ci-quick / ci-matrix' \
	  'make clean-target TARGET=<t|all> / make clean-tmp / make disk-check'

version:
	@cat "$(ROOT)/VERSION"

static-check:
	bash "$(ROOT)/scripts/check-policy.sh" --static
	bash "$(ROOT)/scripts/check-assets.sh" --static
	bash "$(ROOT)/scripts/check-targets.sh"
	python3 "$(ROOT)/scripts/isa_config.py" validate

check: env-check assets note-check isa binutils-test isa-forms-test isa-profile-test gcc-test cxx-eh-test dynamic-test static-pie-test tls-test

env-check:
	bash "$(ROOT)/scripts/check-policy.sh"
	bash "$(ROOT)/scripts/check-targets.sh"
	bash "$(ROOT)/scripts/check-qemu-paths.sh"
	python3 "$(ROOT)/scripts/isa_config.py" validate
	bash "$(ROOT)/scripts/check-disk-usage.sh"

isa-config-check:
	python3 "$(ROOT)/scripts/isa_config.py" validate

isa-coverage:
	python3 "$(ROOT)/scripts/isa_coverage.py" check --write

targets-check:
	bash "$(ROOT)/scripts/check-targets.sh"

lfs:
	bash "$(ROOT)/scripts/lfs/run-lfs.sh" --target "$(if $(TARGET),$(TARGET),linx64)" $(RUN_LFS_ARGS)

relocate:
	bash "$(ROOT)/scripts/relocate-workspace.sh" --force

release:
	bash "$(ROOT)/scripts/make-release.sh" $(if $(TARGETS),--targets "$(TARGETS)",)

release-deps:
	bash "$(ROOT)/scripts/make-release.sh" --deps-only

release-verify:
	bash "$(ROOT)/scripts/make-release.sh" --verify

bootstrap-source:
	bash "$(ROOT)/bootstrap.sh" --from-source

bootstrap-release:
	bash "$(ROOT)/bootstrap.sh" --from-release

bootstrap-verify:
	bash "$(ROOT)/tests/test-bootstrap-equivalence.sh"

firmware:
	bash "$(ROOT)/scripts/build-edk2-firmware.sh" --target "$(if $(TARGET),$(TARGET),x86_64)"

grub-efi:
	bash "$(ROOT)/scripts/build-grub-efi.sh" --target "$(if $(TARGET),$(TARGET),x86_64)"

ext-fetch:
	@test -n "$(URL)" -a -n "$(SHA256)" -a -n "$(DEST)" -a -n "$(PURPOSE)" || \
	  (echo "usage: make ext-fetch URL=https://... SHA256=<64-hex> DEST=<workspace-relative path> PURPOSE='LFS upstream source tarball' [ALLOW_NETWORK=1]" >&2; exit 2)
	ALLOW_NETWORK="$${ALLOW_NETWORK:-0}" bash "$(ROOT)/scripts/fetch-external.sh" \
	  --url "$(URL)" --sha256 "$(SHA256)" --dest "$(DEST)" --purpose "$(PURPOSE)"

assets:
	bash "$(ROOT)/scripts/check-assets.sh"

isa:
	python3 "$(ROOT)/tools/gen_linx_isa.py" --isa "$$(bash -c 'source $(ROOT)/config/versions.env; echo $$ISA_JSON')" --out "$(ROOT)/out"

demos:
	@set -e; \
	LFS_TARGET_NAME="$(if $(TARGET),$(TARGET),linx64)" source "$(ROOT)/scripts/00-env.sh"; \
	gcc="$$LFS/tools/bin/$$LFS_TGT-gcc"; \
	if [[ ! -x "$$gcc" ]]; then \
	  echo "missing cross compiler: $$gcc (run make lfs TARGET=$$LFS_TARGET_NAME first)" >&2; \
	  exit 1; \
	fi; \
	mkdir -p "$$TARGET_OUT_ROOT/demos"; \
	"$$gcc" -static "$(ROOT)/examples/hello.c" -o "$$TARGET_OUT_ROOT/demos/hello"; \
	echo "built $$TARGET_OUT_ROOT/demos/hello"

note-check:
	python3 "$(ROOT)/scripts/check-note-identity.py"

note-fix:
	@test -n "$(GLIBC_ROOT)" || (echo "usage: make note-fix GLIBC_ROOT=/path/to/glibc" >&2; exit 2)
	python3 "$(ROOT)/scripts/fix-glibc-note.py" --glibc-root "$(GLIBC_ROOT)"

pto-note-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-pto-note-normalize bash "$(ROOT)/tests/test-pto-note-normalize.sh"

qemu-static:
	bash "$(ROOT)/scripts/build-qemu-static.sh"

qemu-system-gtk:
	bash "$(ROOT)/scripts/build-qemu-system-gtk.sh"

qemu-unified:
	bash "$(ROOT)/scripts/build-qemu-unified.sh"

qemu-paths-check:
	bash "$(ROOT)/scripts/check-qemu-paths.sh" --require

qemu-paths-test:
	bash "$(ROOT)/tests/test-qemu-paths.sh"

qemu-system: qemu-unified

run-gtk:
	bash "$(ROOT)/scripts/run-lfs-gtk.sh"

binutils:
	bash "$(ROOT)/scripts/build-binutils.sh"

binutils-test: binutils
	bash "$(ROOT)/scripts/run-test-logged.sh" test-binutils bash "$(ROOT)/tests/test-binutils.sh"

isa-forms-test: binutils
	bash "$(ROOT)/scripts/run-test-logged.sh" test-isa-forms bash "$(ROOT)/tests/test-isa-forms.sh"

isa-profile-test: binutils
	bash "$(ROOT)/scripts/run-test-logged.sh" test-isa-profile bash "$(ROOT)/tests/test-isa-profile.sh"

gdb:
	bash "$(ROOT)/scripts/build-gdb.sh"

gdb-test: gdb
	bash "$(ROOT)/scripts/run-test-logged.sh" test-gdb bash "$(ROOT)/tests/test-gdb.sh"

gdb-target:
	bash "$(ROOT)/scripts/build-gdb-target.sh"

gdbserver:
	bash "$(ROOT)/scripts/build-gdbserver.sh"

gdbserver-test: gdbserver
	LFS_TARGET_NAME="$(if $(TARGET),$(TARGET),linx64)" bash "$(ROOT)/scripts/run-test-logged.sh" test-gdbserver bash "$(ROOT)/tests/test-gdbserver.sh"

qemu-gdbstub-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-qemu-gdbstub bash "$(ROOT)/tests/test-qemu-gdbstub.sh"

gcc:
	bash "$(ROOT)/scripts/build-gcc.sh"

gcc-test: gcc
	bash "$(ROOT)/scripts/run-test-logged.sh" test-gcc-cc1 bash "$(ROOT)/tests/test-gcc-cc1.sh"

cxx-eh-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-cxx-eh bash "$(ROOT)/tests/test-cxx-eh.sh"

dynamic-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-dynamic-hello bash "$(ROOT)/tests/test-dynamic-hello.sh"

static-pie-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-static-pie bash "$(ROOT)/tests/test-static-pie.sh"

tls-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-tls bash "$(ROOT)/tests/test-tls.sh"

chroot-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-chroot-dynamic bash "$(ROOT)/tests/test-chroot-dynamic.sh"

systemd-boot-test:
	LFS_TARGET_NAME="$(if $(TARGET),$(TARGET),linx64)" bash "$(ROOT)/scripts/run-test-logged.sh" test-systemd-boot bash "$(ROOT)/tests/test-systemd-boot.sh"

kernel-selftests-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-kernel-selftests bash "$(ROOT)/tests/test-kernel-selftests.sh"

stability-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-stability bash "$(ROOT)/tests/test-stability.sh"

attempt-merge-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-attempt-merge bash "$(ROOT)/tests/test-attempt-merge.sh"

attempt-merge-probe:
	bash "$(ROOT)/scripts/diagnose-attempt-merge.sh"

kernel-capability-probe:
	bash "$(ROOT)/scripts/kernel-capability-probe.sh"

lfs-completeness:
	python3 "$(ROOT)/scripts/lfs-completeness.py" --target "$(if $(TARGET),$(TARGET),linx64)" --write --check

lfs-ecosystem-test:
	LFS_TARGET_NAME="$(if $(TARGET),$(TARGET),linx64)" bash "$(ROOT)/scripts/run-test-logged.sh" test-lfs-ecosystem bash "$(ROOT)/tests/test-lfs-ecosystem.sh"

elf-test:
	LFS_TARGET_NAME="$(if $(TARGET),$(TARGET),linx64)" bash "$(ROOT)/scripts/run-test-logged.sh" test-myrelf bash "$(ROOT)/tests/test-myrelf.sh"

reboot-loop-test:
	bash "$(ROOT)/scripts/run-test-logged.sh" test-reboot-loop bash "$(ROOT)/tests/test-reboot-loop.sh"

matrix:
	bash "$(ROOT)/scripts/conformance-matrix.sh" --write --check

verify-evidence:
	python3 "$(ROOT)/scripts/verify-evidence.py" $(if $(TARGETS),--targets "$(TARGETS)",)

ci:
	TARGETS="$(if $(TARGETS),$(TARGETS),linx64)" bash "$(ROOT)/scripts/ci.sh"

ci-quick:
	TARGETS="$(if $(TARGETS),$(TARGETS),linx64)" CI_BOOT=0 CI_GDB=0 CI_CHROOT=0 bash "$(ROOT)/scripts/ci.sh"

ci-matrix:
	TARGETS="$(if $(TARGETS),$(TARGETS),x86_64 aarch64 riscv64 loongarch64 linx64)" CI_L4=1 bash "$(ROOT)/scripts/ci.sh"

clean-target:
	@test -n "$(TARGET)" || (echo "usage: make clean-target TARGET=<linx64|x86_64|aarch64|riscv64|loongarch64|all>" >&2; exit 2)
	bash "$(ROOT)/scripts/clean-target.sh" "$(TARGET)"

clean-tmp:
	bash "$(ROOT)/scripts/clean-tmp.sh"

disk-check:
	bash "$(ROOT)/scripts/check-disk-usage.sh"

archive-logs:
	bash "$(ROOT)/scripts/archive-logs.sh"

clean-logs:
	rm -rf "$(ROOT)/logs"/*
