#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# PTO note 规范化小样验证（B3）：
#   - gas/ld -r 产生的重复 .note.pto.isa 记录（n × 184B）用 objcopy 折叠为单条 184B
#   - 折叠后记录必须等于 components.lock 派生的规范记录；其余 section 内容不变
#   - 静态/linked shared 小样在 qemu 下运行；真实 libc.so.6 / ld.so 拷贝小样验证
#   - identity 不一致（0.58.3）时拒绝改写；二次运行幂等
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

TOOLS="${PTO_NOTE_TOOLS:-$LFS/tools/bin}"
AS="$TOOLS/$LFS_TGT-as"
LD="$TOOLS/$LFS_TGT-ld"
OBJCOPY="$TOOLS/$LFS_TGT-objcopy"
NORMALIZE="$ROOT/scripts/normalize-pto-note.py"
QEMU="$TARGET_HOST_BUILD_ROOT/qemu-static/qemu-linx64"
if [[ ! -x "$QEMU" && -x "$QEMU_USER" ]]; then
  QEMU="$QEMU_USER"
fi

if [[ ! -x "$AS" || ! -x "$LD" || ! -x "$OBJCOPY" ]]; then
  printf 'SKIP: 缺少 Linx binutils（%s）\n' "$TOOLS"
  exit 0
fi
require_exec "$QEMU"
require_file "$NORMALIZE"

WORK="${WORK:-$(mktemp -d --tmpdir="$TMP_ROOT" linx-pto-note.XXXXXX)}"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

CANON="$WORK/canonical.bin"
python3 "$NORMALIZE" --emit-record "$CANON" >/dev/null
canon_size=$(stat -c '%s' "$CANON")
if (( canon_size == 184 )); then
  ok "canonical record size = 184B"
else
  bad "canonical record size = $canon_size (want 184)"
fi

# 解析 ELF：输出每节 (name,type,flags,addr,size)，并把有内容节的内容存到目录。
elf_dump() {
  local elf="$1" outdir="$2"
  mkdir -p "$outdir"
  python3 - "$elf" "$outdir" <<'PY'
import json, os, struct, sys
path, outdir = sys.argv[1], sys.argv[2]
d = open(path, 'rb').read()
shoff = struct.unpack_from('<Q', d, 0x28)[0]
shent = struct.unpack_from('<H', d, 0x3a)[0]
shnum = struct.unpack_from('<H', d, 0x3c)[0]
shstr = struct.unpack_from('<H', d, 0x3e)[0]
def sh(i):
    return struct.unpack_from('<IIQQQQIIQQ', d, shoff + i * shent)
strtab_hdr = sh(shstr)
strtab = d[strtab_hdr[4]:strtab_hdr[4] + strtab_hdr[5]]
meta = {'size': len(d), 'sections': [], 'phdr': []}
for i in range(shnum):
    name_off, typ, flags, addr, off, size, link, info, align, ent = sh(i)
    end = strtab.find(b'\0', name_off)
    name = strtab[name_off:end].decode('utf-8', 'replace') if name_off < len(strtab) else ''
    meta['sections'].append({'name': name, 'type': typ, 'flags': flags,
                             'addr': addr, 'size': size})
    if typ != 8 and size and name and name != '.note.pto.isa':
        safe = name.replace('/', '_')
        open(os.path.join(outdir, safe), 'wb').write(d[off:off + size])
json.dump(meta, open(os.path.join(outdir, 'meta.json'), 'w'))
PY
}

# 比较 before/after 的全部非 note section 内容与虚拟地址。
compare_non_note() {
  local before="$1" after="$2" label="$3"
  python3 - "$before" "$after" <<'PY'
import json, os, sys
b, a = sys.argv[1:3]
mb = json.load(open(os.path.join(b, 'meta.json')))
ma = json.load(open(os.path.join(a, 'meta.json')))
sb = [s for s in mb['sections'] if s['name']]
sa = [s for s in ma['sections'] if s['name']]
errors = []
if [s['name'] for s in sb] != [s['name'] for s in sa]:
    errors.append('section name list changed')
else:
    for x, y in zip(sb, sa):
        if x['name'] == '.note.pto.isa':
            continue
        if (x['type'], x['flags'], x['addr'], x['size']) != (y['type'], y['flags'], y['addr'], y['size']):
            errors.append(f"{x['name']}: header changed {x} -> {y}")
        if x['type'] != 8 and x['size']:
            fb = open(os.path.join(b, x['name'].replace('/', '_')), 'rb').read()
            fa = open(os.path.join(a, x['name'].replace('/', '_')), 'rb').read()
            if fb != fa:
                errors.append(f"{x['name']}: content changed")
if errors:
    print('\n'.join(errors), file=sys.stderr)
    sys.exit(1)
PY
}

