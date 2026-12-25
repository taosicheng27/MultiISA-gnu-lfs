#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# Unprivileged userns + binfmt_misc + chroot dynamic validation.
#
# Registers linx64 -> static qemu-linx64 (private binfmt_misc instance inside
# a user+mount namespace when not root) and validates inside a minimal chroot:
#   - static linx binary
#   - dynamic (PIE) linx binary with signals/fork/pipe
#   - bash command substitution + pipeline (exercise rt_sigreturn)
#   - ldd against the chroot's /lib/ld-linux-linx64.so.1
#   - target gdb（ELF/反汇编启动）
#   - target vim（ex 模式编辑写文件）
#   - target ping（程序/动态库可运行）
#   - C++ 标准库（STL + 异常）动态/静态程序
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

QEMU_STATIC="${QEMU_STATIC_BIN:-$TARGET_HOST_BUILD_ROOT/qemu-static/qemu-linx64}"
if [[ ! -x "$QEMU_STATIC" && -x "$QEMU_USER" ]]; then
  QEMU_STATIC="$QEMU_USER"
fi
GCC="$LFS/tools/bin/$LFS_TGT-gcc"
GXX="$LFS/tools/bin/$LFS_TGT-g++"
BINFMT_DIR=/proc/sys/fs/binfmt_misc
NAME=linx64

# 非 root：优先进入私有 user+mount namespace（不需要 sudo）；若系统不支持
# userns 且 sudo 不可用则跳过（避免误报失败）。
if (( EUID != 0 )) && [[ "${CHROOT_IN_NS:-0}" != 1 ]]; then
  if unshare -Ur -m true 2>/dev/null; then
    export CHROOT_IN_NS=1
    exec unshare -Ur -m "$0" "$@"
  elif sudo -n true 2>/dev/null; then
    exec sudo -E "$0" "$@"
  else
    printf 'SKIP: 需要 root/sudo 或可用 unprivileged user namespace 才能做 binfmt+chroot 验证\n'
    exit 0
  fi
fi

if [[ "${CHROOT_IN_NS:-0}" == 1 ]]; then
  mount -t binfmt_misc binfmt_misc "$BINFMT_DIR" ||
    die "failed to mount private binfmt_misc"
fi

if [[ ! -x "$QEMU_STATIC" ]]; then
  printf 'SKIP: static qemu missing: %s (run make qemu-static)\n' "$QEMU_STATIC"
  exit 0
fi
require_exec "$GCC"
require_exec "$GXX"
require_dir "$BINFMT_DIR"

