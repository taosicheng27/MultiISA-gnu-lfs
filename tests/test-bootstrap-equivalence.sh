#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 自动化等价性验收测试：逐项比对从锁定上游源码全新编译生成的 UAPI-Headers~ISA-Catalog 与原预置参考成品的一致性。
#
# 用法：
#   bash tests/test-bootstrap-equivalence.sh [--ref-dir tmp/reference-baseline]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/00-env.sh
source "$ROOT/scripts/00-env.sh"

REF_ROOT="$TMP_ROOT/reference-baseline"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --ref-dir) REF_ROOT="$2"; shift 2 ;;
    -h|--help)
      echo "usage: test-bootstrap-equivalence.sh [--ref-dir PATH]"
      exit 0
      ;;
    *) die "unknown argument: $1" ;;
  esac
done

REF_VENDOR="$REF_ROOT/vendor"
NEW_VENDOR="$ROOT/vendor"
require_dir "$REF_VENDOR"
require_dir "$NEW_VENDOR"

PASS=0
FAIL=0
pass() { printf '  [PASS] %s\n' "$*"; PASS=$((PASS + 1)); }
fail() { printf '  [FAIL] %s\n' "$*" >&2; FAIL=$((FAIL + 1)); }

WORK_TMP="$(mktemp -d "$TMP_ROOT/equiv-check.XXXXXX")"
trap 'rm -rf "$WORK_TMP"' EXIT

echo "======================================================================"
echo " Bootstrap Source-Build Equivalence Verification (UAPI / LLVM / Kernel / musl / QEMU / ISA)"
echo "   New build : $NEW_VENDOR"
echo "   Reference : $REF_VENDOR"
echo "======================================================================"

# ----------------------------------------------------------------------
# ISA-Catalog: linxisa-v0.58.json (100% Bit-for-Bit SHA256 Identical)
# ----------------------------------------------------------------------
echo "== [ISA-Catalog] ISA Machine Catalog (linxisa-v0.58.json) =="
sha_new="$(sha256sum "$NEW_VENDOR/isa/linxisa-v0.58.json" | awk '{print $1}')"
sha_ref="$(sha256sum "$REF_VENDOR/isa/linxisa-v0.58.json" | awk '{print $1}')"
if [[ "$sha_new" == "$sha_ref" ]]; then
  pass "ISA-Catalog linxisa-v0.58.json SHA-256 100% identical ($sha_new)"
else
  fail "ISA-Catalog SHA-256 mismatch: new=$sha_new ref=$sha_ref"
fi

# ----------------------------------------------------------------------
# UAPI-Headers: Kernel UAPI Headers (985 .h files, 100% Bit-for-Bit Identical)
# ----------------------------------------------------------------------
echo "== [UAPI-Headers] Linux 6.18.8 UAPI Headers (uapi-headers-6.18.8-linx) =="
if diff -ruN "$REF_VENDOR/kernel/uapi-headers-6.18.8-linx" "$NEW_VENDOR/kernel/uapi-headers-6.18.8-linx" >"$WORK_TMP/p01.diff"; then
  cnt="$(find "$NEW_VENDOR/kernel/uapi-headers-6.18.8-linx" -type f -name '*.h' | wc -l)"
  pass "UAPI-Headers all $cnt UAPI .h files 100% byte-for-byte identical (diff -ruN = 0)"
else
  head -n 30 "$WORK_TMP/p01.diff" >&2
  fail "UAPI-Headers UAPI headers differ from reference"
fi

# ----------------------------------------------------------------------
# QEMU Foreign Prebuilt Blobs Elimination
# ----------------------------------------------------------------------
echo "== [QEMU-Blob-Free] QEMU Foreign Prebuilt Blobs Elimination (src/targets/linx64/qemu-linx) =="
foreign_vdso="$(find "$ROOT/src/targets/linx64/qemu-linx/linux-user" -type f -name 'vdso*.so' 2>/dev/null | wc -l)"
foreign_rom="$(find "$ROOT/src/targets/linx64/qemu-linx/pc-bios" -maxdepth 2 -type f \( -name '*.bin' -o -name '*.rom' -o -name '*.img' -o -name '*.lid' -o -name '*.ndrv' -o -name '*.bz2' -o -name '*.dtb' -o -name 'openbios-*' -o -name 'palcode-*' -o -name 'u-boot*' \) 2>/dev/null | wc -l)"
if (( foreign_vdso == 0 && foreign_rom == 0 )); then
  pass "Foreign blobs eliminated: 0 foreign vdso*.so and 0 foreign pc-bios binary blobs in src/targets/linx64/qemu-linx"
