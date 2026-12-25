#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 回归：GNU as/ld 与 clang/llvm-mc/lld 的差分 + 端到端运行。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

TOOLS="$TARGET_OUT_ROOT/binutils/bin"
AS="$TOOLS/linx64-unknown-linux-gnu-as"
LD="$TOOLS/linx64-unknown-linux-gnu-ld"
WORK="${WORK:-$(mktemp -d --tmpdir="$TMP_ROOT" linx-binutils-test.XXXXXX)}"
PASS=0
FAIL=0

require_exec "$AS"
require_exec "$LD"

ok() { printf '  PASS %s\n' "$*"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }

# Extract .text bytes from an ELF object.
text_hex() {
  python3 - "$1" <<'PY'
import struct, sys
d = open(sys.argv[1], 'rb').read()
shoff = struct.unpack_from('<Q', d, 0x28)[0]
shent = struct.unpack_from('<H', d, 0x3a)[0]
shnum = struct.unpack_from('<H', d, 0x3c)[0]
shstr = struct.unpack_from('<H', d, 0x3e)[0]
def sh(i):
    return struct.unpack_from('<IIQQQQ', d, shoff + i * shent)
_, _, _, _, so, ss = sh(shstr)
st = d[so:so + ss]
def nm(o):
    e = st.find(b'\0', o)
    return st[o:e].decode()
for i in range(shnum):
    name, typ, flags, addr, off, size = sh(i)
    if nm(name) == '.text':
        sys.stdout.write(d[off:off + size].hex())
        break
PY
}

echo "== corpus differential =="
for src in "$ROOT"/tests/corpus/*.c; do
  [[ -e "$src" ]] || continue
  base="$(basename "$src" .c)"
  "$LLVM_BIN/clang" --target=linx64-unknown-linux-gnu -O1 -fno-pic \
    -S -nostdlibinc -ffreestanding "$src" -o "$WORK/$base.s"
  # clang emits `#` comments mid-line; gas only treats a line-start `#` as a
  # comment (`#` is a queue-register character).  GCC is told to emit `//`
  # instead (ASM_COMMENT_START), and the dedicated inline-comment test below
  # covers that path, so strip the `#` form here to compare encodings.
  sed -E 's/[[:space:]]+#.*$//; /^[[:space:]]*#/d' "$WORK/$base.s" >"$WORK/$base.clean.s"
  "$LLVM_BIN/clang" --target=linx64-unknown-linux-gnu -c "$WORK/$base.clean.s" \
    -o "$WORK/$base.clang.o"
  if "$AS" -o "$WORK/$base.gas.o" "$WORK/$base.clean.s" 2>"$WORK/$base.err"; then
    if [[ "$(text_hex "$WORK/$base.gas.o")" == "$(text_hex "$WORK/$base.clang.o")" ]]; then
      ok "$base .text matches clang"
    else
      bad "$base .text differs"
    fi
  else
    bad "$base gas failed: $(head -1 "$WORK/$base.err")"
  fi
done

echo "== asm corpus differential =="
for src in "$ROOT"/tests/corpus/*.S; do
  [[ -e "$src" ]] || continue
  base="$(basename "$src" .S)"
  if "$AS" -o "$WORK/$base.gas.o" "$src" 2>"$WORK/$base.err"; then
    "$LLVM_BIN/clang" --target=linx64-unknown-linux-gnu -c "$src" \
      -o "$WORK/$base.clang.o" 2>>"$WORK/$base.err"
    gas_dis="$("$LLVM_BIN/llvm-objdump" -d --no-show-raw-insn "$WORK/$base.gas.o" |
      tail -n +4)"
    clang_dis="$("$LLVM_BIN/llvm-objdump" -d --no-show-raw-insn "$WORK/$base.clang.o" |
      tail -n +4)"
    gas_txt="$(text_hex "$WORK/$base.gas.o")"
    clang_txt="$(text_hex "$WORK/$base.clang.o")"
    gas_ops="$("$LLVM_BIN/llvm-objdump" -d "$WORK/$base.gas.o" |
      awk '/^[ ]*[0-9a-f]+:/{sub(/^ *[0-9a-f]+: */,""); print}')"
    clang_ops="$("$LLVM_BIN/llvm-objdump" -d "$WORK/$base.clang.o" |
      awk '/^[ ]*[0-9a-f]+:/{sub(/^ *[0-9a-f]+: */,""); print}')"
    if [[ "$gas_dis" == "$clang_dis" && "$gas_txt" == "$clang_txt" &&
          "$gas_ops" == "$clang_ops" ]]; then
      ok "$base.S disassembly and bytes match clang"
    else
      diff <(printf '%s\n' "$gas_dis") <(printf '%s\n' "$clang_dis") |
        head -6
      bad "$base.S disassembly differs"
    fi
  else
    bad "$base.S gas failed: $(head -1 "$WORK/$base.err")"
  fi
