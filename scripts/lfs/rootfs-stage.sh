#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 生成 chapter10-image 用的 staging rootfs（幂等、可重复）。
#
# 输入：$LFS（已由 scripts/lfs/rootfs-fix.sh 固化 systemd 修复）
# 输出：$STAGE_DIR（默认 $LFS_BUILD/chapter10-image/root）
#
# 根文件系统镜像暂存（staging）处理流程：
#   - 裁剪交叉工具链（tools/）、文档与本地化（man/doc/info/locale/i18n）、
#     libtool .la、GCC 插件/安装辅助目录；保留目标机 GCC/G++ 开发环境
#     （gcc/g++/cpp/cc1/cc1plus、头文件、静态/动态运行库、binutils）
#   - 对目标工具链与静态库做 --strip-debug 裁剪调试信息（控制镜像尺寸）
#   - 固化 rootfs 修复（调用 rootfs-fix.sh，幂等）
#   - 生成 /usr/lib/udev/hwdb.bin（宿主 systemd-hwdb --root --usr update）
#   - 清理 /root、/run、/tmp、/var/log 等易变目录
#   - 尺寸与关键文件断言
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

STAGE_DIR="${STAGE_DIR:-$LFS_BUILD/chapter10-image/root}"
require_file "$LFS/usr/lib/systemd/systemd"
require_file "$LFS/usr/bin/bash"
require_file "$LFS$TARGET_DYNAMIC_LOADER_PATH"
require_file "$LFS$TARGET_LIBC_SO_PATH"
require_file "$LFS/sbin/agetty"
require_file "$ROOT/scripts/lfs/rootfs-fix.sh"
command -v systemd-hwdb >/dev/null ||
  die "host systemd-hwdb not found (needed to build hwdb.bin)"

log "staging rootfs: $LFS -> $STAGE_DIR"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"

# 1. 复制并裁剪。tar 保留符号链接/权限。只裁掉交叉工具链（tools/）、
#    文档/本地化、.la 与 GCC 插件/安装辅助目录；保留目标机 gcc/g++ 开发环境。
tar -C "$LFS" \
  --exclude='./tools' \
  --exclude='./usr/share/doc' \
  --exclude='./usr/share/info' \
  --exclude='./usr/share/locale' \
  --exclude='./usr/share/i18n' \
  --exclude='./usr/share/man' \
  --exclude='./usr/share/gcc-*' \
  --exclude='*.la' \
  --exclude='./usr/libexec/gcc/*/*/plugin' \
  --exclude='./usr/libexec/gcc/*/*/install-tools' \
  --exclude='./usr/lib/gcc/*/*/plugin' \
  --exclude='./usr/lib/gcc/*/*/install-tools' \
  --exclude='./usr/sbin/iconvconfig' \
  -cf - . | tar -C "$STAGE_DIR" -xf -

# 1.1 裁剪调试信息：工具链可执行文件、静态库（.a）与 C++ 运行库。
#     保留符号表/动态符号与 .note.pto.isa；仅去掉 DWARF，可把 cc1/cc1plus
#     从 ~350M 降到 ~45M，保证镜像尺寸可控。
STRIP="$LFS_TOOLS/bin/$LFS_TGT-strip"
if [[ ! -x "$STRIP" ]]; then
  STRIP="$TARGET_OUT_ROOT/binutils/bin/$LFS_TGT-strip"