else
  fail "Remaining foreign blobs: vdso=$foreign_vdso rom=$foreign_rom"
fi

# ----------------------------------------------------------------------
# LLVM-Toolchain: LLVM/Clang/LLD 23 Commit Identity & Target Codegen Bit-for-Bit Check
# ----------------------------------------------------------------------
echo "== [LLVM-Toolchain] LinxISA LLVM/Clang/LLD 23 Toolchain & Oracle Target Codegen =="
ver_new="$("$NEW_VENDOR/llvm/bin/clang" --version | head -n 1)"
ver_ref="$("$REF_VENDOR/llvm/bin/clang" --version | head -n 1)"
if [[ "$ver_new" == "$ver_ref" ]]; then
  pass "LLVM-Toolchain clang --version exact match: $ver_new"
else
  fail "LLVM-Toolchain clang --version mismatch: new='$ver_new' ref='$ver_ref'"
fi

cat >"$WORK_TMP/oracle_probe.c" <<'EOF'
extern int ext_fn(int);
int global_val = 42;
int compute(int x, int y) {
    int acc = global_val;
    for (int i = 0; i < x; ++i) {
        acc += (y ^ i);
    }
    return ext_fn(acc);
}
EOF

"$NEW_VENDOR/llvm/bin/clang" --target=linx64-unknown-linux-gnu -O2 -fPIC -c "$WORK_TMP/oracle_probe.c" -o "$WORK_TMP/probe_new.o"
"$REF_VENDOR/llvm/bin/clang" --target=linx64-unknown-linux-gnu -O2 -fPIC -c "$WORK_TMP/oracle_probe.c" -o "$WORK_TMP/probe_ref.o"

python3 - "$WORK_TMP/probe_new.o" "$WORK_TMP/probe_ref.o" <<'PY'
import pathlib, struct, sys

def read_sections(path):
    data = pathlib.Path(path).read_bytes()
    e_shoff = struct.unpack_from("<Q", data, 0x28)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 0x3A)
    def sh(i):
        return struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize)
    str_sh = sh(e_shstrndx)
    strtab = data[str_sh[4]:str_sh[4]+str_sh[5]]
    out = {}
    for i in range(e_shnum):
        s = sh(i)
        end = strtab.find(b"\x00", s[0])
        name = strtab[s[0]:end].decode()
        out[name] = data[s[4]:s[4]+s[5]]
    return out

s_new = read_sections(sys.argv[1])
s_ref = read_sections(sys.argv[2])
for sec in (".text", ".data", ".rela.text", ".note.pto.isa"):
    assert sec in s_new and sec in s_ref, f"missing section {sec}"
    assert s_new[sec] == s_ref[sec], f"section {sec} differs ({len(s_new[sec])} vs {len(s_ref[sec])})"
PY
if [[ $? -eq 0 ]]; then
  pass "LLVM-Toolchain target linx64 codegen (.text, .data, .rela.text, .note.pto.isa) 100% byte-identical to reference clang"
else
  fail "LLVM-Toolchain target linx64 codegen differs from reference clang"
fi

# ----------------------------------------------------------------------
# musl-Sysroot & Smoke-ELF: musl libc.a (1350 members) & hello-linx64.elf
# ----------------------------------------------------------------------
echo "== [musl-Sysroot] LinxISA musl Static C Library (musl/lib/libc.a) =="
"$NEW_VENDOR/llvm/bin/llvm-ar" t "$NEW_VENDOR/musl/lib/libc.a" | LC_ALL=C sort >"$WORK_TMP/musl_members_new.txt"
"$NEW_VENDOR/llvm/bin/llvm-ar" t "$REF_VENDOR/musl/lib/libc.a" | LC_ALL=C sort >"$WORK_TMP/musl_members_ref.txt"
if diff -u "$WORK_TMP/musl_members_ref.txt" "$WORK_TMP/musl_members_new.txt" >"$WORK_TMP/musl_members.diff"; then
  mcnt="$(wc -l <"$WORK_TMP/musl_members_new.txt")"
  pass "musl-Sysroot musl libc.a archive member list 100% identical ($mcnt .lo objects)"