done

echo "== objdump rendering =="
"$AS" -o "$WORK/render.o" "$ROOT/tests/corpus/scalar-ext.S"
normalize() {
  sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]+/ /g' |
    tr 'A-Z' 'a-z'
}
ours="$("$TOOLS/linx64-unknown-linux-gnu-objdump" -d --no-show-raw-insn \
  "$WORK/render.o" | awk '/^ *[0-9a-f]+:/{sub(/^ *[0-9a-f]+: */,""); print}' |
  normalize)"
theirs="$("$LLVM_BIN/llvm-objdump" -d --no-show-raw-insn "$WORK/render.o" |
  awk '/^ *[0-9a-f]+:/{sub(/^ *[0-9a-f]+: */,""); print}' | normalize)"
[[ "$ours" == "$theirs" ]] &&
  ok "objdump renders every operand like LLVM" ||
  bad "objdump operand rendering differs"

echo "== end-to-end =="
cat >"$WORK/hello.s" <<'EOF'
.text
.globl _start
_start:
C.BSTART.STD
addi zero, 42, ->a0
addi zero, 93, ->a7
acrc 1
c.bstop
EOF
"$AS" -o "$WORK/hello.o" "$WORK/hello.s"
"$LD" -static -e _start "$WORK/hello.o" -o "$WORK/hello.elf"
set +e
"$QEMU_USER" "$WORK/hello.elf"
rc=$?
set -e
[[ "$rc" == 42 ]] && ok "GNU as + GNU ld + qemu exit=42" \
  || bad "GNU chain exit=$rc (want 42)"

echo "== cross-linker =="
"$LLVM_BIN/ld.lld" -static -e _start "$WORK/hello.o" -o "$WORK/hello_lld.elf"
set +e
"$QEMU_USER" "$WORK/hello_lld.elf"
rc=$?
set -e
[[ "$rc" == 42 ]] && ok "GNU as + lld + qemu exit=42" \
  || bad "GNU as + lld exit=$rc (want 42)"

"$LLVM_BIN/clang" --target=linx64-unknown-linux-gnu -c "$WORK/hello.s" \
  -o "$WORK/hello_clang.o"
"$LD" -static -e _start "$WORK/hello_clang.o" -o "$WORK/hello_gnuld.elf"
set +e
"$QEMU_USER" "$WORK/hello_gnuld.elf"
rc=$?
set -e
[[ "$rc" == 42 ]] && ok "clang + GNU ld + qemu exit=42" \
  || bad "clang + GNU ld exit=$rc (want 42)"

