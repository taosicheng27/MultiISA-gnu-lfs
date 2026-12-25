#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 引导构建步骤：使用 LLVM-Toolchain Clang/LLD 与 musl-Sysroot musl 从纯文本源码编译 Smoke-ELF（vendor/hello/hello-linx64.elf）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"

HELLO_WORK="$BOOT_WORK/build/hello"
HELLO_OUT="$BASELINE/hello/hello-linx64.elf"

require_exec "$LLVM_BIN/clang"
require_exec "$LLVM_BIN/ld.lld"
for art in usr/include/stdio.h lib/libc.a lib/rcrt1.o lib/crti.o lib/crtn.o lib/liblinx_builtin_rt.a; do
  require_file "$MUSL_SYSROOT/$art"
done

rm -rf "$HELLO_WORK"
mkdir -p "$HELLO_WORK" "$(dirname "$HELLO_OUT")"

cat >"$HELLO_WORK/hello.c" <<'EOF'
#include <stdio.h>

int main(void)
{
    puts("Hello, Linx!");
    return 0;
}
EOF

log "[50] compiling Smoke-ELF hello-linx64.elf (-static -Wl,-pie --image-base=0x40000000)"
"$LLVM_BIN/clang" -target linx64-unknown-linux-musl \
  --sysroot "$MUSL_SYSROOT" -fPIE \
  -ffile-prefix-map="$HELLO_WORK=." \
  -c "$HELLO_WORK/hello.c" -o "$HELLO_WORK/hello.o"

"$LLVM_BIN/clang" -target linx64-unknown-linux-musl \
  --sysroot "$MUSL_SYSROOT" -static -Wl,-pie -fuse-ld=lld -nostdlib \
  "$MUSL_SYSROOT/lib/rcrt1.o" \
  "$MUSL_SYSROOT/lib/crti.o" \
  "$HELLO_WORK/hello.o" \
  "$MUSL_SYSROOT/lib/liblinx_builtin_rt.a" \
  "$MUSL_SYSROOT/lib/libc.a" \
  "$MUSL_SYSROOT/lib/crtn.o" \
  -Wl,--image-base=0x40000000 \
  -o "$HELLO_OUT"

python3 - "$HELLO_OUT" <<'PY'
import pathlib, struct, sys
data = pathlib.Path(sys.argv[1]).read_bytes()
assert len(data) >= 64 and data[:6] == b"\x7fELF\x02\x01", "not ELF64 LE"
e_type, e_machine = struct.unpack_from("<HH", data, 16)
assert e_type == 3 and e_machine == 233, f"expected ET_DYN(3)/EM_LINX(233), got {e_type}/{e_machine}"
phoff = struct.unpack_from("<Q", data, 32)[0]
phentsize, phnum = struct.unpack_from("<HH", data, 54)
for i in range(phnum):
    p_type = struct.unpack_from("<I", data, phoff + i * phentsize)[0]
    assert p_type != 3, "unexpected PT_INTERP in static-pie ELF"
PY

log "[50] Smoke-ELF ready: $HELLO_OUT"