fi
require_exec "$STRIP"
strip_one() {
  local f="$1" magic mode
  [[ -f "$f" && ! -L "$f" ]] || return 0
  magic="$(head -c 4 "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  case "$magic" in
    7f454c46|213c6172) ;;  # ELF or ar archive ("!<ar")
    *) return 0 ;;
  esac
  # Some packages (e2fsprogs) install archives read-only; strip needs a
  # writable file and otherwise fails with "unable to copy file".
  mode="$(stat -c '%a' "$f" 2>/dev/null || true)"
  [[ -n "$mode" ]] && chmod u+w "$f" 2>/dev/null || true
  "$STRIP" --strip-debug "$f"
  [[ -n "$mode" ]] && chmod "$mode" "$f" 2>/dev/null || true
}
while IFS= read -r -d '' f; do strip_one "$f"; done < <(
  find "$STAGE_DIR/usr/bin" -maxdepth 1 -type f \( \
      -name 'gcc' -o -name 'g++' -o -name 'c++' -o -name 'cpp' \
      -o -name 'gcc-ar' -o -name 'gcc-nm' -o -name 'gcc-ranlib' \
      -o -name 'gcov' -o -name 'gcov-dump' -o -name 'gcov-tool' \
      -o -name 'gprof' -o -name 'ld.bfd' -o -name 'lto-dump' \
      -o -name 'linx64-unknown-linux-gnu-*' -o -name "$LFS_TGT-*" \) -print0
)
for dir in "$STAGE_DIR/usr/libexec/gcc" "$STAGE_DIR/usr/lib/gcc" "$STAGE_DIR/usr/lib64/gcc"; do
  [[ -d "$dir" ]] || continue
  while IFS= read -r -d '' f; do strip_one "$f"; done < <(
    find "$dir" -type f \( -name '*.a' -o -name '*.o' -o -perm -u+x \) -print0
  )
done
for libdir in "$STAGE_DIR/usr/lib" "$STAGE_DIR/usr/lib64"; do
  [[ -d "$libdir" ]] || continue
  while IFS= read -r -d '' f; do strip_one "$f"; done < <(
    find "$libdir" -maxdepth 1 -type f \( \
        -name '*.a' -o -name 'libstdc++.so.*' -o -name 'libgcc_s.so.*' \) -print0
  )
done
log "toolchain debug info stripped"

# 1.2 控制镜像体积：staging 内 /boot/vmlinux 去除 DWARF 调试段。
#     带调试信息的 vmlinux 保留在 build/targets/linx64/lfs/boot 与 out/targets/linx64/kernel 供 QEMU
#     -kernel/gdbstub 使用；镜像内只保留可启动/可查符号的 stripped 副本。
BOOT_IMG_BASE="$(basename "$TARGET_KERNEL_BOOT_IMAGE")"
if [[ -f "$STAGE_DIR/boot/$BOOT_IMG_BASE" ]]; then
  strip_one "$STAGE_DIR/boot/$BOOT_IMG_BASE"
  log "staged kernel image processed: $(stat -c '%s' "$STAGE_DIR/boot/$BOOT_IMG_BASE") bytes"
fi

# 1.3 目标系统调试工具：guest 内原生 gdb 与 gdbserver。
TARGET_GDB="$TARGET_OUT_ROOT/gdb-target/bin/${LFS_TGT}-gdb"
if [[ ! -x "$TARGET_GDB" ]]; then
  TARGET_GDB="$TARGET_OUT_ROOT/gdb-target/bin/gdb"
fi
TARGET_GDBSERVER="$TARGET_OUT_ROOT/gdbserver/bin/gdbserver"
require_file "$TARGET_GDB"
require_file "$TARGET_GDBSERVER"
install -m 0755 "$TARGET_GDB" "$STAGE_DIR/usr/bin/gdb"
ln -sfn gdb "$STAGE_DIR/usr/bin/${LFS_TGT}-gdb"
install -m 0755 "$TARGET_GDBSERVER" "$STAGE_DIR/usr/bin/gdbserver"
strip_one "$STAGE_DIR/usr/bin/gdb"
strip_one "$STAGE_DIR/usr/bin/gdbserver"
if [[ -d "$TARGET_OUT_ROOT/gdb-target/share/gdb" ]]; then
  mkdir -p "$STAGE_DIR/usr/share/gdb"
  cp -a "$TARGET_OUT_ROOT/gdb-target/share/gdb/." "$STAGE_DIR/usr/share/gdb/"