echo "== address pairs (%tpcrel_hi/lo) =="
cat >"$WORK/pair.s" <<'EOF'
.text
.globl _start
_start:
C.BSTART.STD
1: addtpc %tpcrel_hi(ptr), -> t
   addi t#1, %tpcrel_lo(1b), -> t
   ldi [t#1, 0], -> a0
   addi zero, 93, ->a7
   acrc 1
   c.bstop
.p2align 2
ptr: .quad 7
EOF
"$AS" -o "$WORK/pair.o" "$WORK/pair.s"
"$LD" -static -e _start "$WORK/pair.o" -o "$WORK/pair.elf"
set +e
"$QEMU_USER" "$WORK/pair.elf"
rc=$?
set -e
[[ "$rc" == 7 ]] && ok "tpcrel address pair loads .data (exit=7)" \
  || bad "tpcrel address pair exit=$rc (want 7)"

echo "== pseudo-instructions =="
cat >"$WORK/pseudo.s" <<'EOF'
.text
.globl _start
_start:
C.BSTART.STD
li a0, 11
li a1, 0x1000
li a2, -8
mv a3, a0
nop
la a4, cell
ldi [a4, 0], ->a4
add a0, a1, ->a0
add a0, a4, ->a0
addi zero, 93, ->a7
acrc 1
c.bstop
.p2align 2
cell: .quad 5
EOF
if "$AS" -o "$WORK/pseudo.o" "$WORK/pseudo.s" 2>"$WORK/pseudo.err"; then
  "$LD" -static -e _start "$WORK/pseudo.o" -o "$WORK/pseudo.elf"
  set +e
  "$QEMU_USER" "$WORK/pseudo.elf"
  rc=$?
  set -e
  # 11 + 0x1000 + 5 == 0x1010 -> low byte 0x10
  [[ "$rc" == 16 ]] && ok "li/mv/nop/la expand and run (exit=16)" \
    || bad "pseudo-instruction program exit=$rc (want 16)"
else
  bad "pseudo.s failed: $(head -1 "$WORK/pseudo.err")"
fi

echo "== inline comments =="
# gas keeps `#` as a queue-register character, so only the line-start form is
# a hash comment; `//` works mid-line and is what GCC's ASM_COMMENT_START
# emits.  Both must round-trip to the same bytes as LLVM MC.
cat >"$WORK/comment.s" <<'EOF'
	.text
# line-start hash comment
	.globl _start
_start:
	C.BSTART.STD	// trailing slash comment
	addi zero, 42, ->a0	// spaced
	addi a0, 0, ->a0//glued
	addi zero, 93, ->a7
	acrc 1
	c.bstop
EOF
if "$AS" -o "$WORK/comment.gas.o" "$WORK/comment.s" 2>"$WORK/comment.err" &&
   "$LLVM_BIN/clang" --target=linx64-unknown-linux-gnu -c "$WORK/comment.s" \
     -o "$WORK/comment.clang.o" 2>>"$WORK/comment.err"; then
  if [[ "$(text_hex "$WORK/comment.gas.o")" == "$(text_hex "$WORK/comment.clang.o")" ]]; then
    ok "line-start # and mid-line // comments assemble like clang"
  else
    bad "comment handling changes the encoding"
  fi
  "$LD" -static -e _start "$WORK/comment.gas.o" -o "$WORK/comment.elf"
  set +e
  "$QEMU_USER" "$WORK/comment.elf"
  rc=$?
  set -e
  [[ "$rc" == 42 ]] && ok "comment corpus links and runs (exit=42)" \
    || bad "comment corpus exit=$rc (want 42)"
else
  bad "comment corpus failed: $(head -1 "$WORK/comment.err")"
fi

echo "== fused call (HL.BSTART.CALL) =="
# Catalog form `HL.BSTART CALL`: call target in simm25, return target in the
# instruction's own uimm5 (relocated as CSETRET5 at byte 4).  The 32-bit
# BSTART.CALL/ICALL forms sit in the same test.  clang/LLD accept this syntax;
# the kernel (head.S:312, block-def.h) already uses it.
cat >"$WORK/fused.s" <<'EOF'
	.text
	.globl _start
_start:
	HL.BSTART.CALL sub, 1f, ->ra
1:	C.BSTART.STD
	addi zero, 93, ->a7
	acrc 1
	c.bstop
sub:	C.BSTART.STD
	addi zero, 42, ->a0
	C.BSTART.STD RET
	setc.tgt ra
	c.bstop
	.text
	.globl small
small:
	BSTART.CALL small_sub, 2f, ->ra
2:	BSTART.ICALL 3f, ->ra
3:	C.BSTART.STD RET
	setc.tgt ra
	c.bstop
small_sub:
	C.BSTART.STD RET
	setc.tgt ra
	c.bstop
EOF
if "$AS" -o "$WORK/fused.gas.o" "$WORK/fused.s" 2>"$WORK/fused.err" &&
   "$LLVM_BIN/clang" --target=linx64-unknown-linux-gnu -c "$WORK/fused.s" \
     -o "$WORK/fused.clang.o" 2>>"$WORK/fused.err"; then
  gas_dis="$("$LLVM_BIN/llvm-objdump" -dr --no-show-raw-insn "$WORK/fused.gas.o" |
    tail -n +4)"
  clang_dis="$("$LLVM_BIN/llvm-objdump" -dr --no-show-raw-insn "$WORK/fused.clang.o" |
    tail -n +4)"
  if [[ "$(text_hex "$WORK/fused.gas.o")" == "$(text_hex "$WORK/fused.clang.o")" &&
        "$gas_dis" == "$clang_dis" ]]; then
    ok "HL.BSTART.CALL / BSTART.CALL / ICALL match clang"
  else
    diff <(printf '%s\n' "$gas_dis") <(printf '%s\n' "$clang_dis") | head -6
    bad "fused call encoding or rendering differs"
  fi
  "$LD" -static -e _start "$WORK/fused.gas.o" -o "$WORK/fused.elf"
  set +e
  "$QEMU_USER" "$WORK/fused.elf"
  rc=$?
  set -e
  # main returns 93(sys_exit) after the fused call into sub returns 42.
  [[ "$rc" == 42 ]] && ok "fused CALL returns through ra (exit=42)" \
    || bad "fused CALL exit=$rc (want 42)"