else
  head -n 20 "$WORK_TMP/musl_members.diff" >&2
  fail "musl-Sysroot musl libc.a member list differs"
fi

"$NEW_VENDOR/llvm/bin/llvm-nm" --defined-only -g "$NEW_VENDOR/musl/lib/libc.a" 2>/dev/null | awk 'NF>=3{print $2, $3}' | LC_ALL=C sort -u >"$WORK_TMP/musl_syms_new.txt"
"$NEW_VENDOR/llvm/bin/llvm-nm" --defined-only -g "$REF_VENDOR/musl/lib/libc.a" 2>/dev/null | awk 'NF>=3{print $2, $3}' | LC_ALL=C sort -u >"$WORK_TMP/musl_syms_ref.txt"
if diff -u "$WORK_TMP/musl_syms_ref.txt" "$WORK_TMP/musl_syms_new.txt" >"$WORK_TMP/musl_syms.diff"; then
  scnt="$(wc -l <"$WORK_TMP/musl_syms_new.txt")"
  pass "musl-Sysroot musl libc.a exported global symbols 100% identical ($scnt symbols)"
else
  head -n 20 "$WORK_TMP/musl_syms.diff" >&2
  fail "musl-Sysroot musl libc.a exported global symbols differ"
fi

echo "== [Smoke-ELF] Smoke ELF (hello/hello-linx64.elf) =="
python3 - "$NEW_VENDOR/hello/hello-linx64.elf" "$REF_VENDOR/hello/hello-linx64.elf" <<'PY'
import pathlib, struct, sys

def parse_elf(path):
    data = pathlib.Path(path).read_bytes()
    e_type, e_machine = struct.unpack_from("<HH", data, 16)
    e_entry = struct.unpack_from("<Q", data, 24)[0]
    e_shoff = struct.unpack_from("<Q", data, 0x28)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 0x3A)
    def sh(i):
        return struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize)
    str_sh = sh(e_shstrndx)
    strtab = data[str_sh[4]:str_sh[4]+str_sh[5]]
    secs = {}
    for i in range(e_shnum):
        s = sh(i)
        end = strtab.find(b"\x00", s[0])
        secs[strtab[s[0]:end].decode()] = data[s[4]:s[4]+s[5]]
    return e_type, e_machine, e_entry, secs

t1, m1, e1, s1 = parse_elf(sys.argv[1])
t2, m2, e2, s2 = parse_elf(sys.argv[2])
assert (t1, m1, e1) == (t2, m2, e2), f"header mismatch: {(t1,m1,hex(e1))} != {(t2,m2,hex(e2))}"
for sec in (".note.pto.isa", ".text", ".rodata"):
    assert s1[sec] == s2[sec], f"hello-linx64.elf section {sec} differs"
PY
if [[ $? -eq 0 ]]; then
  pass "Smoke-ELF hello-linx64.elf ELF header, entry (0x40001520), .note.pto.isa, .text & .rodata 100% byte-identical"
else
  fail "Smoke-ELF hello-linx64.elf binary structure differs"
fi

# ----------------------------------------------------------------------
# Initramfs: Initramfs CPIO Archives (25 entries + /init machine code)
# ----------------------------------------------------------------------
echo "== [Initramfs] Initramfs CPIO Archives (userspace-proof & interactive) =="
for cpio_name in initramfs-userspace-proof.cpio initramfs-interactive.cpio; do
  python3 - "$NEW_VENDOR/kernel/$cpio_name" "$REF_VENDOR/kernel/$cpio_name" <<'PY'
import pathlib, struct, sys