# 读 note 节大小（十进制）。
note_size() {
  python3 - "$1" <<'PY'
import struct, sys
d = open(sys.argv[1], 'rb').read()
shoff = struct.unpack_from('<Q', d, 0x28)[0]
shent = struct.unpack_from('<H', d, 0x3a)[0]
shnum = struct.unpack_from('<H', d, 0x3c)[0]
shstr = struct.unpack_from('<H', d, 0x3e)[0]
def sh(i):
    return struct.unpack_from('<IIQQQQIIQQ', d, shoff + i * shent)
so = sh(shstr)
st = d[so[4]:so[4] + so[5]]
for i in range(shnum):
    name_off, typ, flags, addr, off, size, *_ = sh(i)
    end = st.find(b'\0', name_off)
    if name_off < len(st) and st[name_off:end] == b'.note.pto.isa':
        sys.stdout.write(str(size))
        sys.exit(0)
sys.stdout.write('0')
PY
}

dump_note() {
  python3 - "$1" "$2" <<'PY'
import struct, sys
d = open(sys.argv[1], 'rb').read()
out = sys.argv[2]
shoff = struct.unpack_from('<Q', d, 0x28)[0]
shent = struct.unpack_from('<H', d, 0x3a)[0]
shnum = struct.unpack_from('<H', d, 0x3c)[0]
shstr = struct.unpack_from('<H', d, 0x3e)[0]
def sh(i):
    return struct.unpack_from('<IIQQQQIIQQ', d, shoff + i * shent)
so = sh(shstr)
st = d[so[4]:so[4] + so[5]]
for i in range(shnum):
    name_off, typ, flags, addr, off, size, *_ = sh(i)
    end = st.find(b'\0', name_off)
    if name_off < len(st) and st[name_off:end] == b'.note.pto.isa':
        open(out, 'wb').write(d[off:off + size])
        sys.exit(0)
sys.exit(1)
PY
}

cat >"$WORK/a.s" <<'EOF'
.text
.globl a
a:
C.BSTART.STD
addi zero, 1, ->a0
C.BSTART.STD RET
setc.tgt ra
c.bstop
EOF
cat >"$WORK/b.s" <<'EOF'
.text
.globl b
b:
C.BSTART.STD
addi zero, 2, ->a0
C.BSTART.STD RET
setc.tgt ra
c.bstop
EOF

echo "== samples: gas object / ld -r / ld -shared =="
"$AS" -o "$WORK/a.o" "$WORK/a.s"
"$AS" -o "$WORK/b.o" "$WORK/b.s"
"$LD" -r "$WORK/a.o" "$WORK/b.o" -o "$WORK/ab.o"
"$LD" -shared "$WORK/ab.o" -o "$WORK/ab.so"

sz_gas=$(note_size "$WORK/a.o")
[[ "$sz_gas" == 184 ]] && ok "gas object note is 184B" ||
  bad "gas object note is ${sz_gas}B"
sz_r=$(note_size "$WORK/ab.o")
[[ "$sz_r" == 368 ]] && ok "ld -r sample note is 368B (2 records)" ||
  bad "ld -r sample note is ${sz_r}B (want 368)"
sz_so=$(note_size "$WORK/ab.so")
[[ "$sz_so" == 368 ]] && ok "ld -shared sample note is 368B (duplicate)" ||
  bad "ld -shared sample note is ${sz_so}B (want 368)"

elf_dump "$WORK/a.o" "$WORK/d-a-before"
elf_dump "$WORK/ab.o" "$WORK/d-ab-before"
elf_dump "$WORK/ab.so" "$WORK/d-so-before"