else
  bad "fused call corpus failed: $(head -2 "$WORK/fused.err" | tr '\n' ' ')"
fi

echo "== note identity =="
note="$("$LLVM_BIN/llvm-readelf" -p .note.pto.isa "$WORK/hello.o" 2>/dev/null |
  tr -d ' \n' | grep -c 'pto-isa-0.58.6-mode-function-v1' || true)"
[[ "$note" -ge 1 ]] && ok "gas emits .note.pto.isa 0.58.6" \
  || bad "gas note missing or wrong version"

echo "== data pointer relocations =="
cat >"$WORK/ptr.s" <<'EOF'
.text
tgt: c.bstop
	.quad tgt
	.data
	.globl p
p:	.quad tgt
EOF
"$AS" -o "$WORK/ptr.o" "$WORK/ptr.s"
nrel="$("$LLVM_BIN/llvm-readelf" -r "$WORK/ptr.o" | grep -c R_LINX_64 || true)"
[[ "$nrel" == 2 ]] && ok "same-section .quad emits R_LINX_64 (2 relocs)" \
  || bad "same-section .quad emitted $nrel relocations (want 2)"

echo "== shared object =="
cat >"$WORK/dso.s" <<'EOF'
	.text
	.globl caller
caller:
	FENTRY [ra ~ ra], sp!, 8
	HL.BSTART.STD CALL, extfn@plt, ra=.Lret
.Lret:
	C.BSTART.STD
	FRET.STK [ra ~ ra], sp!, 8
	.size caller, .-caller
	.data
	.globl dp
	.size dp, 8