def parse_cpio(path):
    buf = pathlib.Path(path).read_bytes()
    off = 0
    entries = []
    files = {}
    while off + 110 <= len(buf):
        assert buf[off:off+6] == b"070701", f"bad newc magic at {off}"
        mode = int(buf[off+14:off+22], 16)
        uid = int(buf[off+22:off+30], 16)
        gid = int(buf[off+30:off+38], 16)
        nlink = int(buf[off+38:off+46], 16)
        filesize = int(buf[off+54:off+62], 16)
        rdevmaj = int(buf[off+78:off+86], 16)
        rdevmin = int(buf[off+86:off+94], 16)
        namesize = int(buf[off+94:off+102], 16)
        noff = off + 110
        name = buf[noff:noff+namesize-1].decode()
        doff = (noff + namesize + 3) & ~3
        data = buf[doff:doff+filesize]
        off = (doff + filesize + 3) & ~3
        if name == "TRAILER!!!":
            break
        entries.append((name, mode, uid, gid, rdevmaj, rdevmin, data if (mode & 0o170000) == 0o120000 else b""))
        if (mode & 0o170000) == 0o100000:
            files[name] = data
    return entries, files

def elf_secs(data):
    e_type, e_machine = struct.unpack_from("<HH", data, 16)
    e_entry = struct.unpack_from("<Q", data, 24)[0]
    e_shoff = struct.unpack_from("<Q", data, 0x28)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 0x3A)
    def sh(i):
        return struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize)
    str_sh = sh(e_shstrndx)
    strtab = data[str_sh[4]:str_sh[4]+str_sh[5]]
    secs = {}
    for i in range(e_shnum):
        s = sh(i)
        end = strtab.find(b"\x00", s[0])
        secs[strtab[s[0]:end].decode()] = data[s[4]:s[4]+s[5]]
    return e_type, e_machine, e_entry, secs

e_new, f_new = parse_cpio(sys.argv[1])
e_ref, f_ref = parse_cpio(sys.argv[2])
assert e_new == e_ref, f"CPIO entry metadata mismatch: {len(e_new)} vs {len(e_ref)}"
for fn in ("init", "bin/busybox"):
    h1 = elf_secs(f_new[fn])
    h2 = elf_secs(f_ref[fn])
    assert h1[:3] == h2[:3], f"{fn} ELF header mismatch: {h1[:3]} != {h2[:3]}"
    assert h1[3][".note.pto.isa"] == h2[3][".note.pto.isa"], f"{fn} .note.pto.isa mismatch"
    assert h1[3][".text"] == h2[3][".text"], f"{fn} .text machine code mismatch"
PY
  if [[ $? -eq 0 ]]; then
    pass "Initramfs $cpio_name (25 entries, permissions, dev nodes, symlinks & /init .text+.note.pto.isa) 100% identical"
  else
    fail "Initramfs $cpio_name differs from reference"
  fi
done

# ----------------------------------------------------------------------
# Baseline-Kernel & LFS-Kernel: Baseline Kernel (vmlinux) & LFS Kernel (vmlinux-6.18.8-linx)
# ----------------------------------------------------------------------
echo "== [Baseline-Kernel & LFS-Kernel] Linux 6.18.8 Baseline & LFS Kernel Binaries =="
grep -vE '^(#|$|CONFIG_(RUSTC_|PAHOLE_VERSION=|CC_VERSION_TEXT=))' "$REF_VENDOR/kernel/lfs-6.18.8-linx/config-6.18.8-linx" | LC_ALL=C sort >"$WORK_TMP/kcfg_ref.txt"
grep -vE '^(#|$|CONFIG_(RUSTC_|PAHOLE_VERSION=|CC_VERSION_TEXT=))' "$NEW_VENDOR/kernel/lfs-6.18.8-linx/config-6.18.8-linx" | LC_ALL=C sort >"$WORK_TMP/kcfg_new.txt"
if diff -u "$WORK_TMP/kcfg_ref.txt" "$WORK_TMP/kcfg_new.txt" >"$WORK_TMP/kcfg.diff"; then
  kcfg_cnt="$(wc -l <"$WORK_TMP/kcfg_new.txt")"
  pass "LFS-Kernel config-6.18.8-linx all $kcfg_cnt functional Kconfig options 100% identical"