echo "== check mode reports duplicate without modifying =="
set +e
python3 "$NORMALIZE" --check --objcopy "$OBJCOPY" "$WORK/ab.o" "$WORK/ab.so" >"$WORK/check1.log" 2>&1
rc=$?
set -e
if (( rc == 1 )) && grep -q 'needs-normalize' "$WORK/check1.log"; then
  ok "check mode flags duplicates (rc=1)"
else
  bad "check mode rc=$rc"
  cat "$WORK/check1.log"
fi
[[ "$(note_size "$WORK/ab.o")" == 368 ]] && ok "check mode leaves files untouched" ||
  bad "check mode modified files"

echo "== normalize samples =="
python3 "$NORMALIZE" --objcopy "$OBJCOPY" "$WORK/a.o" "$WORK/ab.o" "$WORK/ab.so" \
  >"$WORK/normalize1.log"
grep -q 'normalized=2' "$WORK/normalize1.log" && ok "normalized 2 duplicate-note samples" ||
  bad "unexpected normalize summary: $(tail -1 "$WORK/normalize1.log")"

for f in "$WORK/a.o" "$WORK/ab.o" "$WORK/ab.so"; do
  base="$(basename "$f")"
  if [[ "$(note_size "$f")" == 184 ]]; then
    ok "$base note is 184B after normalize"
  else
    bad "$base note is $(note_size "$f")B after normalize"
  fi
  dump_note "$f" "$WORK/$base.note"
  if cmp -s "$WORK/$base.note" "$CANON"; then
    ok "$base note matches canonical record"
  else
    bad "$base note differs from canonical record"
  fi
done

elf_dump "$WORK/a.o" "$WORK/d-a-after"
elf_dump "$WORK/ab.o" "$WORK/d-ab-after"
elf_dump "$WORK/ab.so" "$WORK/d-so-after"
for pair in "a-before:d-a-after:a.o" "ab-before:d-ab-after:ab.o" "so-before:d-so-after:ab.so"; do
  IFS=: read -r before after label <<<"$pair"
  if compare_non_note "$WORK/d-$before" "$WORK/$after" "$label"; then
    ok "$label: all non-note sections unchanged"
  else
    bad "$label: non-note sections changed"
  fi
done

echo "== idempotent second run =="
sha_before=$(sha256sum "$WORK/ab.o" | cut -d' ' -f1)
python3 "$NORMALIZE" --check --objcopy "$OBJCOPY" "$WORK/a.o" "$WORK/ab.o" "$WORK/ab.so" \
  >"$WORK/check2.log"
python3 "$NORMALIZE" --objcopy "$OBJCOPY" "$WORK/ab.o" >"$WORK/normalize2.log"
grep -q 'normalized=0' "$WORK/normalize2.log" && ok "second normalize is no-op" ||
  bad "second normalize re-normalized: $(tail -1 "$WORK/normalize2.log")"
[[ "$(sha256sum "$WORK/ab.o" | cut -d' ' -f1)" == "$sha_before" ]] &&
  ok "file bytes unchanged on idempotent run" || bad "idempotent run changed bytes"

echo "== identity mismatch is rejected =="
cp "$WORK/a.o" "$WORK/bad.o"
python3 - "$CANON" "$WORK/bad.bin" <<'PY'
import sys
blob = bytearray(open(sys.argv[1], 'rb').read())
i = blob.find(b'0.58.6')
assert i >= 0
blob[i:i + 6] = b'0.58.3'
open(sys.argv[2], 'wb').write(blob)
PY
"$OBJCOPY" --update-section ".note.pto.isa=$WORK/bad.bin" "$WORK/bad.o"
bad_sha=$(sha256sum "$WORK/bad.o" | cut -d' ' -f1)
set +e
python3 "$NORMALIZE" --objcopy "$OBJCOPY" "$WORK/bad.o" >"$WORK/bad.log" 2>&1
rc=$?
set -e
if (( rc == 1 )) && grep -q 'identity differs' "$WORK/bad.log"; then
  ok "0.58.3 identity rejected (rc=1)"
else
  bad "foreign identity rc=$rc"
  cat "$WORK/bad.log"
fi
[[ "$(sha256sum "$WORK/bad.o" | cut -d' ' -f1)" == "$bad_sha" ]] &&
  ok "rejected file left untouched" || bad "rejected file was modified"