dp:	.quad extfn
EOF
if "$AS" -o "$WORK/dso.o" "$WORK/dso.s" &&
   "$LD" -shared -soname libdso.so -o "$WORK/libdso.so" "$WORK/dso.o"; then
  et="$("$LLVM_BIN/llvm-readelf" -h "$WORK/libdso.so" | awk '/Type:/{print $2}')"
  jmprel="$("$LLVM_BIN/llvm-readelf" -r "$WORK/libdso.so" |
    grep -c 'R_LINX_JUMP_SLOT.*extfn' || true)"
  # Normalise "[ 6]" to one token: "[6] name type addr off size" -> $6.
  gotplt="$("$LLVM_BIN/llvm-readelf" -S "$WORK/libdso.so" |
    sed -E 's/^ *\[ *([0-9]+)\] */[\1] /' |
    awk '/\.got\.plt/{print $6}')"
  relsz="$("$LLVM_BIN/llvm-readelf" -S "$WORK/libdso.so" |
    sed -E 's/^ *\[ *([0-9]+)\] */[\1] /' |
    awk '/\.rela\.plt/{print $6}')"
  if [[ "$et" == DYN && "$jmprel" == 1 && "$relsz" == 000018 &&
        "$gotplt" == 000008 ]]; then
    ok "ld -shared builds .plt/.got.plt/.rela.plt (JUMP_SLOT)"
  else
    printf '    type=%s jmprel=%s relsz=%s gotplt=%s\n' \
      "$et" "$jmprel" "$relsz" "$gotplt"
    bad "ld -shared dynamic sections differ"
  fi
else
  bad "ld -shared failed"
fi

echo "== GOT based PIC =="
cat >"$WORK/pic.s" <<'EOF'
	.text
	.globl getp
getp:
	FENTRY [ra ~ ra], sp!, 8
	C.BSTART.STD
	addtpc gp@got, ->x0
	addi x0, gp@got, ->x0
	ldi [x0, 0], ->x0
	ldi [x0, 0], ->a0
	FRET.STK [ra ~ ra], sp!, 8
	.data
	.globl gp
	.size gp, 8
gp:	.quad 9
EOF
if "$AS" -o "$WORK/pic.o" "$WORK/pic.s" &&
   "$LD" -shared -o "$WORK/libpic.so" "$WORK/pic.o"; then
  gotrel="$("$LLVM_BIN/llvm-readelf" -r "$WORK/libpic.so" |
    grep -c 'R_LINX_GLOB_DAT.*gp' || true)"
  [[ "$gotrel" == 1 ]] && ok "@got pair yields GLOB_DAT + GOT slot" \
    || bad "@got pair has $gotrel GLOB_DAT relocs (want 1)"
else
  bad "@got pair assembly/link failed"
fi

echo "== PC-relative data access =="
cat >"$WORK/pcr.s" <<'EOF'
	.text
	.globl _start
_start:
	FENTRY [ra ~ ra], sp!, 8
	C.BSTART.STD
	lw.pcr	[cell], ->a0
	addi zero, 93, ->a7
	acrc 1
	c.bstop
	.data
	.align 2
cell:	.word 42
EOF
if "$AS" -o "$WORK/pcr.o" "$WORK/pcr.s" &&
   "$LD" -static -e _start "$WORK/pcr.o" -o "$WORK/pcr.elf"; then
  dis="$("$LLVM_BIN/llvm-objdump" -d "$WORK/pcr.elf" 2>/dev/null |
        grep -c 'hl.lw.pcr' || true)"
  set +e
  "$QEMU_USER" "$WORK/pcr.elf"
  rc=$?
  set -e
  [[ "$dis" == 1 && "$rc" == 42 ]] &&
    ok "lw.pcr promotes to hl.lw.pcr and loads .data (exit=42)" ||
    bad "lw.pcr test: dis=$dis exit=$rc (want 1/42)"
else
  bad "lw.pcr assembly/link failed"
fi

echo "== atomics =="
cat >"$WORK/amo.s" <<'EOF'
	.text
	.globl _start