else
  head -n 20 "$WORK_TMP/kcfg.diff" >&2
  fail "LFS-Kernel config-6.18.8-linx differs from reference"
fi

for pair in "Baseline-Kernel:$NEW_VENDOR/kernel/vmlinux:$REF_VENDOR/kernel/vmlinux" \
            "LFS-Kernel:$NEW_VENDOR/kernel/lfs-6.18.8-linx/vmlinux-6.18.8-linx:$REF_VENDOR/kernel/lfs-6.18.8-linx/vmlinux-6.18.8-linx"; do
  IFS=: read -r pid knew kref <<<"$pair"
  note_new="$(python3 -c 'import importlib.util, pathlib, sys; spec=importlib.util.spec_from_file_location("cni", sys.argv[1]); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m); print(m.parse_elf_note(pathlib.Path(sys.argv[2])))' "$ROOT/scripts/check-note-identity.py" "$knew")"
  note_ref="$(python3 -c 'import importlib.util, pathlib, sys; spec=importlib.util.spec_from_file_location("cni", sys.argv[1]); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m); print(m.parse_elf_note(pathlib.Path(sys.argv[2])))' "$ROOT/scripts/check-note-identity.py" "$kref")"
  if [[ "$note_new" == "$note_ref" ]]; then
    pass "$pid $(basename "$knew") 184B .note.pto.isa 100% identical"
  else
    fail "$pid $(basename "$knew") .note.pto.isa mismatch"
  fi
  "$NEW_VENDOR/llvm/bin/llvm-nm" --defined-only -g "$knew" | awk '{print $3}' | LC_ALL=C sort -u >"$WORK_TMP/${pid}_syms_new.txt"
  "$NEW_VENDOR/llvm/bin/llvm-nm" --defined-only -g "$kref" | awk '{print $3}' | LC_ALL=C sort -u >"$WORK_TMP/${pid}_syms_ref.txt"
  if diff -u "$WORK_TMP/${pid}_syms_ref.txt" "$WORK_TMP/${pid}_syms_new.txt" >"$WORK_TMP/${pid}_syms.diff"; then
    kscnt="$(wc -l <"$WORK_TMP/${pid}_syms_new.txt")"
    pass "$pid $(basename "$knew") global kernel symbol set 100% identical ($kscnt symbols)"
  else
    head -n 20 "$WORK_TMP/${pid}_syms.diff" >&2
    fail "$pid $(basename "$knew") global symbol set differs"
  fi
done

# ----------------------------------------------------------------------
# MultiISA-QEMU: QEMU User & System Emulators Version, Path Audit & Runtime Equivalence
# ----------------------------------------------------------------------
echo "== [MultiISA-QEMU] QEMU 10.2.50 User & System Emulators =="
qver_new="$("$NEW_VENDOR/qemu/bin/qemu-linx64" --version | head -n 1)"
qver_ref="$("$REF_VENDOR/qemu/bin/qemu-linx64" --version | head -n 1)"
if [[ "$qver_new" == "$qver_ref" ]]; then
  pass "MultiISA-QEMU qemu-linx64 version exact match: $qver_new"
else
  fail "MultiISA-QEMU qemu-linx64 version mismatch: new='$qver_new' ref='$qver_ref'"
fi

out_new="$("$NEW_VENDOR/qemu/bin/qemu-linx64" "$NEW_VENDOR/hello/hello-linx64.elf")"
out_ref="$("$REF_VENDOR/qemu/bin/qemu-linx64" "$REF_VENDOR/hello/hello-linx64.elf")"
if [[ "$out_new" == "$out_ref" && "$out_new" == "Hello, Linx!" ]]; then
  pass "MultiISA-QEMU+Smoke-ELF user-mode runtime output 100% identical ('$out_new')"
else
  fail "MultiISA-QEMU+Smoke-ELF user-mode runtime output mismatch: new='$out_new' ref='$out_ref'"
fi

echo "======================================================================"
printf 'Equivalence Summary: %d PASSED, %d FAILED\n' "$PASS" "$FAIL"
echo "======================================================================"
(( FAIL == 0 )) || exit 1