echo "== qemu runtime smoke (static sample from ld -r) =="
cat >"$WORK/st.s" <<'EOF'
.text
.globl _start
_start:
C.BSTART.STD
addi zero, 42, ->a0
addi zero, 93, ->a7
acrc 1
c.bstop
EOF
"$AS" -o "$WORK/st.o" "$WORK/st.s"
"$LD" -r "$WORK/st.o" "$WORK/a.o" -o "$WORK/st-r.o"
# 保留重复 note 与规范化后各跑一次，确认两者退出码一致。
"$LD" -static -e _start "$WORK/st-r.o" -o "$WORK/st-dup.elf"
"$LD" -static -e _start "$WORK/st-r.o" -o "$WORK/st-norm.elf"
python3 "$NORMALIZE" --objcopy "$OBJCOPY" "$WORK/st-norm.elf" >/dev/null
for elf in st-dup.elf st-norm.elf; do
  set +e
  "$QEMU" "$WORK/$elf"
  rc=$?
  set -e
  if (( rc == 42 )); then
    ok "$elf runs under qemu (exit 42, note=$(note_size "$WORK/$elf")B)"
  else
    bad "$elf exit=$rc (want 42)"
  fi
done

echo "== real libc.so.6 / ld.so copies =="
LIBC="$LFS/lib/libc.so.6"
LDSO="$LFS/lib/ld-linux-linx64.so.1"
BASH="$LFS/usr/bin/bash"
if [[ -f "$LIBC" && -f "$LDSO" && -f "$BASH" ]]; then
  cp -p "$LIBC" "$WORK/libc.so.6"
  cp -p "$LDSO" "$WORK/ld-linux-linx64.so.1"
  libc_before=$(note_size "$WORK/libc.so.6")
  ldso_before=$(note_size "$WORK/ld-linux-linx64.so.1")
  elf_dump "$WORK/ld-linux-linx64.so.1" "$WORK/d-ldso-before"
  python3 "$NORMALIZE" --objcopy "$OBJCOPY" "$WORK/libc.so.6" "$WORK/ld-linux-linx64.so.1" \
    >"$WORK/normalize-real.log"
  libc_after=$(note_size "$WORK/libc.so.6")
  ldso_after=$(note_size "$WORK/ld-linux-linx64.so.1")
  if (( libc_after == 184 && libc_before > 184 )); then
    ok "libc.so.6 note ${libc_before}B -> ${libc_after}B"
  else
    bad "libc.so.6 note ${libc_before}B -> ${libc_after}B"
  fi
  if (( ldso_after == 184 && ldso_before > 184 )); then
    ok "ld.so note ${ldso_before}B -> ${ldso_after}B"
  else
    bad "ld.so note ${ldso_before}B -> ${ldso_after}B"
  fi
  elf_dump "$WORK/ld-linux-linx64.so.1" "$WORK/d-ldso-after"
  if compare_non_note "$WORK/d-ldso-before" "$WORK/d-ldso-after" "ld.so"; then
    ok "ld.so: all non-note sections unchanged"
  else
    bad "ld.so: non-note sections changed"
  fi

  # 小型 sysroot 烟测：规范化后的 ld.so/libc 能否运行 bash。
  mkdir -p "$WORK/sysroot/lib" "$WORK/sysroot/usr/bin"
  cp -p "$WORK/ld-linux-linx64.so.1" "$WORK/sysroot/lib/"
  cp -p "$WORK/libc.so.6" "$WORK/sysroot/lib/"
  cp -p "$BASH" "$WORK/sysroot/usr/bin/bash"
  set +e
  out=$(timeout 20 "$QEMU" -L "$WORK/sysroot" "$WORK/sysroot/usr/bin/bash" \
          -c 'echo PTO_NOTE_SMOKE_OK' 2>"$WORK/smoke.err")
  rc=$?
  set -e
  if (( rc == 0 )) && [[ "$out" == "PTO_NOTE_SMOKE_OK" ]]; then
    ok "bash runs with 184B-note ld.so/libc.so.6"
  else
    bad "bash smoke rc=$rc out='$out'"
    tail -3 "$WORK/smoke.err" | sed 's/^/       /'
  fi
else
  printf '  SKIP: %s 或 %s 不存在（先构建 glibc-shared）\n' "$LIBC" "$LDSO"
fi

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