_start:
	FENTRY [ra ~ ra], sp!, 8
	C.BSTART.STD
	addtpc	val, ->x0
	addi	x0, val, ->x0
	c.movi	7, ->a1
	swapw	[x0], a1, ->a0
	addi zero, 93, ->a7
	acrc 1
	c.bstop
	.data
	.align 3
val:	.word 5
EOF
if "$AS" -o "$WORK/amo.o" "$WORK/amo.s" &&
   "$LD" -static -e _start "$WORK/amo.o" -o "$WORK/amo.elf"; then
  # The address pair against .data is expected; the atomic itself has none.
  rels="$("$LLVM_BIN/llvm-readelf" -r "$WORK/amo.o" |
    grep -c 'R_LINX_\(GLOB_DAT\|JUMP_SLOT\|64\)' || true)"
  set +e
  "$QEMU_USER" "$WORK/amo.elf"
  rc=$?
  set -e
  # SWAPW publishes the prior value, so the program exits with 5.
  [[ "$rels" == 0 && "$rc" -eq 5 ]] &&
    ok "swapw atomically exchanges and returns the old value (exit=5)" ||
    bad "swapw: exit=$rc (want 5)"
else
  bad "swapw assembly/link failed"
fi

echo "== PIE =="
cat >"$WORK/apie.s" <<'EOF'
.text
.globl _start
_start:
	FENTRY [ra ~ ra], sp!, 8
	C.BSTART.STD
	addtpc cell, ->x0
	addi x0, cell, ->x0
	ldi [x0, 0], ->x0
	ldi [x0, 0], ->a0
	addi zero, 93, ->a7
	acrc 1
	c.bstop
	.balign 8
cell:	.quad value
value:	.quad 42
EOF
"$AS" -o "$WORK/apie.o" "$WORK/apie.s"
if "$LD" -pie --no-dynamic-linker -e _start "$WORK/apie.o" \
     -o "$WORK/apie.elf"; then
  et="$("$LLVM_BIN/llvm-readelf" -h "$WORK/apie.elf" | awk '/Type:/{print $2}')"
  nrel="$("$LLVM_BIN/llvm-readelf" -r "$WORK/apie.elf" |
    grep -c R_LINX_RELATIVE || true)"
  if [[ "$et" == DYN && "$nrel" == 1 ]]; then
    ok "ld -pie emits R_LINX_RELATIVE for data pointers"
  else
    bad "ld -pie type=$et relative relocs=$nrel (want DYN/1)"
  fi
else
  bad "ld -pie failed"
fi

echo
echo "== block header keyword aliases =="
# LLVM accepts bare block mnemonics with `.std` keywords (`C.BSTART IND`,
# `BSTART RET`, ...); glibc's dl-machine.h relies on this spelling.
printf '\tC.BSTART\tIND\n\tC.BSTOP\n' >"$WORK/ind-bare.s"
printf '\tC.BSTART.STD\tIND\n\tC.BSTOP\n' >"$WORK/ind-std.s"
printf '\tBSTART\tIND\n\tC.BSTOP\n' >"$WORK/bind-bare.s"
printf '\tBSTART.STD\tIND\n\tC.BSTOP\n' >"$WORK/bind-std.s"
if "$AS" -o "$WORK/ind-bare.o" "$WORK/ind-bare.s" &&
   "$AS" -o "$WORK/ind-std.o" "$WORK/ind-std.s" &&
   "$AS" -o "$WORK/bind-bare.o" "$WORK/bind-bare.s" &&
   "$AS" -o "$WORK/bind-std.o" "$WORK/bind-std.s" &&
   cmp -s "$WORK/ind-bare.o" "$WORK/ind-std.o" &&
   cmp -s "$WORK/bind-bare.o" "$WORK/bind-std.o"; then
  ok "C.BSTART/BSTART IND alias .STD IND"
else
  bad "IND header aliases differ"
fi

printf 'RESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ -z "${KEEP_WORK:-}" ]] && rm -rf "$WORK"
((FAIL == 0))