fi
log "staged target gdb: $(stat -c '%s' "$STAGE_DIR/usr/bin/gdb") bytes; gdbserver: $(stat -c '%s' "$STAGE_DIR/usr/bin/gdbserver") bytes"

# 2. 固化 rootfs 修复（对 staging 再跑一次，保证独立可用）。
bash "$ROOT/scripts/lfs/rootfs-fix.sh" "$STAGE_DIR"

# 3. 清理易变/临时内容，保留必须目录。
rm -rf "$STAGE_DIR/root"/* "$STAGE_DIR/tmp"/* "$STAGE_DIR/var/tmp"/* \
       "$STAGE_DIR/var/log"/* "$STAGE_DIR/var/cache"/* "$STAGE_DIR/run"/* 2>/dev/null || true
install -d -m 1777 "$STAGE_DIR/tmp" "$STAGE_DIR/var/tmp"
install -d -m 0755 "$STAGE_DIR/root" "$STAGE_DIR/run" "$STAGE_DIR/var/log" \
  "$STAGE_DIR/var/log/journal" "$STAGE_DIR/dev" "$STAGE_DIR/proc" \
  "$STAGE_DIR/sys"

# 4. 生成 udev hwdb（宿主 systemd-hwdb 可用；目标端 udevd 读取）。
rm -f "$STAGE_DIR/usr/lib/udev/hwdb.bin"
systemd-hwdb --root="$STAGE_DIR" --usr update
require_file "$STAGE_DIR/usr/lib/udev/hwdb.bin"
hwdb_size=$(stat -c '%s' "$STAGE_DIR/usr/lib/udev/hwdb.bin")
(( hwdb_size > 1000000 )) || die "hwdb.bin too small: $hwdb_size bytes"
log "hwdb.bin generated: $hwdb_size bytes"

# 5. PTO note 规范化：ld -r 产物（libc.so.6/ld.so/gcrt1.o）折叠为单条 184B
#    规范记录，保证镜像内所有 Linx ELF 的 .note.pto.isa 大小一致（仅 linx64）。
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  NORMALIZE="$ROOT/scripts/normalize-pto-note.py"
  OBJCOPY="${PTO_NOTE_OBJCOPY:-$LFS_TOOLS/bin/$LFS_TGT-objcopy}"
  if [[ ! -x "$OBJCOPY" ]]; then
    OBJCOPY="$TARGET_OUT_ROOT/binutils/bin/$LFS_TGT-objcopy"
  fi
  require_file "$NORMALIZE"
  require_exec "$OBJCOPY"
  normalize_log="$(python3 "$NORMALIZE" --objcopy "$OBJCOPY" --tmp-dir "$TMP_ROOT" \
    "$STAGE_DIR" 2>&1)" || {
    printf '%s\n' "$normalize_log" >&2
    die "PTO note normalization failed"
  }
  log "PTO note: $(printf '%s\n' "$normalize_log" | tail -1)"
  python3 "$NORMALIZE" --check "$STAGE_DIR" >/dev/null ||
    die "PTO note check failed after normalization"
fi

# 6. 断言：关键运行时文件与裁剪结果。
require_any() {
  local desc="$1"; shift
  local p
  for p in "$@"; do
    [[ -f "$p" ]] && return 0
  done
  die "missing $desc"
}
for f in \
  "$STAGE_DIR/usr/lib/systemd/systemd" \
  "$STAGE_DIR/usr/lib/systemd/systemd-resolved" \
  "$STAGE_DIR/usr/bin/resolvectl" \
  "$STAGE_DIR/usr/lib/libcrypto.so" \
  "$STAGE_DIR/usr/lib/libssl.so" \
  "$STAGE_DIR/usr/bin/bash" \
  "$STAGE_DIR/usr/bin/systemctl" \
  "$STAGE_DIR$TARGET_DYNAMIC_LOADER_PATH" \
  "$STAGE_DIR$TARGET_LIBC_SO_PATH" \
  "$STAGE_DIR/sbin/agetty" \
  "$STAGE_DIR/usr/lib/udev/hwdb.bin" \
  "$STAGE_DIR/etc/fstab" \
  "$STAGE_DIR/etc/machine-id" \
  "$STAGE_DIR/etc/shadow" \
  "$STAGE_DIR/etc/nsswitch.conf" \
  "$STAGE_DIR/usr/bin/login" \
  "$STAGE_DIR/usr/bin/vim" \
  "$STAGE_DIR/usr/bin/xxd" \
  "$STAGE_DIR/usr/bin/killall" \
  "$STAGE_DIR/usr/bin/fuser" \
  "$STAGE_DIR/usr/bin/pstree" \
  "$STAGE_DIR/usr/share/vim/vim92/doc/tags" \
  "$STAGE_DIR/usr/bin/gcc" \
  "$STAGE_DIR/usr/bin/g++" \
  "$STAGE_DIR/usr/bin/cpp" \
  "$STAGE_DIR/usr/include/stdio.h" \
  "$STAGE_DIR/usr/include/c++/16.2.0/iostream" \
  "$STAGE_DIR/usr/libexec/gcc/$LFS_TGT/16.2.0/cc1" \
  "$STAGE_DIR/usr/libexec/gcc/$LFS_TGT/16.2.0/cc1plus" \
  "$STAGE_DIR/usr/lib/gcc/$LFS_TGT/16.2.0/libgcc.a" \
  "$STAGE_DIR/usr/lib/gcc/$LFS_TGT/16.2.0/libgcc_eh.a" \
  "$STAGE_DIR/usr/sbin/ip" \
  "$STAGE_DIR/usr/bin/ping" \
  "$STAGE_DIR/etc/systemd/network/10-eth0.network" \
  "$STAGE_DIR/etc/systemd/network/10-lo.network" \
  "$STAGE_DIR/etc/systemd/resolved.conf.d/linx.conf" \
  "$STAGE_DIR/etc/systemd/system/serial-getty@ttyS0.service.d/login.conf"; do
  require_file "$f"
done
# Extended ecosystem packages are verified when their per-package stamps exist
# (linx64 reference rootfs) or when explicitly requested; other targets that
# have not rebuilt chapter08-extra-packages keep the base assertions only.
if [[ -f "$LFS_STAMPS/chapter08/bc.done" || "${REQUIRE_LFS_ECOSYSTEM:-0}" == 1 ]]; then
  for f in \
    "$STAGE_DIR/usr/bin/bc" \
    "$STAGE_DIR/usr/bin/bison" \
    "$STAGE_DIR/usr/bin/bzip2" \
    "$STAGE_DIR/usr/bin/eu-readelf" \
    "$STAGE_DIR/usr/bin/flex" \
    "$STAGE_DIR/usr/bin/gettext" \
    "$STAGE_DIR/usr/bin/msgfmt" \
    "$STAGE_DIR/usr/bin/ninja" \
    "$STAGE_DIR/usr/bin/perl" \
    "$STAGE_DIR/usr/bin/python3.14" \
    "$STAGE_DIR/usr/bin/autoconf" \
    "$STAGE_DIR/usr/bin/automake" \
    "$STAGE_DIR/usr/bin/libtool" \
    "$STAGE_DIR/usr/bin/meson" \
    "$STAGE_DIR/usr/bin/wheel" \
    "$STAGE_DIR/usr/lib/python3.14/site-packages/flit_core/__init__.py" \
    "$STAGE_DIR/usr/lib/python3.14/site-packages/packaging/__init__.py" \
    "$STAGE_DIR/usr/lib/python3.14/site-packages/setuptools/__init__.py" \
    "$STAGE_DIR/usr/lib/python3.14/site-packages/jinja2/__init__.py" \
    "$STAGE_DIR/usr/lib/python3.14/site-packages/markupsafe/__init__.py" \
    "$STAGE_DIR/usr/bin/less" \
    "$STAGE_DIR/usr/bin/pkgconf" \
    "$STAGE_DIR/usr/bin/sqlite3" \
    "$STAGE_DIR/usr/bin/zstd" \
    "$STAGE_DIR/usr/bin/lz4" \
    "$STAGE_DIR/usr/bin/gdbmtool" \
    "$STAGE_DIR/usr/sbin/e2fsck" \
    "$STAGE_DIR/usr/sbin/mke2fs" \
    "$STAGE_DIR/usr/lib/libbz2.so" \
    "$STAGE_DIR/usr/lib/libbz2.so.1.0" \
    "$STAGE_DIR/usr/lib/libelf.so" \
    "$STAGE_DIR/usr/lib/libdw.so" \
    "$STAGE_DIR/usr/lib/libpipeline.so" \
    "$STAGE_DIR/usr/lib/libffi.so" \
    "$STAGE_DIR/usr/lib/libffi.a" \
    "$STAGE_DIR/usr/include/ffi.h" \
    "$STAGE_DIR/usr/lib/libreadline.so" \
    "$STAGE_DIR/usr/lib/libgdbm.so" \
    "$STAGE_DIR/usr/lib/libsqlite3.so" \
    "$STAGE_DIR/usr/lib/libzstd.so" \
    "$STAGE_DIR/usr/lib/liblz4.so" \
    "$STAGE_DIR/usr/lib/libmpdec.so" \
    "$STAGE_DIR/usr/share/zoneinfo/UTC" \
    "$STAGE_DIR/etc/protocols" \
    "$STAGE_DIR/etc/services"; do
    require_file "$f"
  done
fi
for f in \
  "$STAGE_DIR/etc/lfs-release" \
  "$STAGE_DIR/etc/shells" \
  "$STAGE_DIR/etc/profile" \
  "$STAGE_DIR/etc/ld.so.conf" \
  "$STAGE_DIR/usr/lib/os-release"; do
  require_file "$f"
done
require_any "libc.a" "$STAGE_DIR$TARGET_LIBDIR/libc.a"
require_any "libm.a" "$STAGE_DIR$TARGET_LIBDIR/libm.a"
require_any "libstdc++.a" "$STAGE_DIR/usr/lib/libstdc++.a" "$STAGE_DIR/usr/lib64/libstdc++.a"
require_any "libstdc++.so.6.0.36" \
  "$STAGE_DIR/usr/lib/libstdc++.so.6.0.36" "$STAGE_DIR/usr/lib64/libstdc++.so.6.0.36"
require_any "libsupc++.a" "$STAGE_DIR/usr/lib/libsupc++.a" "$STAGE_DIR/usr/lib64/libsupc++.a"
require_any "libgcc_s.so.1" "$STAGE_DIR/usr/lib/libgcc_s.so.1" "$STAGE_DIR/usr/lib64/libgcc_s.so.1"
require_file "$STAGE_DIR/usr/bin/gdb"
require_file "$STAGE_DIR/usr/bin/gdbserver"
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  require_any "rcrt1.o" "$STAGE_DIR$TARGET_LIBDIR/rcrt1.o"
fi
[[ -L "$STAGE_DIR/sbin/init" ]] || die "missing /sbin/init symlink"
[[ -L "$STAGE_DIR/usr/sbin/agetty" ]] || die "missing /usr/sbin/agetty symlink"
[[ -L "$STAGE_DIR/usr/bin/cc" ]] || die "missing /usr/bin/cc symlink"
[[ -L "$STAGE_DIR/usr/bin/vi" ]] || die "missing /usr/bin/vi symlink"
[[ -L "$STAGE_DIR/usr/bin/pstree.x11" ]] || die "missing /usr/bin/pstree.x11 symlink"
[[ -L "$STAGE_DIR/etc/systemd/system/systemd-journal-flush.service" ]] ||
  die "systemd-journal-flush.service not masked"
[[ -L "$STAGE_DIR/etc/resolv.conf" ]] ||
  die "missing /etc/resolv.conf symlink to systemd-resolved stub"
[[ -L "$STAGE_DIR/etc/systemd/system/sysinit.target.wants/systemd-resolved.service" ]] ||
  die "systemd-resolved.service not enabled"
grep -q '^systemd-network:' "$STAGE_DIR/etc/passwd" || die "systemd-network account missing"
for p in tools usr/share/man usr/share/doc usr/share/locale usr/share/info usr/share/i18n; do
  [[ ! -e "$STAGE_DIR/$p" ]] || die "should be pruned: /$p"
done
if find "$STAGE_DIR" -name '*.la' | grep -q .; then
  die "libtool .la files leaked into stage"
fi
STAGE_LIBPATH="$STAGE_DIR$TARGET_LIBDIR:$STAGE_DIR$TARGET_SLIBDIR:$STAGE_DIR/usr/lib:$STAGE_DIR/lib64"
run_stage_bin() {
  if [[ "$TARGET_ARCH_LABEL" == "$(uname -m)" ]]; then
    "$STAGE_DIR$TARGET_DYNAMIC_LOADER_PATH" --library-path "$STAGE_LIBPATH" "$@"
  else
    "$QEMU_USER" -L "$STAGE_DIR" "$@"
  fi
}
# 目标机 gcc 静态链接必须带 -lgcc_eh，否则 libc.a 的 unwind 符号未解析。
static_trace="$(run_stage_bin "$STAGE_DIR/usr/bin/gcc" -static -### \
  -x c /dev/null -o /dev/null 2>&1 || true)"
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" == 1 ]]; then
  grep -q 'start-group -lgcc -lgcc_eh -lc --end-group' <<<"$static_trace" ||
    die "stage gcc specs missing -lgcc_eh in static link group"
else
  grep -q -- '-lgcc_eh' <<<"$static_trace" ||
    die "stage gcc static link missing -lgcc_eh"
fi
SPECS_FILE="$( { find "$STAGE_DIR/usr/lib/gcc" "$STAGE_DIR/usr/lib64/gcc" -maxdepth 3 -name specs 2>/dev/null || true; } | head -1 )"
[[ -n "$SPECS_FILE" ]] || die "stage gcc specs file missing"
grep -q '^\*self_spec:' "$SPECS_FILE" ||
  die "stage gcc specs missing default --sysroot=/ self_spec"
if [[ -f "$STAGE_DIR$TARGET_LIBDIR/rcrt1.o" ]]; then
  # static-pie 链接必须选 rcrt1.o + crtbeginS.o。
  static_pie_trace="$(run_stage_bin "$STAGE_DIR/usr/bin/gcc" -static-pie -### \
    -x c /dev/null -o /dev/null 2>&1 || true)"
  grep -q 'rcrt1.o' <<<"$static_pie_trace" ||
    die "stage gcc specs missing static-pie rcrt1.o"
  grep -q 'crtbeginS.o' <<<"$static_pie_trace" ||
    die "stage gcc specs missing static-pie crtbeginS.o"
fi

# 7. 尺寸预算（4096M ext4 镜像，含目标 gcc/g++/gdb 开发环境、扩展生态包与 vim 运行时；
#    riscv64 等带向量指令集表的 GCC 16 后端 strip-debug 后约 910M）。
STAGE_MAX_MB="${STAGE_MAX_MB:-1536}"
stage_mb=$(du -sm "$STAGE_DIR" | awk '{print $1}')
log "stage size: ${stage_mb}M (budget <= ${STAGE_MAX_MB}M)"
(( stage_mb <= STAGE_MAX_MB )) || die "stage too large: ${stage_mb}M (>${STAGE_MAX_MB}M)"

# 8. 目标二进制烟测：staging 内动态 bash 可运行。
smoke="$(run_stage_bin "$STAGE_DIR/usr/bin/bash" -c 'echo STAGE_BASH_OK')" ||
  die "staging bash smoke failed"
grep -qx 'STAGE_BASH_OK' <<<"$smoke" || die "staging bash smoke unexpected: $smoke"
log "staging bash smoke OK"

log "staging rootfs ready: $STAGE_DIR"