WORK="$TARGET_HOST_BUILD_ROOT/chroot-test"
REGISTERED=0
cleanup() {
  if (( REGISTERED )) && [[ -e "$BINFMT_DIR/$NAME" ]]; then
    echo -1 >"$BINFMT_DIR/$NAME" 2>/dev/null || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

rm -rf "$WORK"
mkdir -p "$WORK"/lib "$WORK"/usr/bin "$WORK"/usr/lib "$WORK"/usr/share \
         "$WORK"/dev "$WORK"/tmp "$WORK"/etc
ln -s usr/bin "$WORK/bin"
cp "$LFS/lib/ld-linux-linx64.so.1" "$LFS/lib/libc.so.6" "$WORK/lib/"
cp "$LFS/usr/bin/bash" "$LFS/usr/bin/ldd" "$WORK/usr/bin/"
: >"$WORK/dev/null"
chmod 666 "$WORK/dev/null"

# gdb/vim/ping 需要的运行时共享库（按 SONAME 复制为实际文件，适配 chroot 内 /usr/lib）。
copy_lib() {
  local name="$1" src=""
  local dir
  for dir in "$LFS/lib" "$LFS/usr/lib"; do
    if [[ -f "$dir/$name" || -L "$dir/$name" ]]; then
      src="$dir/$name"
      break
    fi
  done
  [[ -n "$src" ]] || die "chroot: missing target library $name"
  cp -L "$src" "$WORK/usr/lib/$name"
}
for lib in libm.so.6 libtinfow.so.6 libncursesw.so.6 libexpat.so.1 \
           liblzma.so.5 libstdc++.so.6 libgcc_s.so.1 libacl.so.1; do
  copy_lib "$lib"
done
for opt_lib in libzstd.so.1 libz.so.1; do
  if [[ -e "$LFS/lib/$opt_lib" || -e "$LFS/usr/lib/$opt_lib" ]]; then
    copy_lib "$opt_lib"
  fi
done

# 目标系统 gdb（优先取 build/lfs 内已安装版本）、vim/ping（来自 build/lfs）。
GDB_SRC="$LFS/usr/bin/gdb"
if [[ ! -x "$GDB_SRC" && -x "$TARGET_OUT_ROOT/gdb-target/bin/gdb" ]]; then
  GDB_SRC="$TARGET_OUT_ROOT/gdb-target/bin/gdb"
fi
if [[ ! -x "$GDB_SRC" && -x "$TARGET_OUT_ROOT/gdb-target/bin/linx64-unknown-linux-gnu-gdb" ]]; then
  GDB_SRC="$TARGET_OUT_ROOT/gdb-target/bin/linx64-unknown-linux-gnu-gdb"
fi
require_exec "$GDB_SRC"
require_exec "$LFS/usr/bin/vim"
require_exec "$LFS/usr/bin/ping"
cp "$GDB_SRC" "$WORK/usr/bin/gdb"
ln -sfn gdb "$WORK/usr/bin/linx64-unknown-linux-gnu-gdb"
for gdb_share in "$LFS/usr/share/gdb" "$TARGET_OUT_ROOT/gdb-target/share/gdb"; do
  if [[ -d "$gdb_share" ]]; then
    mkdir -p "$WORK/usr/share/gdb"
    cp -a "$gdb_share/." "$WORK/usr/share/gdb/"
    break
  fi
done
cp "$LFS/usr/bin/vim" "$WORK/usr/bin/vim"
ln -sfn vim "$WORK/usr/bin/vi"
if [[ -d "$LFS/usr/share/vim" ]]; then
  cp -a "$LFS/usr/share/vim" "$WORK/usr/share/vim"
fi
cp -p "$LFS/usr/bin/ping" "$WORK/usr/bin/ping"
if [[ -f "$LFS/etc/protocols" ]]; then
  cp "$LFS/etc/protocols" "$WORK/etc/protocols"
fi

MAGIC='\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xe9\x00'
MASK='\xff\xff\xff\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\xfe\xff\xff\xff'
# 注意：magic/mask 里的 \xNN 由内核 binfmt_misc 自行解码；这里必须用 %s
# 原样写入（%b 会先被 shell 解成 NUL 字节，导致 kernel 只截到 7 字节 magic，
# 误匹配所有 64-bit ELF）。
ENTRY=":${NAME}:M::${MAGIC}:${MASK}:${QEMU_STATIC}:F"
if [[ -e "$BINFMT_DIR/$NAME" ]]; then
  echo -1 >"$BINFMT_DIR/$NAME" 2>/dev/null || true
fi
printf '%s\n' "$ENTRY" >"$BINFMT_DIR/register"
REGISTERED=1
require_file "$BINFMT_DIR/$NAME"

cat >"$WORK/tmp/chroot_probe.c" <<'CEOF'
#include <stdio.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

static volatile sig_atomic_t got_usr1 = 0;
static void on_usr1(int sig)
{
  (void)sig;
  got_usr1++;
}

int main(void)
{
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = on_usr1;
  sigemptyset(&sa.sa_mask);
  if (sigaction(SIGUSR1, &sa, NULL) != 0)
    return 11;
  if (raise(SIGUSR1) != 0)
    return 12;
  if (got_usr1 != 1)
    return 13;

  int fds[2];
  if (pipe(fds) != 0)
    return 14;
  pid_t p = fork();
  if (p < 0)
    return 15;
  if (p == 0) {
    close(fds[0]);
    const char *msg = "pipe-ok";
    if (write(fds[1], msg, strlen(msg)) != (ssize_t)strlen(msg))
      _exit(16);
    close(fds[1]);
    _exit(7);
  }
  close(fds[1]);
  char buf[16] = {0};
  ssize_t n = read(fds[0], buf, sizeof(buf) - 1);
  close(fds[0]);
  int st = 0;
  if (waitpid(p, &st, 0) != p)
    return 17;
  if (!WIFEXITED(st) || WEXITSTATUS(st) != 7)
    return 18;
  if (n != 7 || strcmp(buf, "pipe-ok") != 0)
    return 19;
  puts("dynamic chroot linx");
  fflush(stdout);
  return 42;
}
CEOF
"$GCC" -g -fPIE -pie "$WORK/tmp/chroot_probe.c" -o "$WORK/usr/bin/chroot-dyn" ||
  die "failed to compile dynamic chroot test"

# C++ 标准库程序：STL 容器 + 字符串流 + 异常；分别生成动态/静态版本。
cat >"$WORK/tmp/cxx-stl.cpp" <<'CXXEOF'
#include <algorithm>
#include <exception>
#include <iostream>
#include <map>
#include <numeric>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

int main ()
{
  std::vector<int> v {5, 1, 4, 2, 3};
  std::sort (v.begin (), v.end ());
  int sum = std::accumulate (v.begin (), v.end (), 0);
  std::map<std::string, int> m {{"linx", 1}, {"stl", 2}};
  std::ostringstream os;
  os << "sum=" << sum << " keys=" << m.size ();
  try
    {
      throw std::runtime_error ("stl-eh");
    }
  catch (const std::exception &e)
    {
      os << " caught=" << e.what ();
    }
  std::cout << "cxx-stl " << os.str () << std::endl;
  return (sum == 15 && m.size () == 2
          && os.str ().find ("caught=stl-eh") != std::string::npos) ? 0 : 1;
}
CXXEOF
"$GXX" -O2 -g -fPIE -pie "$WORK/tmp/cxx-stl.cpp" \
  -o "$WORK/usr/bin/cxx-stl-dyn" ||
  die "failed to compile dynamic C++ STL chroot test"
"$GXX" -O2 -g -static "$WORK/tmp/cxx-stl.cpp" \
  -o "$WORK/usr/bin/cxx-stl-static" ||
  die "failed to compile static C++ STL chroot test"
if [[ -f "$TARGET_OUT_ROOT/demos/hello" ]]; then
  cp "$TARGET_OUT_ROOT/demos/hello" "$WORK/usr/bin/hello-static"
else
  cat >"$WORK/tmp/hello.c" <<'HEOF'
#include <stdio.h>
int main(void) { puts("hello linx"); return 0; }
HEOF
  "$GCC" -static "$WORK/tmp/hello.c" -o "$WORK/usr/bin/hello-static" ||
    die "failed to compile static chroot hello"
fi

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

run_chroot() {
  local out rc
  set +e
  out="$(timeout 20 chroot "$WORK" "$@" 2>&1)"
  rc=$?
  set -e
  printf '%s\n' "$out" >"$WORK/tmp/last.out"
  LAST_OUT="$out"
  LAST_RC="$rc"
}

# 1. static linx binary in chroot
run_chroot /usr/bin/hello-static
if (( LAST_RC == 0 )) && [[ "$LAST_OUT" == "hello linx" ]]; then
  ok "static chroot hello (rc=0)"
else
  bad "static chroot hello: rc=$LAST_RC out='$LAST_OUT'"
fi

# 2. dynamic linx binary: signal handler restore, fork/pipe/wait, return 42
run_chroot /usr/bin/chroot-dyn
if (( LAST_RC == 42 )) && [[ "$LAST_OUT" == "dynamic chroot linx" ]]; then
  ok "dynamic chroot chroot-dyn (rc=42, signal+fork+pipe)"
else
  bad "dynamic chroot chroot-dyn: rc=$LAST_RC out='$LAST_OUT'"
fi

# 3. bash command substitution and pipeline (rt_sigreturn / SIGCHLD path)
run_chroot /usr/bin/bash -c 'x=$(echo subst-ok); echo "$x"; echo pipe-ok | { read l; echo "$l"; }'
if (( LAST_RC == 0 )) && [[ "$LAST_OUT" == $'subst-ok\npipe-ok' ]]; then
  ok "bash command substitution + pipe (rc=0)"
else
  bad "bash command substitution + pipe: rc=$LAST_RC out='$LAST_OUT'"
fi

# 4. ldd script via shebang (/bin/bash -> /usr/bin/bash)
run_chroot /usr/bin/ldd /usr/bin/chroot-dyn
if (( LAST_RC == 0 )) && [[ "$LAST_OUT" == *"libc.so.6 => /lib/libc.so.6"* ]]; then
  ok "ldd chroot-dyn (libc.so.6 => /lib/libc.so.6)"
else
  bad "ldd chroot-dyn: rc=$LAST_RC out='$LAST_OUT'"
fi

# 5. target gdb: batch ELF disassemble
run_chroot /usr/bin/gdb --batch -ex 'set charset UTF-8' \
  -ex 'file /usr/bin/chroot-dyn' -ex 'disassemble main'
if (( LAST_RC == 0 )) && [[ "$LAST_OUT" == *"Dump of assembler code"* ]]; then
  ok "gdb batch disassemble chroot-dyn (rc=0)"
else
  bad "gdb batch disassemble: rc=$LAST_RC out='$LAST_OUT'"
fi

# 6. target vim: ex mode edit + write file
run_chroot /usr/bin/vim --clean -es -u NONE \
  -c 'call setline(1, "chroot-vim")' -c 'w! /tmp/vim-chroot.txt' -c 'q!'
if (( LAST_RC == 0 )) && grep -q 'chroot-vim' "$WORK/tmp/vim-chroot.txt" 2>/dev/null; then
  ok "vim ex edit/write /tmp/vim-chroot.txt (rc=0)"
else
  bad "vim ex edit: rc=$LAST_RC file=$(tr '\n' ' ' <"$WORK/tmp/vim-chroot.txt" 2>/dev/null)"
fi

# 7. target ping: binary + libc startup (--help)
run_chroot /usr/bin/ping --help
if (( LAST_RC == 0 )) && [[ "$LAST_OUT" == *"Usage: ping"* ]]; then
  ok "ping --help (rc=0)"
else
  bad "ping --help: rc=$LAST_RC out='$LAST_OUT'"
fi

# 8. C++ standard library dynamic program (STL + exception + libstdc++.so.6)
run_chroot /usr/bin/cxx-stl-dyn
if (( LAST_RC == 0 )) && [[ "$LAST_OUT" == "cxx-stl sum=15 keys=2 caught=stl-eh" ]]; then
  ok "C++ STL dynamic program (libstdc++.so.6, rc=0)"
else
  bad "C++ STL dynamic program: rc=$LAST_RC out='$LAST_OUT'"
fi

# 9. C++ standard library static program (libstdc++.a linked)
run_chroot /usr/bin/cxx-stl-static
if (( LAST_RC == 0 )) && [[ "$LAST_OUT" == "cxx-stl sum=15 keys=2 caught=stl-eh" ]]; then
  ok "C++ STL static program (libstdc++.a, rc=0)"
else
  bad "C++ STL static program: rc=$LAST_RC out='$LAST_OUT'"
fi

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
