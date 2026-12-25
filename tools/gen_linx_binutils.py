#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
"""gen_linx_binutils.py

从 LinxISA 机器可读目录生成 binutils 需要的 opcode 表：
  - include/opcode/linx.h   （枚举 + 结构体）
  - opcodes/linx-opc.c      （全量 773 form 的 mask/match/字段表）
  - opcodes/linx-dis.c      （表驱动反汇编）
  - opcodes/linx-asm.c      （选中子集的汇编编码数据，供 gas 使用）

设计：
  - 全量表保证 objdump 能反汇编任意 canonical form；
  - 汇编只覆盖当前子集（GCC/libc/kernel 会用到的标量/块/系统指令），
    其余 form 由逐步补齐的 `ASM_FORMS` 列表控制。
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

DEFAULT_ISA = Path(__file__).resolve().parent.parent / "vendor/isa/linxisa-v0.58.json"

# 当前 gas 需要支持的 form（按 mnemonic 精确匹配，可继续扩展）。
ASM_FORMS = {
    "ADD", "ADDI", "SUB", "SUBI", "AND", "ANDI", "OR", "ORI", "XOR", "XORI",
    "SLL", "SLLI", "SRL", "SRLI", "SRA", "SRAI",
"SLTU", "SLTI", "SLTIU",
    "MUL", "MULH", "DIV", "DIVU", "REM", "REMU",
    "LUI", "HL.LUI",
    "LDI", "SDI", "LWI", "SWI", "LHI", "SHI", "LBI", "SBI",
    "LBUI", "LHUI", "LWIU",
    "LD", "LW", "LH", "LHU", "LB", "LBU", "LWU",
    "SB", "SH", "SW", "SD",
    "SETC.EQ", "SETC.NE", "SETC.LT", "SETC.GT", "SETC.GE",
    "SETC.LTU", "SETC.GTU", "SETC.GEU",
    "SETC.EQI", "SETC.NEI", "SETC.LTI", "SETC.GEI",
    "SETC.LTUI", "SETC.GEUI",
    "SETC.TGT",
    "C.SETC.EQ", "C.SETC.NE", "C.SETC.LT", "C.SETC.LE", "C.SETC.GE",
    "C.SETC.TGT",
    "BSTART", "BSTART.CALL", "BSTART.ICALL", "BSTOP",
    "C.BSTART", "C.BSTOP",
    "FENTRY", "FRET.STK", "FRET.RA",
    "ACRC",
    "SSRGET", "SSRSET", "C.SSRGET", "HL.SSRGET",
    "CASW", "CASD", "CASH", "CASB",
    "LR.W", "LR.D", "LR.H", "LR.B",
    "SC.W", "SC.D", "SC.H", "SC.B",
    "SWAPW", "SWAPD", "SWAPH", "SWAPB",
    "CMP.EQ", "CMP.NE", "CMP.LT", "CMP.GE", "CMP.LTU", "CMP.GEU",
    "CMP.EQI", "CMP.LTI", "CMP.GEI",
    "C.MOVR", "C.MOVI", "C.ADD", "C.ADDI", "C.LDI", "C.SDI",
    "ADDW", "SUBW", "SUBIW", "CSEL", "C.SEXT.W",
    "ADDIW", "ANDIW", "ORIW", "XORIW",
    "SLLW", "SLLIW", "SRLW", "SRLIW", "SRAW", "SRAIW",
    "MULW", "DIVW", "DIVUW", "REMW", "REMUW", "MADD", "MADDW",
    "MAX", "MAXU", "MIN", "MINU", "CLZ", "CTZ", "REV",
    "C.AND", "C.OR", "C.SUB", "C.SLLI", "C.SRLI",
    "C.SEXT.B", "C.SEXT.H", "C.ZEXT.B", "C.ZEXT.H", "C.ZEXT.W",
    "C.LWI", "C.SWI",
    "CMP.GEUI", "CMP.LTUI", "CMP.NEI",
    "CMP.AND", "CMP.OR", "SETC.AND", "SETC.OR",
    "CLZ", "CTZ", "REV",
    "J", "JR",
    "LD", "ACRE", "ADDTPC", "SSRSWAP", "HL.SSRSET", "HL.ANDI",
    "HL.LD.PCR", "HL.LW.PCR", "HL.SW.PCR", "MSET", "BWI",
    "LW.PCR", "LH.PCR", "LHU.PCR", "LB.PCR", "LBU.PCR", "LD.PCR", "LWU.PCR",
    "SW.PCR", "SH.PCR", "SB.PCR", "SD.PCR",
    "HL.LH.PCR", "HL.LHU.PCR", "HL.LB.PCR", "HL.LBU.PCR", "HL.LWU.PCR",
    "HL.SH.PCR", "HL.SB.PCR", "HL.SD.PCR",
    "TLB.IALL", "FENCE.I", "FENCE.D", "BSTART.STD", "BSTART.SYS",
    "L.BSTART.STD", "L.BSTART.FP", "L.BSTART.SYS",
"FENCE",
}

# 关键字 form 的显式编码覆盖：(mask, match, length_bits)。
# 这些值来自 LLVM MC 对同一 ISA form 的实际输出。
ENCODING_OVERRIDES = {
    "C.BSTART.STD:FALL": (0xffff, 0x0800, 16),
    "C.BSTART.STD:IND":  (0xffff, 0x2800, 16),
    "C.BSTART.STD:RET":  (0xffff, 0x3800, 16),
    "BSTART.STD:FALL":   (0xffffffff, 0x00001001, 32),
    "BSTART.STD:IND":    (0xffffffff, 0x00005001, 32),
    "BSTART.STD:RET":    (0xffffffff, 0x00007001, 32),
    "BSTART.SYS:FALL":   (0xffffffff, 0x00001081, 32),
    # Compressed FP block headers share one catalog row with a BrType field;
    # FALL/IND/RET use the same 1/5/7 selector as C.BSTART.STD.
    "C.BSTART.FP:FALL":  (0xffff, 0x0880, 16),
    "C.BSTART.FP:IND":   (0xffff, 0x2880, 16),
    "C.BSTART.FP:RET":   (0xffff, 0x3880, 16),
}

# Enum-name tables shared by gas and the disassembler (aligned with the
# official LLVM LinxISA printer/parser).
DTYPE_NAMES = [
    ("FP64", 0), ("FP32", 1), ("TF32", 2), ("HF32", 3), ("FP16", 4),
    ("BF16", 5), ("HiF8", 6), ("E4M3", 7), ("E5M2", 8), ("E3M2", 9),
    ("E2M3", 10), ("E2M1X2", 11), ("E1M2X2", 12), ("E8M0", 13),
    ("HiF4X2", 14), ("S64", 16), ("S32", 17), ("S16", 18), ("S8", 19),
    ("S4X2", 20), ("U64", 24), ("U32", 25), ("U16", 26), ("U8", 27),
    ("U4X2", 28), ("DTYPE_NONE", 31),
]
LAYOUT_NAMES = [
    ("NORM", 0), ("ND2DN", 1), ("ND2ZN", 3), ("ND2NZ", 4), ("DN2ND", 6),
    ("DN2ZN", 8), ("DN2NZ", 9), ("ZN2ND", 17), ("ZN2DN", 18),
    ("ZN2NZ", 20), ("ND2M32", 21), ("ND2M16", 22), ("ND2N8", 23),
    ("M322ND", 24), ("M162ND", 25), ("N82ND", 26), ("NZ2ND", 27),
    ("NZ2DN", 28), ("NZ2ZN", 30),
]
PAD_NAMES = [("Zero", 0), ("Max", 1), ("Min", 2), ("Null", 3)]
SSR_NAMES = [
    ("TP", 0x000), ("GP", 0x001), ("TIME", 0x010), ("CYCLE", 0xc00),
    ("CSTATE", 0x020), ("LXLCID", 0x021), ("VENDOR", 0x022),
    ("VERSION", 0x023), ("LCFR", 0x024), ("LCFR_EN", 0x025),
    ("TR1", 0x800), ("TR2", 0x801), ("SYSCNT", 0x810), ("CW", 0x820),
    ("MSGBCR", 0x830), ("MSGBD1", 0x831), ("MSGBD2", 0x832),
    ("MSGBD3", 0x833), ("MSGBD4", 0x834), ("MSGBD5", 0x835),
    ("MSGBD6", 0x836), ("MSGBD7", 0x837), ("MSGBD8", 0x838),
    ("MSGBD9", 0x839), ("MSGBD10", 0x83a),
    ("EBARG0", 0xf40), ("EBARG_BPC_CUR", 0xf41), ("EBARG_BPC_TGT", 0xf42),
    ("EBARG_TPC", 0xf43), ("EBARG_LRA", 0xf44), ("EBARG_TQ0", 0xf45),
    ("EBARG_TQ1", 0xf46), ("EBARG_TQ2", 0xf47), ("EBARG_TQ3", 0xf48),
    ("EBARG_UQ0", 0xf49), ("EBARG_UQ1", 0xf4a), ("EBARG_UQ2", 0xf4b),
    ("EBARG_UQ3", 0xf4c), ("EBARG_LB", 0xf4d), ("EBARG_LC", 0xf4e),
    ("EBARG_EXTCTX_PTR", 0xf4f), ("EBARG_EXTCTX_META", 0xf50),
    ("ECSTATE", 0xf00), ("EVBASE", 0xf01), ("TRAPNO", 0xf02),
    ("TRAPARG0", 0xf03), ("ETEMP", 0xf05), ("ETEMP0", 0xf06),
    ("ECONFIG", 0xf07), ("IPENDING", 0xf08), ("TOPEI", 0xf09),
    ("EOIEI", 0xf0a), ("TTBR0", 0xf10), ("TTBR1", 0xf11),
    ("TCR", 0xf12), ("MAIR", 0xf13), ("IOTTBR", 0xf14),
    ("IOTCR", 0xf15), ("IOMAIR", 0xf16), ("TIMER_TIME", 0xf20),
    ("TIMER_TIMECMP", 0xf21), ("XBINFO", 0xf30), ("ACR_PARAM", 0xf31),
]
TILE_OPS = [
    ("TADD", 0x000, 'V'), ("TSUB", 0x001, 'V'), ("TMUL", 0x002, 'V'),
    ("TDIV", 0x003, 'S'), ("TREM", 0x004, 'S'), ("TAND", 0x006, 'V'),
    ("TOR", 0x007, 'V'), ("TXOR", 0x008, 'V'), ("TSHL", 0x009, 'V'),
    ("TSHR", 0x00a, 'V'), ("TMAX", 0x00b, 'V'), ("TMIN", 0x00c, 'V'),
    ("TCMP", 0x00d, 'V'), ("TABS", 0x00f, 'V'), ("TNOT", 0x010, 'V'),
    ("TNEG", 0x011, 'V'), ("TEXP", 0x012, 'S'), ("TLOG", 0x013, 'S'),
    ("TRECIP", 0x014, 'S'), ("TSQRT", 0x015, 'S'), ("TRSQRT", 0x016, 'S'),
    ("TRELU", 0x017, 'V'), ("TSEL", 0x01a, 'V'), ("TCVT", 0x01b, 'V'),
    ("TFMA", 0x01c, 'V'), ("TADDS", 0x020, 'V'), ("TSUBS", 0x021, 'V'),
    ("TMULS", 0x022, 'V'), ("TDIVS", 0x023, 'S'), ("TREMS", 0x024, 'S'),
    ("TANDS", 0x026, 'V'), ("TORS", 0x027, 'V'), ("TXORS", 0x028, 'V'),
    ("TSHLS", 0x029, 'V'), ("TSHRS", 0x02a, 'V'), ("TMAXS", 0x02b, 'V'),
    ("TMINS", 0x02c, 'V'), ("TCMPS", 0x02d, 'V'), ("TSELS", 0x03a, 'V'),
    ("TEXPANDS", 0x03b, 'V'), ("TROWSUM", 0x040, 'S'), ("TROWMAX", 0x041, 'S'),
    ("TROWMIN", 0x042, 'S'), ("TROWPROD", 0x043, 'S'), ("TROWEXPAND", 0x044, 'S'),
    ("TROWEXPANDADD", 0x045, 'S'), ("TROWEXPANDSUB", 0x046, 'S'), ("TROWEXPANDMUL", 0x047, 'S'),
    ("TROWEXPANDDIV", 0x048, 'S'), ("TROWEXPANDMAX", 0x049, 'S'), ("TROWEXPANDMIN", 0x04a, 'S'),
    ("TROWEXPANDEXPDIF", 0x04b, 'S'), ("TROWARGMAX", 0x04c, 'S'), ("TROWARGMIN", 0x04d, 'S'),
    ("TCOLSUM", 0x050, 'S'), ("TCOLMAX", 0x051, 'S'), ("TCOLMIN", 0x052, 'S'),
    ("TCOLPROD", 0x053, 'S'), ("TCOLEXPAND", 0x054, 'S'), ("TCOLEXPANDADD", 0x055, 'S'),
    ("TCOLEXPANDSUB", 0x056, 'S'), ("TCOLEXPANDMUL", 0x057, 'S'), ("TCOLEXPANDDIV", 0x058, 'S'),
    ("TCOLEXPANDMAX", 0x059, 'S'), ("TCOLEXPANDMIN", 0x05a, 'S'), ("TCOLEXPANDEXPDIF", 0x05b, 'S'),
    ("TCOLARGMAX", 0x05c, 'S'), ("TCOLARGMIN", 0x05d, 'S'), ("TCONCAT", 0x060, 'S'),
    ("TEXTRACT", 0x062, 'S'), ("TINSERT", 0x063, 'S'), ("TIMG2COL", 0x064, 'S'),
    ("TCI", 0x066, 'S'), ("TTRI", 0x067, 'S'), ("THISTOGRAM", 0x068, 'S'),
    ("TQUANT", 0x06a, 'S'), ("TDEQUANT", 0x06b, 'S'), ("TSORT", 0x06c, 'S'),
    ("TMRGSORT", 0x06d, 'S'), ("TGATHER", 0x06f, 'S'), ("TSCATTER", 0x070, 'S'),
    ("TPERMUTE", 0x075, 'S'), ("TSHUF", 0x076, 'S'), ("TPACK", 0x077, 'S'),
    ("TUNPACK", 0x078, 'S'), ("TGPR2T", 0x07e, 'S'),
]


def _c_table(rows: list[tuple[str, int]]) -> str:
    lines = []
    for i in range(0, len(rows), 4):
        lines.append("  " + ", ".join(
            f'{{"{name}", 0x{val:x}u}}' for name, val in rows[i:i + 4]) + ",")
    return "\n".join(lines)


def emit_lookup_helpers() -> str:
    tile_rows = "\n".join(
        "  " + ", ".join(
            f'{{"{name}", 0x{sel:x}u, \'{eng}\'}}'
            for name, sel, eng in TILE_OPS[i:i + 2]) + ","
        for i in range(0, len(TILE_OPS), 2))
    return f"""
/* Named selector lookup helpers shared with gas/disassembler.  */
struct linx_name_value
{{
  const char *name;
  unsigned int value;
}};

static const struct linx_name_value linx_dtype_names[] = {{
{_c_table(DTYPE_NAMES)}
}};
static const struct linx_name_value linx_layout_names[] = {{
{_c_table(LAYOUT_NAMES)}
}};
static const struct linx_name_value linx_pad_names[] = {{
{_c_table(PAD_NAMES)}
}};
static const struct linx_name_value linx_ssr_names[] = {{
{_c_table(SSR_NAMES)}
}};

static int
linx_lookup_name (const struct linx_name_value *tab, unsigned int n,
                  const char *name)
{{
  unsigned int i;
  for (i = 0; i < n; i++)
    if (strcasecmp (tab[i].name, name) == 0)
      return (int) tab[i].value;
  return -1;
}}

static const char *
linx_lookup_value (const struct linx_name_value *tab, unsigned int n,
                   unsigned int v)
{{
  unsigned int i;
  for (i = 0; i < n; i++)
    if (tab[i].value == v)
      return tab[i].name;
  return 0;
}}

const char *
linx_datatype_name (unsigned int v)
{{
  return linx_lookup_value (linx_dtype_names,
                            sizeof (linx_dtype_names) / sizeof (linx_dtype_names[0]),
                            v & 0x1fu);
}}

int
linx_datatype_value (const char *name)
{{
  return linx_lookup_name (linx_dtype_names,
                           sizeof (linx_dtype_names) / sizeof (linx_dtype_names[0]),
                           name);
}}

const char *
linx_layout_name (unsigned int v)
{{
  return linx_lookup_value (linx_layout_names,
                            sizeof (linx_layout_names) / sizeof (linx_layout_names[0]),
                            v & 0x1fu);
}}

int
linx_layout_value (const char *name)
{{
  char buf[32];
  size_t len, i;
  if (strcasecmp (name, "NORM.NORMAL") == 0
      || strcasecmp (name, "NORMAL") == 0
      || strcasecmp (name, "CANON") == 0)
    return 0;
  len = strlen (name);
  if (len >= sizeof (buf))
    return -1;
  for (i = 0; i < len; i++)
    buf[i] = (char) toupper ((unsigned char) name[i]);
  buf[len] = '\\0';
  {{
    char *dot = strchr (buf, '.');
    if (dot != 0)
      {{
        if (strcmp (dot + 1, "NORMAL") != 0 && strcmp (dot + 1, "CANON") != 0)
          return -1;
        *dot = '\\0';
      }}
  }}
  if (strncmp (buf, "LAYOUT", 6) == 0)
    {{
      char *end = 0;
      unsigned long v = strtoul (buf + 6, &end, 0);
      if (end != buf + 6 && *end == '\\0' && linx_layout_name ((unsigned) v))
        return (int) v;
      return -1;
    }}
  return linx_lookup_name (linx_layout_names,
                           sizeof (linx_layout_names) / sizeof (linx_layout_names[0]),
                           buf);
}}

const char *
linx_pad_name (unsigned int v)
{{
  return linx_lookup_value (linx_pad_names,
                            sizeof (linx_pad_names) / sizeof (linx_pad_names[0]),
                            v & 0x3u);
}}

int
linx_pad_value (const char *name)
{{
  return linx_lookup_name (linx_pad_names,
                           sizeof (linx_pad_names) / sizeof (linx_pad_names[0]),
                           name);
}}

static void
linx_ssr_normalize (const char *name, char *out, size_t outsz)
{{
  size_t len, i;
  for (i = 0; name[i] && i + 1 < outsz; i++)
    out[i] = (char) toupper ((unsigned char) name[i]);
  out[i] = '\\0';
  len = i;
  if (len > 5 && strcmp (out + len - 5, "_ACRN") == 0)
    {{
      len -= 5;
      out[len] = '\\0';
    }}
  {{
    char *p = 0;
    char *q;
    for (q = out; *q; q++)
      if (q[0] == '_' && strncasecmp (q, "_ACR", 4) == 0)
        p = q;
    if (p != 0)
      {{
        char *t = p + 4;
        size_t n = strlen (t);
        if (n >= 1 && n <= 2)
          {{
            bool digits = true;
            for (i = 0; i < n; i++)
              if (t[i] < '0' || t[i] > '9')
                digits = false;
            if (digits)
              *p = '\\0';
          }}
      }}
  }}
}}

const char *
linx_ssr_name (unsigned int v)
{{
  v &= 0xfffu;
  if (v == 0xf80u)
    return "DBGID_ACRn";
  if (v >= 0xf90u && v <= 0xf97u)
    {{
      static const char *const dbg[] = {{
        "DBCR0_ACRn", "DBVR0_ACRn", "DBCR1_ACRn", "DBVR1_ACRn",
        "DBCR2_ACRn", "DBVR2_ACRn", "DBCR3_ACRn", "DBVR3_ACRn"
      }};
      return dbg[v - 0xf90u];
    }}
  if (v == 0xfa0u)
    return "DCCR0_ACRn";
  if (v == 0xfa1u)
    return "DCVR0_ACRn";
  if (v >= 0xfb0u && v <= 0xfb7u)
    {{
      static const char *const dbg[] = {{
        "DWCR0_ACRn", "DWVR0_ACRn", "DWCR1_ACRn", "DWVR1_ACRn",
        "DWCR2_ACRn", "DWVR2_ACRn", "DWCR3_ACRn", "DWVR3_ACRn"
      }};
      return dbg[v - 0xfb0u];
    }}
  return linx_lookup_value (linx_ssr_names,
                            sizeof (linx_ssr_names) / sizeof (linx_ssr_names[0]),
                            v);
}}

int
linx_ssr_value (const char *name)
{{
  char buf[64];
  int v;
  linx_ssr_normalize (name, buf, sizeof (buf));
  if (strncmp (buf, "DBCR", 4) == 0 || strncmp (buf, "DBVR", 4) == 0
      || strncmp (buf, "DWCR", 4) == 0 || strncmp (buf, "DWVR", 4) == 0)
    {{
      char *end = 0;
      unsigned long n = strtoul (buf + 4, &end, 10);
      if (end != buf + 4 && *end == '\\0' && n < 4)
        {{
          if (strncmp (buf, "DBCR", 4) == 0) return (int) (0xf90u + 2u * n);
          if (strncmp (buf, "DBVR", 4) == 0) return (int) (0xf91u + 2u * n);
          if (strncmp (buf, "DWCR", 4) == 0) return (int) (0xfb0u + 2u * n);
          return (int) (0xfb1u + 2u * n);
        }}
    }}
  if (strcmp (buf, "DBGID") == 0) return 0xf80;
  if (strcmp (buf, "DCCR0") == 0) return 0xfa0;
  if (strcmp (buf, "DCVR0") == 0) return 0xfa1;
  v = linx_lookup_name (linx_ssr_names,
                        sizeof (linx_ssr_names) / sizeof (linx_ssr_names[0]),
                        buf);
  return v;
}}

struct linx_tileop_entry
{{
  const char *name;
  unsigned int selector;
  char engine;
}};

static const struct linx_tileop_entry linx_tileop_table[] = {{
{tile_rows}
}};

const char *
linx_tileop_name (unsigned int selector)
{{
  unsigned int i;
  for (i = 0; i < sizeof (linx_tileop_table) / sizeof (linx_tileop_table[0]); i++)
    if (linx_tileop_table[i].selector == selector)
      return linx_tileop_table[i].name;
  return 0;
}}

int
linx_tileop_value (const char *name)
{{
  unsigned int i;
  for (i = 0; i < sizeof (linx_tileop_table) / sizeof (linx_tileop_table[0]); i++)
    if (strcasecmp (linx_tileop_table[i].name, name) == 0)
      return (int) linx_tileop_table[i].selector;
  return -1;
}}

char
linx_tileop_engine (unsigned int selector)
{{
  unsigned int i;
  for (i = 0; i < sizeof (linx_tileop_table) / sizeof (linx_tileop_table[0]); i++)
    if (linx_tileop_table[i].selector == selector)
      return linx_tileop_table[i].engine;
  return 0;
}}
"""


# asm 模板里的寄存器名 -> 5 位编码（与 LLVM RegisterInfo 一致）。
REGISTERS = {
    "zero": 0, "sp": 1,
    "a0": 2, "a1": 3, "a2": 4, "a3": 5, "a4": 6, "a5": 7, "a6": 8, "a7": 9,
    "ra": 10,
    "s0": 11, "s1": 12, "s2": 13, "s3": 14, "s4": 15,
    "s5": 16, "s6": 17, "s7": 18, "s8": 19,
    "x0": 20, "x1": 21, "x2": 22, "x3": 23,
    # queue aliases（作为源；作为目标是 push 编码）
    "t#1": 24, "t#2": 25, "t#3": 26, "t#4": 27,
    "u#1": 28, "u#2": 29, "u#3": 30, "u#4": 31,
}
QUEUE_DST = {"t": 31, "u": 30}

# Catalog spellings that differ from the assembly syntax (only the 48-bit
# fused call uses a space instead of a dot).
CATALOG_ALIAS = {"HL.BSTART.CALL": "HL.BSTART CALL"}

# mnemonic -> 操作数模板。只列子集；模板用 Python format 风格描述：
#   R  = 5-bit 寄存器
#   I<n> = 有符号立即数，宽度 n
#   U<n> = 无符号立即数，宽度 n
#   T    = 分支/调用目标（有符号，宽度由 encoding 决定）
# 字段名与 ISA JSON 对齐，便于直接查位域。
ASM_TEMPLATES = {
    # R-type ALU: add SrcL, SrcR, ->Rd
    "ADD":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "SUB":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "AND":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "OR":   ["R:SrcL", "R:SrcR", "R:RegDst"],
    "XOR":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "SLL":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "SRL":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "SRA":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "MUL":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "DIV":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "DIVU": ["R:SrcL", "R:SrcR", "R:RegDst"],
    "REM":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "REMU": ["R:SrcL", "R:SrcR", "R:RegDst"],
    # I-type ALU: addi SrcL, uimm12, ->Rd
    "ADDI": ["R:SrcL", "U:uimm12", "R:RegDst"],
    "SUBI": ["R:SrcL", "U:uimm12", "R:RegDst"],
    "ANDI": ["R:SrcL", "I:simm12", "R:RegDst"],
    "ORI":  ["R:SrcL", "I:simm12", "R:RegDst"],
    "XORI": ["R:SrcL", "I:simm12", "R:RegDst"],
    "SLLI": ["R:SrcL", "U:shamt", "R:RegDst"],
    "SRLI": ["R:SrcL", "U:shamt", "R:RegDst"],
    "SRAI": ["R:SrcL", "U:shamt", "R:RegDst"],
    # LUI
    "LUI":   ["U:imm20", "R:RegDst"],
    "HL.LUI":["U:imm", "R:RegDst"],
    # load/store: the displacement is scaled by the access width.
    "LDI": ["M:SrcL:simm12:3", "R:RegDst"],
    "SDI": ["R:SrcL", "M:SrcR:simm12:3"],
    "LWI": ["M:SrcL:simm12:2", "R:RegDst"],
    "SWI": ["R:SrcL", "M:SrcR:simm12:2"],
    "LHI": ["M:SrcL:simm12:1", "R:RegDst"],
    "SHI": ["R:SrcL", "M:SrcR:simm12:1"],
    "LBI": ["M:SrcL:simm12:0", "R:RegDst"],
    "SBI": ["R:SrcL", "M:SrcR:simm12:0"],
    "LBUI":["M:SrcL:simm12:0", "R:RegDst"],
    "LHUI":["M:SrcL:simm12:1", "R:RegDst"],
    # setc
    "SETC.EQ": ["R:SrcL", "R:SrcR"],
    "SETC.NE": ["R:SrcL", "R:SrcR"],
    "SETC.LT": ["R:SrcL", "R:SrcR"],
    "SETC.GE": ["R:SrcL", "R:SrcR"],
    "SETC.LTU":["R:SrcL", "R:SrcR"],
    "SETC.GEU":["R:SrcL", "R:SrcR"],
    "SETC.TGT":["R:SrcL"],
    "SETC.EQI":["R:SrcL", "I:simm12"],
    "SETC.NEI":["R:SrcL", "I:simm12"],
    "SETC.LTI":["R:SrcL", "I:simm12"],
    "SETC.GEI":["R:SrcL", "I:simm12"],
    "SETC.LTUI":["R:SrcL", "U:uimm12"],
    "SETC.GEUI":["R:SrcL", "U:uimm12"],
    # Register-index loads/stores: [base, index<<shamt].
    "LD":       ["M2:SrcL:SrcR:SrcRType", "R:RegDst"],
    "LW":       ["M2:SrcL:SrcR:SrcRType", "R:RegDst"],
    "LH":       ["M2:SrcL:SrcR:SrcRType", "R:RegDst"],
    "LHU":      ["M2:SrcL:SrcR:SrcRType", "R:RegDst"],
    "LB":       ["M2:SrcL:SrcR:SrcRType", "R:RegDst"],
    "LBU":      ["M2:SrcL:SrcR:SrcRType", "R:RegDst"],
    "LWU":      ["M2:SrcL:SrcR:SrcRType", "R:RegDst"],
    "SB":       ["R:SrcD", "M2:SrcL:SrcR:SrcRType"],
    "SH":       ["R:SrcD", "M2:SrcL:SrcR:SrcRType"],
    "SW":       ["R:SrcD", "M2:SrcL:SrcR:SrcRType"],
    "SD":       ["R:SrcD", "M2:SrcL:SrcR:SrcRType"],
    "ACRE":     ["U:RRA_Type"],
    "ADDTPC":   ["I:imm20", "R:RegDst"],
    "SSRSWAP":  ["R:SrcL", "U:SSR_ID", "R:RegDst"],
    "HL.SSRSET":["R:SrcL", "U:SSR_ID"],
    "HL.ANDI":  ["R:SrcL", "I:simm24", "R:RegDst"],
    "LW.PCR":   ["Y:simm17", "R:RegDst"],
    "LH.PCR":   ["Y:simm17", "R:RegDst"],
    "LHU.PCR":  ["Y:simm17", "R:RegDst"],
    "LB.PCR":   ["Y:simm17", "R:RegDst"],
    "LBU.PCR":  ["Y:simm17", "R:RegDst"],
    "LD.PCR":   ["Y:simm17", "R:RegDst"],
    "LWU.PCR":  ["Y:simm17", "R:RegDst"],
    "SW.PCR":   ["R:SrcL", "Y:simm"],
    "SH.PCR":   ["R:SrcL", "Y:simm"],
    "SB.PCR":   ["R:SrcL", "Y:simm"],
    "SD.PCR":   ["R:SrcL", "Y:simm"],
    "HL.LD.PCR":["Y:simm", "R:RegDst"],
    "HL.LW.PCR":["Y:simm", "R:RegDst"],
    "HL.LH.PCR":["Y:simm", "R:RegDst"],
    "HL.LHU.PCR":["Y:simm", "R:RegDst"],
    "HL.LB.PCR":["Y:simm", "R:RegDst"],
    "HL.LBU.PCR":["Y:simm", "R:RegDst"],
    "HL.LWU.PCR":["Y:simm", "R:RegDst"],
    "HL.SW.PCR":["R:SrcL", "Y:simm"],
    "HL.SH.PCR":["R:SrcL", "Y:simm"],
    "HL.SB.PCR":["R:SrcL", "Y:simm"],
    "HL.SD.PCR":["R:SrcL", "Y:simm"],
    "MSET":     ["L:"],
    "BWI":      ["R:SrcL"],
    "TLB.IALL": [],
    "FENCE.I":  [],
    "FENCE.D":  ["U:PRED_IMM", "U:SUCC_IMM"],
    # Block headers.
    "BSTART.STD:FALL":   [],
    "BSTART.STD:IND":    [],
    "BSTART.STD:RET":    [],
    "BSTART.STD:DIRECT": ["T:simm17"],
    "BSTART.STD:COND":   ["T:simm17"],
    "BSTART.SYS:FALL":   [],
    "HL.BSTART.STD:FALL":   [],
    "HL.BSTART.STD:DIRECT": ["T:simm"],
    "HL.BSTART.STD:COND":   ["T:simm"],
    "HL.BSTART.STD:CALL":   ["T:simm"],
    "L.BSTART.FP:FALL":    [],
    "L.BSTART.FP:DIRECT":  ["T:simm"],
    "L.BSTART.FP:COND":    ["T:simm"],
    "L.BSTART.FP:CALL":    ["T:simm"],
    "L.BSTART.SYS:FALL":   [],
    "L.BSTART.STD:FALL":   ["T:simm"],
    "L.BSTART.STD:DIRECT": ["T:simm"],
    "L.BSTART.STD:COND":   ["T:simm"],
    "L.BSTART.STD:CALL":   ["T:simm"],
    "ADDIW": ["R:SrcL", "U:uimm12", "R:RegDst"],
    "ANDIW": ["R:SrcL", "I:simm12", "R:RegDst"],
    "ORIW":  ["R:SrcL", "I:simm12", "R:RegDst"],
    "XORIW": ["R:SrcL", "I:simm12", "R:RegDst"],
    "SLLW":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "SLLIW": ["R:SrcL", "U:shamt", "R:RegDst"],
    "SRLW":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "SRLIW": ["R:SrcL", "U:shamt", "R:RegDst"],
    "SRAW":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "SRAIW": ["R:SrcL", "U:shamt", "R:RegDst"],
    "MULW":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "DIVW":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "DIVUW": ["R:SrcL", "R:SrcR", "R:RegDst"],
    "REMW":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "REMUW": ["R:SrcL", "R:SrcR", "R:RegDst"],
    "MADD":  ["R:SrcL", "R:SrcR", "R:SrcD", "R:RegDst"],
    "MADDW": ["R:SrcL", "R:SrcR", "R:SrcD", "R:RegDst"],
    "MAX":   ["R:SrcL", "R:SrcR", "R:RegDst"],
    "MAXU":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "MIN":   ["R:SrcL", "R:SrcR", "R:RegDst"],
    "MINU":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "CMP.GEUI":["R:SrcL", "U:uimm12", "R:RegDst"],
    "CMP.AND": ["R:SrcL", "R:SrcR", "R:RegDst"],
    "CMP.OR":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "SETC.AND":["R:SrcL", "R:SrcR"],
    "SETC.OR": ["R:SrcL", "R:SrcR"],
    # CLZ/CTZ take N only; MAX/MIN and the masked ops take M and N.
    "CLZ":     ["R:SrcL", "U:imml", "R:RegDst"],
    "CTZ":     ["R:SrcL", "U:imml", "R:RegDst"],
    "REV":     ["R:SrcL", "U:imml", "U:immr", "R:RegDst"],
    "CMP.LTUI":["R:SrcL", "U:uimm12", "R:RegDst"],
    "CMP.NEI": ["R:SrcL", "I:simm12", "R:RegDst"],
    "J":     ["T:simm22"],
    "JR":    ["R:SrcL", "I:simm12"],
    "C.AND": ["R:SrcL", "R:SrcR"],
    "C.OR":  ["R:SrcL", "R:SrcR"],
    "C.SUB": ["R:SrcL", "R:SrcR"],
    "C.SLLI":["U:uimm5"],
    "C.SRLI":["U:uimm5"],
    "C.SEXT.B":["R:SrcL"],
    "C.SEXT.H":["R:SrcL"],
    "C.ZEXT.B":["R:SrcL"],
    "C.ZEXT.H":["R:SrcL"],
    "C.ZEXT.W":["R:SrcL"],
    "ADDW":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "SUBW":  ["R:SrcL", "R:SrcR", "R:RegDst"],
    "SUBIW": ["R:SrcL", "U:uimm12", "R:RegDst"],
    "CSEL":  ["R:SrcP", "R:SrcL", "R:SrcR", "R:RegDst"],
    "C.SEXT.W": ["R:SrcL"],
    "CMP.EQ": ["R:SrcL", "R:SrcR", "R:RegDst"],
    "CMP.NE": ["R:SrcL", "R:SrcR", "R:RegDst"],
    "CMP.LT": ["R:SrcL", "R:SrcR", "R:RegDst"],
    "CMP.GE": ["R:SrcL", "R:SrcR", "R:RegDst"],
    "CMP.LTU":["R:SrcL", "R:SrcR", "R:RegDst"],
    "CMP.GEU":["R:SrcL", "R:SrcR", "R:RegDst"],
    "CMP.EQI":["R:SrcL", "I:simm12", "R:RegDst"],
    "CMP.LTI":["R:SrcL", "I:simm12", "R:RegDst"],
    "CMP.GEI":["R:SrcL", "I:simm12", "R:RegDst"],
    "C.MOVR": ["R:SrcL", "R:RegDst"],
    "C.MOVI": ["I:simm5", "R:RegDst"],
    "C.ADD":  ["R:SrcL", "R:SrcR"],
    "C.ADDI": ["R:SrcL", "I:simm5"],
    # Atomics: `[base]`, optional source, optional compare value.
    # LR carries a reserved SrcZero field (bits 20..24) that must be 0.
    "LR.W":  ["B:SrcL", "R:RegDst"],
    "LR.D":  ["B:SrcL", "R:RegDst"],
    "LR.H":  ["B:SrcL", "R:RegDst"],
    "LR.B":  ["B:SrcL", "R:RegDst"],
    "SC.W":  ["R:SrcL", "B:SrcR", "R:RegDst"],
    "SC.D":  ["R:SrcL", "B:SrcR", "R:RegDst"],
    "SC.H":  ["R:SrcL", "B:SrcR", "R:RegDst"],
    "SC.B":  ["R:SrcL", "B:SrcR", "R:RegDst"],
    "SWAPW": ["B:SrcL", "R:SrcR", "R:RegDst"],
    "SWAPD": ["B:SrcL", "R:SrcR", "R:RegDst"],
    "SWAPH": ["B:SrcL", "R:SrcR", "R:RegDst"],
    "SWAPB": ["B:SrcL", "R:SrcR", "R:RegDst"],
    "CASW":  ["B:SrcL", "R:SrcR", "R:SrcD", "R:RegDst"],
    "CASD":  ["B:SrcL", "R:SrcR", "R:SrcD", "R:RegDst"],
    "CASH":  ["B:SrcL", "R:SrcR", "R:SrcD", "R:RegDst"],
    "CASB":  ["B:SrcL", "R:SrcR", "R:SrcD", "R:RegDst"],
    "C.LDI":  ["M:SrcL:simm5:3"],
    "C.SDI":  ["N:queue", "M:SrcL:simm5:3"],
    "C.LWI":  ["M:SrcL:simm5:2"],
    "C.SWI":  ["N:queue", "M:SrcL:simm5:2"],
    "C.SETC.EQ": ["R:SrcL", "R:SrcR"],
    "C.SETC.NE": ["R:SrcL", "R:SrcR"],
    "C.SETC.GE": ["R:SrcL", "R:SrcR"],
    "C.SETC.TGT":["R:SrcL"],
    # block control: keys are "mnemonic:keyword" for forms that take one.
    "BSTART:DIRECT":  ["T:simm25"],
    "BSTART:COND":    ["T:simm25"],
    # Fused calls: the return target sits in the instruction's own uimm5
    # field (LLVM spells the 48-bit form `HL.BSTART.CALL`; the catalog
    # mnemonic is `HL.BSTART CALL`).
    "BSTART.CALL":    ["T:simm12", "Q:uimm5"],
    "BSTART.ICALL":   ["Q:uimm5"],
    "HL.BSTART.CALL": ["T:simm25", "Q:uimm5"],
    "BSTOP":          [],
    "C.BSTART:DIRECT": ["T:simm12"],
    "C.BSTART:COND":   ["T:simm12"],
    "C.BSTART.STD:FALL": ["K:"],
    "C.BSTART.STD:IND":  ["K:"],
    "C.BSTART.STD:RET":  ["K:"],
    "B.CATR": [],
    "C.BSTART.FP:FALL":  ["K:"],
    "C.BSTART.FP:IND":   ["K:"],
    "C.BSTART.FP:RET":   ["K:"],
    "HL.BSTART.STD:FALL":   [],
    "HL.BSTART.STD:DIRECT": ["T:simm"],
    "HL.BSTART.STD:COND":   ["T:simm"],
    "HL.BSTART.STD:CALL":   ["T:simm"],
    "C.BSTOP":        [],
    "FENTRY":       ["F:SrcBegin:SrcEnd"],
    "FRET.STK":     ["F:ra:DstEnd"],
    "FRET.RA":      ["F:DstBegin:DstEnd"],
    # system
    "ACRC":     ["U:RST_Type"],
    "SSRGET":   ["U:SSR_ID", "R:RegDst"],
    "SSRSET":   ["R:SrcL", "U:SSR_ID"],
    "C.SSRGET": ["U:SSRID"],
    "HL.SSRGET":["U:SSR_ID", "R:RegDst"],
}


def load_isa(path: Path) -> dict:
    with path.open(encoding="utf-8") as fh:
        return json.load(fh)


def part_info(item: dict) -> tuple[int, int, list[dict]]:
    """返回 (mask, match, fields)；支持 48/64-bit 多 part 编码。"""
    parts = item["encoding"]["parts"]
    top_parts = item.get("parts", [])
    offsets = []
    off = 0
    for idx, p in enumerate(parts):
        offsets.append(off)
        if idx < len(top_parts):
            off += int(top_parts[idx].get("width_bits", p.get("width_bits", 0)))
        else:
            off += int(p.get("width_bits", 0))

    mask = 0
    match = 0
    by_name: dict[str, dict] = {}
    for idx, p in enumerate(parts):
        mask |= (int(p["mask"], 16) if isinstance(p["mask"], str) else 0) << offsets[idx]
        match |= (int(p["match"], 16) if isinstance(p["match"], str) else 0) << offsets[idx]
        for f in p.get("fields", []):
            name = f["name"]
            entry = by_name.setdefault(
                name, {"name": name, "signed": f.get("signed"), "pieces": [], "width": 0}
            )
            if entry["signed"] is None and f.get("signed") is not None:
                entry["signed"] = f.get("signed")
            for piece in f.get("pieces", []):
                width = int(piece.get("width", 0))
                value_lsb = int(piece.get("value_lsb", 0))
                entry["pieces"].append(
                    {
                        "insn_lsb": offsets[idx] + int(piece["insn_lsb"]),
                        "width": width,
                        "value_lsb": value_lsb,
                    }
                )
                entry["width"] = max(entry["width"], value_lsb + width)
    fields = []
    for f in by_name.values():
        f["pieces"].sort(key=lambda x: x["value_lsb"])
        fields.append(f)
    return mask, match, fields


def c_ident(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9_]", "_", name).upper()


# --- disassembly operand descriptors -------------------------------------
#
# The ISA catalog's `asm` string is the canonical spelling.  For disassembly
# we only need to know, for each printed operand, which encoded field to
# read and how to render it.  This resolver maps the catalog text onto the
# field list; anything it cannot classify is printed as a raw selector.

_REG_FIELDS = {
    "SrcL", "SrcR", "SrcP", "SrcD", "SrcZero", "SrcBegin", "SrcEnd",
    "RegSrc", "RegSrc0", "RegSrc1", "RegSrc2", "DstBegin", "DstEnd",
    "SrcA", "SrcD1",
}
_DST_FIELDS = {"RegDst", "RegDst0", "RegDst1"}

# Block-header keyword tokens (selectors printed as keywords, not operands).
_KEYWORDS = {"FALL", "IND", "RET", "DIRECT", "COND", "CALL"}

# Catalog operand spellings that abbreviate the encoded field name.
_FIELD_ALIASES = {
    "dst0": "RegDst0", "dst1": "RegDst1", "dst": "RegDst",
    "rd": "RegDst", "rs": "RegSrc", "c-id": "CROSS-BID",
}

# Hand-written immediate operand names in the catalog asm text.
HAND_IMM_NAMES = {
    "CLZ": {"M": "imml"},
    "CTZ": {"M": "imml"},
    "REV": {"M": "imml", "N": "immr"},
}

# Access width (log2) of the immediate-form load/store mnemonics.  The
# encoded displacement is in units of the access size, not bytes.
IMM_SCALE = {
    "LBI": 0, "SBI": 0, "LBUI": 0,
    "LHI": 1, "SHI": 1, "LHUI": 1,
    "LWI": 2, "SWI": 2, "LWIU": 2,
    "LDI": 3, "SDI": 3,
    "C.LWI": 2, "C.SWI": 2,
    "C.LDI": 3, "C.SDI": 3,
}


def _strip_modifiers(text: str) -> str:
    out = []
    depth = 0
    i = 0
    while i < len(text):
        ch = text[i]
        if ch == "-" and i + 1 < len(text) and text[i + 1] == ">":
            out.append("->")
            i += 2
            continue
        # `<<N` is the element shift; the `<...>` that follows belongs to
        # it, not to the modifier nesting.
        if ch == "<" and i + 1 < len(text) and text[i + 1] == "<":
            out.append("<<")
            i += 2
            if i < len(text) and text[i] == "<":
                j = text.find(">", i)
                if j < 0:
                    j = len(text)
                out.append(text[i + 1:j])
                i = j + 1
            continue
        if ch == "<":
            depth += 1
            i += 1
            continue
        if ch == ">":
            depth = max(0, depth - 1)
            i += 1
            continue
        if depth == 0:
            out.append(ch)
        i += 1
    return "".join(out)


def _split_operands(asm: str) -> list[str]:
    # The mnemonic itself may carry a modifier list with spaces
    # (`lr.w<.{aq, rl, f}> [SrcL], ...`), so split off the operands at the
    # first top-level whitespace rather than the first space character.
    depth = 0
    start = len(asm)
    i = 0
    while i < len(asm):
        ch = asm[i]
        if ch == "<" and i + 1 < len(asm) and asm[i + 1] == "<":
            i += 2
            continue
        if ch in "[{<":
            depth += 1
        elif ch in "]}>":
            depth = max(0, depth - 1)
        elif ch.isspace() and depth == 0:
            start = i + 1
            break
        i += 1
    body = asm[start:]
    parts, cur, depth = [], "", 0
    i = 0
    while i < len(body):
        ch = body[i]
        # `->` is an arrow, not a closing angle bracket.
        if ch == "-" and i + 1 < len(body) and body[i + 1] == ">":
            cur += "->"
            i += 2
            continue
        # `<<N` (element shift) is not a nested modifier block.
        if ch == "<" and i + 1 < len(body) and body[i + 1] == "<":
            cur += "<<"
            i += 2
            continue
        if ch in "[{<":
            depth += 1
        elif ch in "]}>":
            depth = max(0, depth - 1)
        if ch == "," and depth == 0:
            parts.append(cur)
            cur = ""
        else:
            cur += ch
        i += 1
    if cur.strip():
        parts.append(cur)
    return parts


def _is_imm_name(name: str) -> bool:
    return bool(re.match(r"^(simm|uimm|imm)", name, re.I))


def _resolve_field(tok: str, fnames: list[str],
                   fby_lower: dict[str, str]) -> str | None:
    if tok in fnames:
        return tok
    if tok.lower() in fby_lower:
        return fby_lower[tok.lower()]
    alias = _FIELD_ALIASES.get(tok.lower())
    if alias and alias in fnames:
        return alias
    return None


def describe_operands(item: dict, fields: list[dict], base: int,
                      field_index: dict[str, int]) -> list[dict]:
    """Return one descriptor per printed operand, in catalog order."""
    asm = item["asm"]
    fnames = [f["name"] for f in fields]
    fby_lower = {n.lower(): n for n in fnames}
    descs: list[dict] = []
    consumed: set[str] = set()

    # Fused calls print the call target, the in-instruction return target
    # and the implicit `->ra` link destination.  The return target's base
    # is the instruction end minus two bytes (P+2 for 32-bit, P+4 for
    # 48-bit), which the disassembler derives from the instruction length.
    if "<rt_label>" in asm:
        if "<br_label>" in asm:
            br = next(n for n in fnames if n.startswith("simm"))
            base_f = fields[fnames.index(br)]
            descs.append({"kind": "T", "field": base + fnames.index(br),
                          "field2": 0, "signed": 1,
                          "width": base_f["pieces"][0]["width"], "scale": 1})
        rt = fields[fnames.index("uimm5")]
        descs.append({"kind": "Q", "field": base + fnames.index("uimm5"),
                      "field2": 0, "signed": 0,
                      "width": rt["pieces"][0]["width"], "scale": 1})
        descs.append({"kind": "a", "field": 0, "field2": 0, "signed": 0,
                      "width": 0, "scale": 0})
        return descs

    def idx(name: str) -> int:
        return base + fnames.index(name)

    def pick(tokens, predicate):
        for t in tokens:
            real = _resolve_field(t, fnames, fby_lower)
            if real is not None and predicate(real):
                return real
        return None

    def width_of(name: str) -> int:
        f = fields[fnames.index(name)]
        if f.get("width"):
            return f["width"]
        return f["pieces"][0]["width"] if f["pieces"] else 0

    def signed_of(name: str) -> int:
        f = fields[fnames.index(name)]
        return 1 if f["signed"] else 0

    if item["mnemonic"] == "BSTART.GMOV":
        return []
    if item["mnemonic"] == "B.CATR":
        return []
    # LLVM's printer omits these selector fields even when non-zero.
    if item["mnemonic"] in ("ACRC", "ACRE", "FENCE.D"):
        return []
    if (item["mnemonic"] == "C.B.DIMI" and "imm8" in fnames
            and "LoopNest" in fnames):
        return [
            {"kind": "I", "field": idx("imm8"), "field2": 0, "field4": 0,
             "signed": 0, "width": width_of("imm8"), "scale": 0},
            {"kind": "l", "field": idx("LoopNest"), "field2": 0, "field4": 0,
             "signed": 0, "width": width_of("LoopNest"), "scale": 0},
        ]
    if (item["mnemonic"].startswith(("V.SD.", "V.SW."))
            and "[SrcL], SrcR" in item["asm"]
            and "SrcL" in fnames and "SrcR" in fnames):
        return [
            {"kind": "E", "field": 0, "field2": 0, "field4": 0,
             "signed": 0, "width": 0, "scale": 0},
            {"kind": "V", "field": idx("SrcL"), "field2": idx("SrcR"),
             "field3": 0, "field4": 0, "signed": 0,
             "width": width_of("SrcR"), "scale": 0, "aux": 0},
        ]
    if (item["mnemonic"] in ("BSTART.MPAR", "BSTART.MSEQ",
                             "BSTART.VPAR", "BSTART.VSEQ")
            and "Mode" in fnames):
        return [{"kind": "S", "field": idx("Mode"), "field2": 0,
                 "field4": 0, "signed": 0, "width": width_of("Mode"),
                 "scale": 0}]

    if item["mnemonic"] in ("ERCOV", "ESAVE", "MSET", "MCOPY"):
        names = [n for n in fnames if n in _REG_FIELDS]
        if names:
            return [{"kind": "L", "field": idx(names[0]), "field2": 0,
                     "field4": 0, "signed": 0,
                     "width": width_of(names[0]), "scale": len(names)}]

    # Vector atomic loads print `[base, lc0, index]` even though the
    # catalog spells the bracket and index as two operands.
    if (item["mnemonic"].startswith(("V.LD.", "V.LW."))
            and "[SrcL], SrcR" in item["asm"]
            and "SrcL" in fnames and "SrcR" in fnames):
        base_idx = idx("SrcL")
        idx_idx = idx("SrcR")
        descs.append({
            "kind": "V", "field": base_idx, "field2": idx_idx,
            "field3": 0, "field4": 0, "signed": 0,
            "width": width_of("SrcR"), "scale": 0, "aux": 0,
        })
        consumed.update(("SrcL", "SrcR"))
        if "RegDst" in fnames and "RegDst" not in consumed:
            consumed.add("RegDst")
            descs.append({
                "kind": "D", "field": idx("RegDst"), "field2": 0,
                "field4": 0, "signed": 0,
                "width": width_of("RegDst"), "scale": 0,
            })
        return descs

    chunks = _split_operands(asm)
    for ci, chunk in enumerate(chunks):
        raw = chunk.strip()
        if not raw:
            continue
        if raw.startswith("<"):
            # `<label>` / `<gpr>` placeholders: a standalone label still
            # consumes the form's branch/immediate field.
            if "label" in raw.lower():
                rest = [n for n in fnames if n not in consumed
                        and _is_imm_name(n)]
                if len(rest) == 1:
                    consumed.add(rest[0])
                    descs.append({"kind": "T", "field": idx(rest[0]),
                                  "field2": 0, "signed": signed_of(rest[0]),
                                  "width": width_of(rest[0]), "scale": 1})
            continue
        clean = _strip_modifiers(raw)
        is_mem = "[" in raw
        is_dest = "->" in raw
        tokens = re.findall(r"[A-Za-z_][A-Za-z0-9_-]*", clean)

        # Literal queue source (`t#1`) and implicit destination markers.
        if not is_dest and re.fullmatch(r"[tu]#[1-4]", raw, re.I):
            # Some compressed forms carry the literal `t#1` in the catalog
            # but LLVM omits it when it is the only implicit source.
            if any(n in _REG_FIELDS or n in _DST_FIELDS for n in fnames):
                descs.append({"kind": "N", "field": 0, "field2": 0,
                              "signed": 0, "width": 0,
                              "scale": int(raw[-1])})
            continue
        if is_dest and raw.startswith("->"):
            tail = raw.split("->", 1)[1].strip()
            if tail in ("t", "u"):
                descs.append({"kind": "q",
                              "field": 31 if tail == "t" else 30,
                              "field2": 0, "signed": 0, "width": 5,
                              "scale": 0})
                continue
            if tail.lower() == "ra":
                descs.append({"kind": "a", "field": 0, "field2": 0,
                              "signed": 0, "width": 0, "scale": 0})
                continue
            m_lb = re.fullmatch(r"LB([012])", tail, re.I)
            if m_lb:
                descs.append({"kind": "L", "field": 0, "field2": 0,
                              "signed": 0, "width": 0,
                              "scale": int(m_lb.group(1))})
                continue

        if tokens and all(t.upper() in _KEYWORDS for t in tokens):
            continue

        # List operands: `[r1, r2, r3]` or `[A=..., B=..., C=...]`.
        if is_mem and "=" in raw:
            inside = raw[raw.index("[") + 1: raw.rindex("]")]
            names = [t for t in re.findall(r"[A-Za-z_][A-Za-z0-9_]*", inside)
                     if t in fnames and t not in consumed]
            if names:
                for n in names:
                    consumed.add(n)
                    descs.append({"kind": "R", "field": idx(n), "field2": 0,
                                  "signed": 0, "width": width_of(n),
                                  "scale": 0})
                continue

        # Vector load/store memory: `[base, <lc0[<<N]>, index|imm]`.
        if is_mem and "<lc0" in raw:
            inside = raw[raw.index("[") + 1: raw.rindex("]")]
            items = [x.strip() for x in inside.split(",")]
            if len(items) >= 3:
                base_field = _resolve_field(items[0], fnames, fby_lower)
                m_lc = re.search(r"lc0(?:<<(\d+))?", items[1])
                lc_shift = int(m_lc.group(1)) if m_lc and m_lc.group(1) else 0
                third = items[2]
                m_tok = re.match(r"([A-Za-z_][A-Za-z0-9_]*)", third)
                third_field = _resolve_field(m_tok.group(1), fnames, fby_lower) if m_tok else None
                if base_field and third_field in _REG_FIELDS:
                    sh_field = idx("shamt") if "shamt" in fnames else 0
                    const_shift = 0
                    m_cs = re.search(r"<<\((\d+)\+shamt\)", third)
                    if m_cs:
                        const_shift = int(m_cs.group(1))
                    descs.append({
                        "kind": "V", "field": idx(base_field),
                        "field2": idx(third_field),
                        "field3": sh_field, "field4": 0,
                        "signed": 0, "width": width_of(third_field),
                        "scale": lc_shift, "aux": const_shift,
                    })
                    consumed.add(base_field)
                    consumed.add(third_field)
                    if sh_field:
                        consumed.add("shamt")
                    continue
                if base_field:
                    imm_field = third_field or next(
                        (n for n in fnames if _is_imm_name(n)
                         and n not in consumed), None)
                    if imm_field:
                        descs.append({
                            "kind": "W", "field": idx(base_field),
                            "field2": idx(imm_field), "field3": 0,
                            "field4": 0, "signed": signed_of(imm_field),
                            "width": width_of(imm_field),
                            "scale": lc_shift, "aux": 0,
                        })
                        consumed.add(base_field)
                        consumed.add(imm_field)
                        continue

        # Memory operands: `[base, disp]`, `[base, index<<shift]`, `[<sym>]`.
        if is_mem:
            inside = raw[raw.index("[") + 1: raw.rindex("]")]
            inner_tokens = re.findall(r"[A-Za-z_][A-Za-z0-9_]*", inside)
            reg = pick(inner_tokens, lambda n: n in _REG_FIELDS)
            if reg is None:
                reg = next((n for n in fnames if n in _REG_FIELDS
                            and n not in consumed), None)
            disp = pick(inner_tokens, _is_imm_name)
            if disp is None:
                disp = next((n for n in fnames if _is_imm_name(n)
                             and n not in consumed), None)
            if reg is None and disp is None:
                continue
            if reg:
                consumed.add(reg)
            if disp:
                consumed.add(disp)
            # `[symbol]` (no base register) is a PC-relative access.
            # `[base, index<<shamt]`: a second register plus a shift.
            if (disp is None and reg is not None
                    and ("<<" in raw
                         or len(re.findall(r"[A-Za-z_][A-Za-z0-9_]*", inside)) >= 2)):
                ireg = pick(inner_tokens, lambda n: n in _REG_FIELDS
                            and n != reg and n not in consumed)
                shf = next((n for n in fnames if n == "shamt"
                            and n not in consumed), None)
                if ireg is not None:
                    consumed.add(reg)
                    consumed.add(ireg)
                    if shf:
                        consumed.add(shf)
                    cshift = 0
                    if shf is None:
                        m = re.search(r"<<\s*(\d+)", raw)
                        if m is not None:
                            cshift = int(m.group(1))
                    descs.append({
                        "kind": "X",
                        "field": idx(reg),
                        "field2": idx(ireg),
                        "field3": idx(shf) if shf else 0,
                        "field4": (idx("SrcRType")
                                   if "SrcRType" in fnames else 0),
                        "signed": 0, "width": width_of(ireg),
                        "scale": cshift,
                    })
                    if is_dest:
                        dst = next((n for n in fnames if n in _DST_FIELDS
                                    and n not in consumed), None)
                        if dst:
                            consumed.add(dst)
                            descs.append({"kind": "D", "field": idx(dst),
                                          "field2": 0, "signed": 0,
                                          "width": width_of(dst), "scale": 0})
                    continue

            if disp is None and reg is not None and len(inner_tokens) <= 1:
                consumed.add(reg)
                descs.append({
                    "kind": "b",
                    "field": idx(reg),
                    "field2": 0, "signed": 0, "width": width_of(reg),
                    "scale": 0,
                })
                if is_dest:
                    dst = next((n for n in fnames if n in _DST_FIELDS
                                and n not in consumed), None)
                    if dst:
                        consumed.add(dst)
                        descs.append({"kind": "D", "field": idx(dst),
                                      "field2": 0, "signed": 0,
                                      "width": width_of(dst), "scale": 0})
                continue

            if reg is None:
                descs.append({
                    "kind": "Y",
                    "field": idx(disp) if disp else 0,
                    "field2": 0,
                    "signed": signed_of(disp) if disp else 1,
                    "width": width_of(disp) if disp else 0,
                    "scale": 0,
                })
                if is_dest:
                    dst = next((n for n in fnames if n in _DST_FIELDS
                                and n not in consumed), None)
                    if dst:
                        consumed.add(dst)
                        descs.append({"kind": "D", "field": idx(dst),
                                      "field2": 0, "signed": 0,
                                      "width": width_of(dst), "scale": 0})
                continue

            descs.append({
                "kind": "M" if is_dest else "M",
                "field": idx(reg) if reg else 0,
                "field2": idx(disp) if disp else 0,
                "signed": signed_of(disp) if disp else 0,
                "width": width_of(disp) if disp else 0,
                # IMM_SCALE supplies the access-width scaling for the
                # immediate-form loads/stores, whose mnemonics are the
                # only place that width appears.
                "scale": IMM_SCALE.get(item["mnemonic"], 0),
            })
            if is_dest:
                dst = next((n for n in fnames if n in _DST_FIELDS
                            and n not in consumed), None)
                if dst:
                    consumed.add(dst)
                    descs.append({"kind": "D", "field": idx(dst),
                                  "field2": 0, "signed": 0,
                                  "width": width_of(dst), "scale": 0})
                elif ci + 1 < len(chunks) and "->" in chunks[ci + 1]:
                    tail = chunks[ci + 1].split("->", 1)[1].strip().rstrip("}").strip()
                    if tail in ("t", "u"):
                        descs.append({"kind": "q",
                                      "field": 31 if tail == "t" else 30,
                                      "field2": 0, "signed": 0,
                                      "width": 5, "scale": 0})
                        chunks[ci + 1] = ""
            else:
                # Loads spell the destination in the next chunk (`->t`).
                if ci + 1 < len(chunks) and "->" in chunks[ci + 1]:
                    tail = chunks[ci + 1].split("->", 1)[1].strip().rstrip("}").strip()
                    if tail in ("t", "u"):
                        descs.append({"kind": "q",
                                      "field": 31 if tail == "t" else 30,
                                      "field2": 0, "signed": 0,
                                      "width": 5, "scale": 0})
                        chunks[ci + 1] = ""
                    else:
                        dst = next((n for n in fnames if n in _DST_FIELDS
                                    and n not in consumed), None)
                        if dst:
                            consumed.add(dst)
                            descs.append({"kind": "D", "field": idx(dst),
                                          "field2": 0, "signed": 0,
                                          "width": width_of(dst), "scale": 0})
                            chunks[ci + 1] = ""
            continue

        # Paired 6-bit imml/imms immediates are printed by LLVM as one
        # combined value (imml | imms<<6).
        if (not is_dest and clean.strip().upper() in ("M", "N")
                and "imml" in fnames and "imms" in fnames):
            if "imml" not in consumed and "imms" not in consumed:
                consumed.add("imml")
                consumed.add("imms")
                descs.append({
                    "kind": "C", "field": idx("imml"),
                    "field2": idx("imms"), "field4": 0,
                    "signed": 0,
                    "width": width_of("imml") + width_of("imms"),
                    "scale": width_of("imml"),
                })
            continue

        # Some forms spell their immediates `M`/`N` by hand, and not every
        # declared name exists in the encoding (CLZ/CTZ take only one).
        mnemonics = item["mnemonic"]
        hand = HAND_IMM_NAMES.get(mnemonics)
        if hand is not None and clean.strip().upper() in ("M", "N"):
            field = hand.get(clean.strip().upper())
            if field is None:
                continue
            if field in fnames and field not in consumed:
                consumed.add(field)
                descs.append({"kind": "I", "field": idx(field),
                              "field2": 0, "signed": signed_of(field),
                              "width": width_of(field), "scale": 0})
            continue

        field = None
        for tok in tokens:
            field = _resolve_field(tok, fnames, fby_lower)
            if field is not None:
                break

        # Hand-named immediates (`M`, `N`) map to the remaining encoded
        # immediate fields in declaration order.
        if (field is None and not is_dest
                and clean.strip().upper() in ("M", "N")):
            rest = [n for n in fnames if n not in consumed
                    and n.lower() in ("imml", "imms", "immr")]
            if not rest:
                rest = [n for n in fnames if n not in consumed
                        and _is_imm_name(n)]
            if rest:
                field = rest[0]
                consumed.add(field)
                descs.append({"kind": "I", "field": idx(field),
                              "field2": 0, "field4": 0,
                              "signed": signed_of(field),
                              "width": width_of(field), "scale": 0})
                continue

        if field is None and not is_dest:
            imm_left = [n for n in fnames if _is_imm_name(n)
                        and n not in consumed]
            if not imm_left and clean.strip().upper() in ("M", "N"):
                # These forms name their immediates by hand: the first is
                # imml, the second imms (REV uses immr).  Assign one per
                # chunk so each operand lands in its encoded field.
                rest = [n for n in fnames
                        if n in ("imml", "imms", "immr")
                        and n not in consumed]
                imm_left = rest[:1]
            if not imm_left and clean.strip().upper() in ("M", "N"):
                # These forms number their immediates by hand: the first
                # immediate is imml, the second imms (or immr).
                rest = [n for n in fnames
                        if n in ("imml", "imms", "immr")
                        and n not in consumed]
                imm_left = rest[:1]
            if not imm_left and clean.strip().upper() in ("M", "N"):
                pass
            if len(imm_left) == 1:
                field = imm_left[0]

        if field is None:
            if is_dest:
                cands = [n for n in fnames if n in _DST_FIELDS
                         and n not in consumed]
            elif re.match(r"^[a-z_]+$", clean.strip()):
                cands = [n for n in fnames if n not in consumed
                         and n not in _REG_FIELDS and n not in _DST_FIELDS]
                # prefer a field whose lowercased name matches the text
                exact = [n for n in cands if n.lower() == clean.strip().lower()]
                cands = exact or cands
            else:
                cands = [n for n in fnames if n not in consumed]
            field = cands[0] if len(cands) == 1 else None

        if field is None:
            rest = [n for n in fnames if n not in consumed]
            if len(rest) == 1:
                field = rest[0]
            else:
                continue

        if field is None and is_dest:
            tail = clean.replace("->", "").strip().rstrip("}").strip()
            if tail in ("t", "u"):
                descs.append({"kind": "q", "field": 31 if tail == "t" else 30,
                              "field2": 0, "signed": 0, "width": 5,
                              "scale": 0})
                continue

        consumed.add(field)
        if field in _REG_FIELDS:
            kind = "R"
        elif field in _DST_FIELDS:
            # `->Dst0, Dst1` only arrows the first destination register.
            kind = "D" if is_dest else "d"
        elif _is_imm_name(field) or field == "shamt":
            kind = "I"
            # Branch/call targets are PC-relative and halfword-scaled.
            if (item["mnemonic"].upper().endswith("BSTART")
                    or item["mnemonic"].upper().endswith("BSTART.STD")):
                kind = "T"
            if kind == "T":
                descs.append({"kind": "T", "field": idx(field), "field2": 0,
                              "signed": signed_of(field),
                              "width": width_of(field),
                              "scale": 1})
                continue
        else:
            # Atomic ordering selectors (aq/rl/far) are printed as a
            # mnemonic suffix, not as an operand.  Other 1-bit fields are
            # real operands (e.g. B.FPATR row/column flags).
            if width_of(field) == 1 and field.lower() in (
                    "aq", "rl", "far", "rd"):
                continue
            kind = "S"

        scale = 0
        if field == "uimm" and item["mnemonic"] in ("FENTRY", "FRET.STK",
                                                    "FRET.RA"):
            scale = 3

        descs.append({"kind": kind, "field": idx(field),
                      "field2": (idx("shamt")
                                 if field == "SrcR" and "shamt" in fnames
                                 and "shamt" not in consumed else 0),
                      "field4": (idx("SrcRType")
                                 if field == "SrcR" and "SrcRType" in fnames
                                 else 0),
                      "signed": signed_of(field), "width": width_of(field),
                      "scale": scale})

    if (item["mnemonic"] in ("PRF", "PRFI.U") and "RegDst" in fnames
            and "RegDst" not in consumed):
        consumed.add("RegDst")
        descs.append({"kind": "D", "field": idx("RegDst"), "field2": 0,
                      "field4": 0, "signed": 0,
                      "width": width_of("RegDst"), "scale": 0})

    # `hl.setc.*` encodes an explicit shift operand that the catalog's asm
    # string omits but LLVM prints between SrcL and the immediate.
    if (item["mnemonic"].startswith("HL.SETC.") and "shamt" in fnames
            and "shamt" not in consumed):
        sh_idx = idx("shamt")
        pos = len(descs)
        for n, d in enumerate(descs):
            fld = fields[d["field"]]["name"] if d.get("field", 0) < len(fields) else ""
            if _is_imm_name(fld):
                pos = n
                break
        descs.insert(pos, {"kind": "U", "field": sh_idx, "field2": 0,
                           "field4": 0, "signed": 0,
                           "width": width_of("shamt"), "scale": 0})

    if item["mnemonic"] == "C.BSTART.STD":
        return []
    # FALL headers print no operands (`fixup_label` is a relocation slot,
    # not an architectural operand).
    if any(c.strip().startswith("FALL") for c in _split_operands(item["asm"])):
        return []

    # FENTRY/FRET print as `[lo ~ hi], sp!, size`.
    if item["mnemonic"] in ("FENTRY", "FRET.STK", "FRET.RA"):
        begin = "SrcBegin" if "SrcBegin" in fnames else (
            "DstBegin" if "DstBegin" in fnames else None)
        end = "SrcEnd" if "SrcEnd" in fnames else (
            "DstEnd" if "DstEnd" in fnames else None)
        size = "uimm" if "uimm" in fnames else None
        if end and size:
            # FRET.STK has no DstBegin field: its range always starts at ra.
            return [{"kind": "F", "field": idx(size),
                     "field2": idx(begin) if begin else 0,
                     "field3": idx(end),
                     "signed": 0, "width": width_of(size), "scale": 3}]

    return descs


def emit_header(out: Path) -> None:
    # REUSE-IgnoreStart
    out.write_text(
        """/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Generated by gen_linx_binutils.py.  Do not edit.  */
#ifndef LINX_OPCODE_H
#define LINX_OPCODE_H

#include <stdint.h>

#define LINX_MAX_INSN_BYTES 8
#define LINX_MAX_ASM_OPERANDS 8

struct linx_field_piece
{
  unsigned char lsb;
  unsigned char width;
};

struct linx_field
{
  const char *name;
  unsigned char npieces;
  struct linx_field_piece pieces[4];
  signed char is_signed;
};

struct linx_opcode
{
  const char *mnemonic;
  const char *keyword;		/* DIRECT/COND/FALL/RET/IND/CALL, or "" */
  const char *asm_template;
  unsigned short length_bits;
  unsigned int group;
  uint64_t mask;
  uint64_t match;
  unsigned char nfields;
  unsigned int field_base;
  unsigned char ndisp;
  unsigned int disp_base;
  unsigned char suffix_kind;	/* 0 none, 1 .T, 2 f2f, 3 f2u, 4 s2f, 5 s2u, 6 model */
  unsigned short suffix_field;
  unsigned short suffix_field2;
};

/* One printed operand of a disassembly form.  FIELD indexes linx_fields.  */
struct linx_disp_op
{
  char kind;			/* R source reg, D dest reg, I/U imm, M memory,
				   T control-flow target, S raw selector,
				   F FENTRY/FRET range.  */
  unsigned short field;		/* primary field (base reg or value) */
  unsigned short field2;	/* secondary field (memory displacement) */
  unsigned short field3;	/* third field (upper end of a range) */
  unsigned short field4;	/* fourth field (SrcRType modifier) */
  unsigned char is_signed;
  unsigned char width;
  unsigned char scale;		/* left shift applied before printing */
  unsigned char aux;		/* extra shift/selector for vector memory */
};

struct linx_asm_form
{
  const char *mnemonic;
  const char *keyword;
  unsigned short length_bits;
  uint64_t mask;
  uint64_t match;
  const char *operands[LINX_MAX_ASM_OPERANDS];
  unsigned char noperands;
  unsigned int opcode;
};

extern const struct linx_opcode linx_opcodes[];
extern const struct linx_field linx_fields[];
extern const unsigned int linx_num_opcodes;
extern const struct linx_disp_op linx_disp_ops[];
extern const struct linx_asm_form linx_asm_forms[];
extern const unsigned int linx_num_asm_forms;

/* Named selector helpers (shared by gas and the disassembler).  */
const char *linx_datatype_name (unsigned int v);
int linx_datatype_value (const char *name);
const char *linx_layout_name (unsigned int v);
int linx_layout_value (const char *name);
const char *linx_pad_name (unsigned int v);
int linx_pad_value (const char *name);
const char *linx_ssr_name (unsigned int v);
int linx_ssr_value (const char *name);
const char *linx_tileop_name (unsigned int selector);
int linx_tileop_value (const char *name);
char linx_tileop_engine (unsigned int selector);

#endif /* LINX_OPCODE_H */
""",
        encoding="utf-8",
    )


def emit_note_header(out: Path, release: str, abi: str, projection: str) -> None:
    payload = (
        '{"encoding_abi":"%s","encoding_projection_sha256":"%s",'
        '"release":"%s"}' % (abi, projection, release)
    )
    escaped = payload.replace("\\", "\\\\").replace('"', '\\"')
    out.write_text(
        "/* SPDX-License-Identifier: GPL-3.0-or-later */\n"
        "/* Generated by gen_linx_binutils.py.  Do not edit.  */\n"
        "#ifndef LINX_NOTE_H\n"
        "#define LINX_NOTE_H\n\n"
        "#define LINX_PTO_ISA_IDENTITY_JSON \\\n"
        f'  "{escaped}"\n\n'
        "#endif\n",
        encoding="utf-8",
    )
    # REUSE-IgnoreEnd


def suffix_info(item: dict, field_index: dict[str, int]) -> tuple[int, int, int]:
    asm = item["asm"]
    mn = item["mnemonic"].upper()
    if ".{T}" in asm and "SrcType" in field_index:
        return 1, field_index["SrcType"], 0
    if ".{srcT2dstT}" in asm and "SrcType" in field_index and "DstType" in field_index:
        if mn.startswith("FCVTZ"):
            kind = 3
        elif mn == "UCVTF":
            kind = 7
        elif mn == "SCVTF":
            kind = 4
        else:
            kind = 2
        return kind, field_index["SrcType"], field_index["DstType"]
    if ".{st2dt}" in asm and "SrcType" in field_index and "DstType" in field_index:
        if mn == "V.ICVT":
            kind = 5
        elif mn == "V.ICVTF":
            kind = 4
        elif mn == "V.FCVTI":
            kind = 3
        else:
            kind = 2
        return kind, field_index["SrcType"], field_index["DstType"]
    if "{.l1,.l2,.l3}" in asm and "model" in field_index:
        return 6, field_index["model"], 0
    return 0, 0, 0


def emit_opc(data: dict, out: Path) -> dict[str, int]:
    insns = data["instructions"]
    groups = sorted({i.get("group", "?") for i in insns})
    gidx = {g: n for n, g in enumerate(groups)}

    field_rows: list[str] = []
    disp_rows: list[str] = []
    rows: list[str] = []
    uid_row: dict[str, int] = {}
    uid_first_row: dict[str, int] = {}

    def keyword_of(asm: str) -> str:
        for kw in ("DIRECT", "COND", "FALL", "RET", "IND", "CALL"):
            if re.search(r"(^|\s)" + kw + r"([,<\s]|$)", asm):
                return kw
        return ""

    for item in insns:
        mask, match, fields = part_info(item)
        base = len(field_rows)
        for f in fields:
            pieces = [(p["insn_lsb"], p["width"]) for p in f["pieces"]]
            while len(pieces) < 4:
                pieces.append((0, 0))
            sgn = -1 if f["signed"] is None else int(bool(f["signed"]))
            field_rows.append(
                '  {{"{name}", {np}, {{{{{p0}, {w0}}}, {{{p1}, {w1}}}, {{{p2}, {w2}}}, {{{p3}, {w3}}}}}, {sgn}}},'.format(
                    name=f["name"], np=len(f["pieces"]),
                    p0=pieces[0][0], w0=pieces[0][1],
                    p1=pieces[1][0], w1=pieces[1][1],
                    p2=pieces[2][0], w2=pieces[2][1],
                    p3=pieces[3][0], w3=pieces[3][1], sgn=sgn,
                )
            )
        field_index = {f["name"]: base + n for n, f in enumerate(fields)}
        suffix_kind, suffix_field, suffix_field2 = suffix_info(item, field_index)
        descs = describe_operands(item, fields, base, field_index)
        dbase = len(disp_rows)
        for d in descs:
            disp_rows.append(
                "  {{'{k}', {f}, {f2}, {f3}, {f4}, {s}, {w}, {sc}, {aux}}},".format(
                    k=d["kind"], f=d["field"], f2=d["field2"],
                    f3=d.get("field3", 0), f4=d.get("field4", 0),
                    s=d["signed"], w=d["width"], sc=d["scale"],
                    aux=d.get("aux", 0)))
        kw = keyword_of(item["asm"])
        prim_key = "%s:%s" % (item["mnemonic"], kw) if kw else ""
        if prim_key.upper() in ENCODING_OVERRIDES:
            mask, match, _l = ENCODING_OVERRIDES[prim_key.upper()]
        variants = [(kw, mask, match, len(descs))]

        # `C.BSTART.STD {FALL, IND, RET}` etc. list several keywords in one
        # catalog form; expand to one opcode row per keyword using the
        # explicit encodings captured in ENCODING_OVERRIDES.  A single
        # keyword (e.g. `L.BSTART.STD COND, label`) already has its own
        # complete encoding in the JSON and must not be expanded again.
        kw_count = sum(
            1 for other in ("FALL", "IND", "RET", "DIRECT", "COND", "CALL")
            if re.search(r"(^|[\s{])" + other + r"([,<}\s]|$)", item["asm"]))
        if kw and kw_count > 1:
            expanded = []
            for other in ("FALL", "IND", "RET", "DIRECT", "COND", "CALL"):
                k2 = "%s:%s" % (item["mnemonic"], other)
                if k2.upper() in ENCODING_OVERRIDES:
                    m2, v2, _l2 = ENCODING_OVERRIDES[k2.upper()]
                    expanded.append((other, m2, v2, len(descs)))
            if expanded:
                variants = expanded

        for vkw, vmask, vmatch, nd in variants:
            if item["uid"] not in uid_first_row:
                uid_first_row[item["uid"]] = len(rows)
            rows.append(
                '  {{"{mn}", "{kw}", 0, {len}, {grp}, 0x{mask:016x}U, 0x{match:016x}U, {nf}, {base}, {nd}, {db}, {sk}, {sf}, {sf2}}},'.format(
                    # The catalog writes the 48-bit fused call as
                    # `HL.BSTART CALL`; the assembly/disassembly spelling
                    # uses a dot like every other mnemonic.
                    mn=item["mnemonic"].lower().replace(" ", "."), kw=vkw.lower(),
                    len=item["length_bits"],
                    grp=gidx[item.get("group", "?")],
                    mask=vmask, match=vmatch, nf=len(fields), base=base,
                    nd=nd, db=dbase,
                    sk=suffix_kind, sf=suffix_field, sf2=suffix_field2,
                )
            )

    # REUSE-IgnoreStart
    text = [
        "/* SPDX-License-Identifier: GPL-3.0-or-later */",
        "/* Generated by gen_linx_binutils.py.  Do not edit.  */",
        '#include "opcode/linx.h"',
        "#include <ctype.h>",
        "#include <stdbool.h>",
        "#include <stdlib.h>",
        "#include <string.h>",
        "#include <strings.h>",
        "",
        "const struct linx_field linx_fields[] = {",
        *field_rows,
        "};",
        "",
        "const struct linx_disp_op linx_disp_ops[] = {",
        *disp_rows,
        "};",
        "",
        "const struct linx_opcode linx_opcodes[] = {",
        *rows,
        "};",
        "",
        f"const unsigned int linx_num_opcodes = {len(rows)};",
        "",
        emit_lookup_helpers(),
    ]
    out.write_text("\n".join(text), encoding="utf-8")

    return dict(uid_first_row)


def emit_dis(out: Path) -> None:
    """生成表驱动反汇编器，打印助记符 + 操作数。"""
    out.write_text(
        """/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Generated by gen_linx_binutils.py.  Do not edit.  */
#include "sysdep.h"
#include "disassemble.h"
#include "opcode/linx.h"
#include "linx-dis.h"

static unsigned int
popcount64 (uint64_t v)
{
  unsigned int n = 0;
  while (v)
    {
      v &= v - 1;
      n++;
    }
  return n;
}

static const char *
linx_register_name (unsigned int num)
{
  static const char *const names[] = {
    "zero", "sp", "a0", "a1", "a2", "a3", "a4", "a5",
    "a6", "a7", "ra", "s0", "s1", "s2", "s3", "s4",
    "s5", "s6", "s7", "s8", "x0", "x1", "x2", "x3",
    "t#1", "t#2", "t#3", "t#4", "u#1", "u#2", "u#3", "u#4"
  };
  unsigned int n = sizeof (names) / sizeof (names[0]);

  return num < n ? names[num] : "?";
}

/* Source-register transform suffix from the SrcRType selector.  */
static const char *
linx_src_modifier (unsigned int v)
{
  switch (v)
    {
    case 0: return ".sw";
    case 1: return ".uw";
    case 2: return ".neg";
    default: return "";
    }
}

/* HL.PRF's two-bit source type uses 0=plain, 1=.sw, 2=.uw.  */
static const char *
linx_src_modifier_for (const struct linx_opcode *op, unsigned int v)
{
  if (strncasecmp (op->mnemonic, "hl.prf", 6) == 0)
    {
      switch (v)
	{
	case 1: return ".sw";
	case 2: return ".uw";
	default: return "";
	}
    }
  return linx_src_modifier (v);
}

/* Floating-point / integer conversion type names used in mnemonic suffixes.  */
static void
linx_print_type (struct disassemble_info *info, unsigned int v, char kind)
{
  if (v < 4)
    {
      static const char letters[] = "dwhb";
      (*info->fprintf_func) (info->stream, "%c%c", kind, letters[v]);
    }
  else
    (*info->fprintf_func) (info->stream, "dt%u", v);
}

static const char *
linx_model_name (unsigned int v)
{
  switch (v)
    {
    case 0: return "l1";
    case 1: return "l2";
    case 2: return "l3";
    case 3: return "m3";
    case 4: return "m4";
    default: return "m?";
    }
}

/* Assemble a (possibly split) field value, least-significant piece first.  */
static uint64_t
linx_field_value (uint64_t word, const struct linx_field *f,
		  unsigned int *nbits)
{
  uint64_t raw = 0;
  unsigned int shift = 0;
  unsigned int i;

  for (i = 0; i < f->npieces; i++)
    {
      unsigned int lsb = f->pieces[i].lsb;
      unsigned int width = f->pieces[i].width;
      uint64_t mask;

      if (width == 0)
	continue;
      mask = (width >= 64 ? ~(uint64_t) 0 : (((uint64_t) 1 << width) - 1));
      raw |= ((word >> lsb) & mask) << shift;
      shift += width;
    }
  if (nbits)
    *nbits = shift;
  return raw;
}

static const struct linx_field *
linx_op_field (const struct linx_opcode *op, const char *name)
{
  unsigned int i;
  for (i = 0; i < op->nfields; i++)
    if (strcmp (linx_fields[op->field_base + i].name, name) == 0)
      return &linx_fields[op->field_base + i];
  return 0;
}

static int
linx_op_has_field (const struct linx_opcode *op, const char *name)
{
  return linx_op_field (op, name) != 0;
}

static uint64_t
linx_op_field_value (const struct linx_opcode *op, uint64_t word,
		     const char *name)
{
  const struct linx_field *f = linx_op_field (op, name);
  return f ? linx_field_value (word, f, 0) : 0;
}

static unsigned int
linx_pe_mask (unsigned int mode)
{
  static const unsigned int masks[8] = {
    0u, 8u, 4u, 2u, 1u, 12u, 14u, 15u
  };
  return masks[mode & 7u];
}

static void
linx_format_pe_mask (char *buf, unsigned int mode)
{
  unsigned int m = linx_pe_mask (mode);
  int i;
  for (i = 0; i < 4; i++)
    buf[i] = ((m >> (3 - i)) & 1u) ? '1' : '0';
  buf[4] = '\\0';
}

static void
linx_print_tile_size (struct disassemble_info *info, unsigned int code)
{
  uint64_t bytes = (uint64_t) 1 << (code + 6u);
  if (bytes >= 1024u)
    (*info->fprintf_func) (info->stream, "%lluKB",
			   (unsigned long long) (bytes / 1024u));
  else
    (*info->fprintf_func) (info->stream, "%lluB",
			   (unsigned long long) bytes);
}

static void
linx_print_tile_ref (struct disassemble_info *info, unsigned int id)
{
  static const char hands[] = "tumn";
  unsigned int hand = (id >> 4) & 3u;
  unsigned int depth = id & 0xfu;
  (*info->fprintf_func) (info->stream, "%c#%u", hands[hand], depth + 1u);
}

static int
linx_print_special_op (const struct linx_opcode *op, uint64_t word,
		       struct disassemble_info *info)
{
  const char *mn = op->mnemonic;

  if (strcmp (mn, "b.datr") == 0)
    {
      unsigned int layout = (unsigned) linx_op_field_value (op, word, "Layout");
      unsigned int dtype = (unsigned) linx_op_field_value (op, word, "DataType");
      unsigned int pad = (unsigned) linx_op_field_value (op, word, "PadValueOrByteId");
      unsigned int cmode = (unsigned) linx_op_field_value (op, word, "CMode");
      unsigned int rmode = (unsigned) linx_op_field_value (op, word, "RMode");
      unsigned int sat = (unsigned) linx_op_field_value (op, word, "Sat");
      unsigned int canon = (unsigned) linx_op_field_value (op, word, "Canonicalize");
      const char *ln = linx_layout_name (layout);
      const char *dn = linx_datatype_name (dtype);
      const char *pn = linx_pad_name (pad);

      (*info->fprintf_func) (info->stream, "b.datr\\t");
      if (ln)
	(*info->fprintf_func) (info->stream, "%s", ln);
      else
	(*info->fprintf_func) (info->stream, "Layout%u", layout);
      (*info->fprintf_func) (info->stream, ", ");
      if (dn)
	(*info->fprintf_func) (info->stream, "%s", dn);
      else
	(*info->fprintf_func) (info->stream, "DT%u", dtype);
      (*info->fprintf_func) (info->stream, ", ");
      if (pn)
	(*info->fprintf_func) (info->stream, "%s", pn);
      else
	(*info->fprintf_func) (info->stream, "Pad%u", pad);
      (*info->fprintf_func) (info->stream, ", cmode%u, rmode%u", cmode, rmode);
      if (sat)
	(*info->fprintf_func) (info->stream, ", sat");
      if (canon)
	(*info->fprintf_func) (info->stream, ", canonicalize");
      return 1;
    }

  if (strcmp (mn, "b.hint") == 0)
    {
      if (linx_op_has_field (op, "B/E"))
	{
	  unsigned int begin = (unsigned) linx_op_field_value (op, word, "B/E");
	  (*info->fprintf_func) (info->stream, "b.hint\\ttrace.%s",
				 begin ? "begin" : "end");
	}
      else
	{
	  unsigned int likely = (unsigned) linx_op_field_value (op, word, "L/UL");
	  unsigned int temp = (unsigned) linx_op_field_value (op, word, "temp");
	  unsigned int prefetch = (unsigned) linx_op_field_value (op, word, "prefetch_size");
	  static const char *const temps[] = {"hot", "warm", "cool", "none"};
	  (*info->fprintf_func) (info->stream,
				 "b.hint\\t{br.%s, temp.%s, %u}",
				 likely ? "likely" : "unlikely",
				 temps[temp & 3u], prefetch);
	}
      return 1;
    }

  if (strcmp (mn, "b.ior") == 0)
    {
      unsigned int s0 = (unsigned) linx_op_field_value (op, word, "RegSrc0");
      unsigned int s1 = (unsigned) linx_op_field_value (op, word, "RegSrc1");
      unsigned int s2 = (unsigned) linx_op_field_value (op, word, "RegSrc2");
      unsigned int d = (unsigned) linx_op_field_value (op, word, "RegDst");
      (*info->fprintf_func) (info->stream, "b.ior\\t[%s, %s, %s], ->%s",
			     linx_register_name (s0),
			     linx_register_name (s1),
			     linx_register_name (s2),
			     linx_register_name (d));
      return 1;
    }

  if (strcmp (mn, "b.ios") == 0)
    {
      unsigned int pemode = (unsigned) linx_op_field_value (op, word, "PEMode");
      unsigned int tid = (unsigned) linx_op_field_value (op, word, "SharedTileID");
      unsigned int size = (unsigned) linx_op_field_value (op, word, "SizeCode");
      char mask[5];
      linx_format_pe_mask (mask, pemode);
      if (size == 0)
	(*info->fprintf_func) (info->stream,
			       "b.ios\\ts%u, mask=%s", tid, mask);
      else
	{
	  (*info->fprintf_func) (info->stream,
				 "b.ios\\tmask=%s, ->s%u<", mask, tid);
	  linx_print_tile_size (info, size);
	  (*info->fprintf_func) (info->stream, ">");
	}
      return 1;
    }

  if (strcmp (mn, "b.iot") == 0)
    {
      unsigned int pemode = (unsigned) linx_op_field_value (op, word, "PEMode");
      unsigned int lflag = (unsigned) linx_op_field_value (op, word, "L");
      char mask[5];
      int first = 1;
      linx_format_pe_mask (mask, pemode);
      (*info->fprintf_func) (info->stream, "b.iot\\t");
      if (linx_op_has_field (op, "SrcTile0"))
	{
	  linx_print_tile_ref (info,
			       (unsigned) linx_op_field_value (op, word, "SrcTile0"));
	  first = 0;
	}
      if (linx_op_has_field (op, "SrcTile1"))
	{
	  if (!first)
	    (*info->fprintf_func) (info->stream, ", ");
	  linx_print_tile_ref (info,
			       (unsigned) linx_op_field_value (op, word, "SrcTile1"));
	  first = 0;
	}
      if (!first)
	(*info->fprintf_func) (info->stream, ", ");
      (*info->fprintf_func) (info->stream, "mask=%s", mask);
      if (lflag)
	(*info->fprintf_func) (info->stream, ", last");
      if (linx_op_has_field (op, "DstTile"))
	{
	  static const char kinds[] = "tumn";
	  unsigned int dst = (unsigned) linx_op_field_value (op, word, "DstTile");
	  unsigned int size = (unsigned) linx_op_field_value (op, word, "SizeCode");
	  (*info->fprintf_func) (info->stream, ", ->%c<",
				 kinds[dst & 3u]);
	  linx_print_tile_size (info, size);
	  (*info->fprintf_func) (info->stream, ">");
	}
      return 1;
    }

  if (strcmp (mn, "hl.qmt") == 0)
    {
      unsigned int e = (unsigned) linx_op_field_value (op, word, "e");
      unsigned int i = (unsigned) linx_op_field_value (op, word, "i");
      unsigned int r = (unsigned) linx_op_field_value (op, word, "r");
      unsigned int s = (unsigned) linx_op_field_value (op, word, "s");
      unsigned int srcL = (unsigned) linx_op_field_value (op, word, "SrcL");
      unsigned int srcR = (unsigned) linx_op_field_value (op, word, "SrcR");
      unsigned int dst = (unsigned) linx_op_field_value (op, word, "RegDst");
      (*info->fprintf_func) (info->stream, "hl.qmt");
      if (e || i || r || s)
	{
	  (*info->fprintf_func) (info->stream, ".");
	  if (i)
	    (*info->fprintf_func) (info->stream, "i");
	  if (e)
	    (*info->fprintf_func) (info->stream, "e");
	  if (s)
	    (*info->fprintf_func) (info->stream, "s");
	  if (r)
	    (*info->fprintf_func) (info->stream, "r");
	}
      (*info->fprintf_func) (info->stream, "\\t%s", linx_register_name (srcL));
      if (i)
	(*info->fprintf_func) (info->stream, ", %s", linx_register_name (srcR));
      (*info->fprintf_func) (info->stream, ", ->%s", linx_register_name (dst));
      return 1;
    }

  if (strcmp (mn, "bstart.tepl") == 0)
    {
      unsigned int mode = (unsigned) linx_op_field_value (op, word, "Mode");
      unsigned int func = (unsigned) linx_op_field_value (op, word, "Function");
      unsigned int dtype = (unsigned) linx_op_field_value (op, word, "DataType");
      unsigned int selector = (mode << 5) | func;
      const char *opname = linx_tileop_name (selector);
      char eng = linx_tileop_engine (selector);
      const char *dn = linx_datatype_name (dtype);
      if (opname && (eng == 'V' || eng == 'S'))
	{
	  (*info->fprintf_func) (info->stream, "bstart.%s\\t%s, ",
				 eng == 'V' ? "vec" : "sfu", opname);
	}
      else
	(*info->fprintf_func) (info->stream, "bstart.tepl\\t%u, %u, ",
			       mode, func);
      if (dn)
	(*info->fprintf_func) (info->stream, "%s", dn);
      else
	(*info->fprintf_func) (info->stream, "DT%u", dtype);
      return 1;
    }

  return 0;
}

int
print_insn_linx (bfd_vma memaddr, struct disassemble_info *info)
{
  bfd_byte buffer[LINX_MAX_INSN_BYTES];
  unsigned int i, len;
  int status;
  unsigned int best = linx_num_opcodes;
  unsigned int best_len = 0;

  memset (buffer, 0, sizeof (buffer));

  /* Print up to a full long instruction per line (the default is 4
     octets, which splits 48/64-bit forms).  */
  info->bytes_per_line = LINX_MAX_INSN_BYTES;

  /* Longest form first, like LLVM's disassembler: encodings overlap across
     lengths (a 48-bit `hl.bstart.call` starts with bytes that also match a
     32-bit `bstart direct`), and the wider form is the intended reading.
     A read that runs past the end falls through to the shorter lengths, so
     a trailing partial instruction still decodes; among equally-sized
     matches the most specific mask wins.  */
  for (len = 8; len >= 2; len -= 2)
    {
      uint64_t word = 0;
      unsigned int best_bits = 0;

      status = info->read_memory_func (memaddr, buffer, len, info);
      if (status != 0)
	continue;

      for (i = 0; i < len; i++)
	word |= ((uint64_t) buffer[i]) << (8 * i);

      for (i = 0; i < linx_num_opcodes; i++)
	{
	  const struct linx_opcode *op = &linx_opcodes[i];
	  unsigned int bits;

	  if ((op->length_bits / 8) != len)
	    continue;
	  if ((word & op->mask) != op->match)
	    continue;
	  bits = popcount64 (op->mask);
	  if (best == linx_num_opcodes || bits > best_bits)
	    {
	      best = i;
	      best_len = len;
	      best_bits = bits;
	    }
	}
      if (best != linx_num_opcodes)
	break;
    }

  if (best == linx_num_opcodes)
    {
      if (info->read_memory_func (memaddr, buffer, 1, info) != 0)
	{
	  info->memory_error_func (1, memaddr, info);
	  return -1;
	}
      (*info->fprintf_func) (info->stream, ".byte 0x%02x", buffer[0]);
      return 1;
    }

  {
    const struct linx_opcode *op = &linx_opcodes[best];
    uint64_t word = 0;
    unsigned int k;

    for (i = 0; i < best_len; i++)
      word |= ((uint64_t) buffer[i]) << (8 * i);

    if (linx_print_special_op (op, word, info))
      return best_len;

    (*info->fprintf_func) (info->stream, "%s", op->mnemonic);
    /* Atomic ordering qualifiers are part of the mnemonic.  */
    if ((strncasecmp (op->mnemonic, "lr.", 3) == 0
	 || strncasecmp (op->mnemonic, "sc.", 3) == 0
	 || strncasecmp (op->mnemonic, "swap", 4) == 0
	 || strncasecmp (op->mnemonic, "cas", 3) == 0)
	&& (word & ((uint64_t) 7 << 25)) != 0)
      {
	const char *suf = NULL;
	unsigned int aq = (word >> 26) & 1;
	unsigned int rl = (word >> 25) & 1;
	unsigned int fr = (word >> 27) & 1;

	if (aq && rl && fr)
	  suf = ".aqrlf";
	else if (aq && rl)
	  suf = ".aqrl";
	else if (aq && fr)
	  suf = ".aqf";
	else if (rl && fr)
	  suf = ".rlf";
	else if (aq)
	  suf = ".aq";
	else if (rl)
	  suf = ".rl";
	else
	  suf = ".f";
	(*info->fprintf_func) (info->stream, "%s", suf);
      }
    if (op->suffix_kind)
      {
	uint64_t sv1 = linx_field_value (word,
					 &linx_fields[op->suffix_field], NULL);
	uint64_t sv2 = op->suffix_field2
	  ? linx_field_value (word, &linx_fields[op->suffix_field2], NULL) : 0;

	(*info->fprintf_func) (info->stream, ".");
	if (op->suffix_kind == 1)
	  linx_print_type (info, (unsigned) sv1, 'f');
	else if (op->suffix_kind == 2)
	  {
	    linx_print_type (info, (unsigned) sv1, 'f');
	    (*info->fprintf_func) (info->stream, "2");
	    linx_print_type (info, (unsigned) sv2, 'f');
	  }
	else if (op->suffix_kind == 3)
	  {
	    linx_print_type (info, (unsigned) sv1, 'f');
	    (*info->fprintf_func) (info->stream, "2");
	    linx_print_type (info, (unsigned) sv2, 'u');
	  }
	else if (op->suffix_kind == 4)
	  {
	    linx_print_type (info, (unsigned) sv1, 's');
	    (*info->fprintf_func) (info->stream, "2");
	    linx_print_type (info, (unsigned) sv2, 'f');
	  }
	else if (op->suffix_kind == 5)
	  {
	    linx_print_type (info, (unsigned) sv1, 's');
	    (*info->fprintf_func) (info->stream, "2");
	    linx_print_type (info, (unsigned) sv2, 'u');
	  }
	else if (op->suffix_kind == 6)
	  (*info->fprintf_func) (info->stream, "%s",
				 linx_model_name ((unsigned) sv1));
	else if (op->suffix_kind == 7)
	  {
	    linx_print_type (info, (unsigned) sv1, 'u');
	    (*info->fprintf_func) (info->stream, "2");
	    linx_print_type (info, (unsigned) sv2, 'f');
	  }
      }
    if (op->keyword && op->keyword[0]
	&& (strcmp (op->keyword, "fall") != 0
	    || strncasecmp (op->mnemonic, "l.bstart", 8) == 0))
      (*info->fprintf_func) (info->stream, " %s", op->keyword);

    for (k = 0; k < op->ndisp; k++)
      {
	const struct linx_disp_op *d = &linx_disp_ops[op->disp_base + k];
	const struct linx_field *f = &linx_fields[d->field];
	unsigned int nbits = 0;
	uint64_t raw = linx_field_value (word, f, &nbits);
	int64_t value = (int64_t) raw;

	if (d->is_signed && nbits > 0 && nbits < 64
	    && (raw & ((uint64_t) 1 << (nbits - 1))))
	  value = (int64_t) (raw | (~(uint64_t) 0 << nbits));
	if (d->scale)
	  value <<= d->scale;

	(*info->fprintf_func) (info->stream, "%s", k == 0 ? "\t" : ", ");

	switch (d->kind)
	  {
	  case 'R':
	    {
	      (*info->fprintf_func) (info->stream, "%s",
				     linx_register_name ((unsigned) raw));
	      if (d->field4)
		{
		  uint64_t ty = linx_field_value (word,
						  &linx_fields[d->field4], NULL);

		  (*info->fprintf_func) (info->stream, "%s",
					 linx_src_modifier_for (op, (unsigned) ty));
		}
	      /* Scalar ALU forms carry an element shift on SrcR.  */
	      if (d->field2 && linx_fields[d->field2].name[0] == 's'
		  && strcmp (linx_fields[d->field2].name, "shamt") == 0)
		{
		  uint64_t sh = linx_field_value (word,
						  &linx_fields[d->field2], NULL);

		  if (sh)
		    (*info->fprintf_func) (info->stream, "<<%llu",
					   (unsigned long long) sh);
		}
	      break;
	    }
	  case 'D':
	    /* Destination encodings 30/31 are queue pushes (`->u`/`->t`).  */
	    if (raw == 31)
	      (*info->fprintf_func) (info->stream, "->t");
	    else if (raw == 30)
	      (*info->fprintf_func) (info->stream, "->u");
	    else
	      (*info->fprintf_func) (info->stream, "->%s",
				     linx_register_name ((unsigned) raw));
	    break;
	  case 'd':
	    (*info->fprintf_func) (info->stream, "%s",
				   linx_register_name ((unsigned) raw));
	    break;
	  case 'T':
	    /* Halfword-scaled delta from the header's own address.  */
	    (*info->fprintf_func) (info->stream, "0x%llx",
				   (unsigned long long) (memaddr + value));
	    break;
	  case 'Q':
	    /* Fused-call return target: the uimm5 field is relative to the
	       instruction end minus two bytes (P+2 for 32-bit, P+4 for
	       48-bit), matching LLVM's `HL.BSTART.CALL` printing.  */
	    (*info->fprintf_func) (info->stream, "0x%llx",
				   (unsigned long long) (memaddr + best_len - 2
							 + value));
	    break;
	  case 'a':
	    /* The implicit link destination of a fused call.  */
	    (*info->fprintf_func) (info->stream, "->ra");
	    break;
	  case 'F':
	    {
	      uint64_t lo = d->field2
		? linx_field_value (word, &linx_fields[d->field2], NULL)
		: 10u;
	      uint64_t hi = linx_field_value (word, &linx_fields[d->field3], NULL);
	      (*info->fprintf_func) (info->stream, "[%s ~ %s], sp!, %llu",
				     linx_register_name ((unsigned) lo),
				     linx_register_name ((unsigned) hi),
				     (unsigned long long) value);
	      break;
	    }
	  case 'q':
	    (*info->fprintf_func) (info->stream, "%s",
				   d->field == 31 ? "->t" : "->u");
	    break;
	  case 'N':
	    (*info->fprintf_func) (info->stream, "t#%u", d->scale);
	    break;
	  case 'l':
	    (*info->fprintf_func) (info->stream, "->lb%u",
				   (unsigned) raw);
	    break;
	  case 'L':
	    if (d->width)
	      {
		/* List operand: `[r0, r1, r2]`.  */
		unsigned int j;
		(*info->fprintf_func) (info->stream, "[");
		for (j = 0; j < d->scale; j++)
		  {
		    uint64_t rv = linx_field_value (word,
						    &linx_fields[d->field + j],
						    NULL);
		    if (j)
		      (*info->fprintf_func) (info->stream, ", ");
		    (*info->fprintf_func) (info->stream, "%s",
					   linx_register_name ((unsigned) rv));
		  }
		(*info->fprintf_func) (info->stream, "]");
	      }
	    else
	      (*info->fprintf_func) (info->stream, "->lb%u", d->scale);
	    break;
	  case 'X':
	    {
	      uint64_t idx = linx_field_value (word, &linx_fields[d->field2],
					       NULL);
	      uint64_t shf = d->field3
		? linx_field_value (word, &linx_fields[d->field3], NULL) : 0;
	      const char *mod = "";

	      if (d->field4)
		{
		  uint64_t ty = linx_field_value (word,
						  &linx_fields[d->field4], NULL);

		  mod = linx_src_modifier_for (op, (unsigned) ty);
		}
	      if (shf)
		(*info->fprintf_func) (info->stream, "[%s, %s%s<<%llu]",
				       linx_register_name ((unsigned) raw),
				       linx_register_name ((unsigned) idx), mod,
				       (unsigned long long) shf);
	      else if (d->scale)
		(*info->fprintf_func) (info->stream, "[%s, %s%s<<%u]",
				       linx_register_name ((unsigned) raw),
				       linx_register_name ((unsigned) idx), mod,
				       d->scale);
	      else
		(*info->fprintf_func) (info->stream, "[%s, %s%s]",
				       linx_register_name ((unsigned) raw),
				       linx_register_name ((unsigned) idx), mod);
	      break;
	    }
	  case 'E':
	    break;
	  case 'C':
	    {
	      uint64_t lo = linx_field_value (word, &linx_fields[d->field], NULL);
	      uint64_t hi = linx_field_value (word, &linx_fields[d->field2], NULL);
	      uint64_t cv = lo | (hi << d->scale);

	      (*info->fprintf_func) (info->stream, "%llu",
				     (unsigned long long) cv);
	      break;
	    }
	  case 'V':
	  case 'W':
	    {
	      uint64_t base = linx_field_value (word,
						&linx_fields[d->field], NULL);
	      uint64_t iv = linx_field_value (word,
					      &linx_fields[d->field2], NULL);
	      uint64_t sh = 0;
	      int64_t ival = (int64_t) iv;
	      unsigned int ibits = 0;

	      if (d->field3)
		sh = linx_field_value (word, &linx_fields[d->field3], NULL);
	      if (d->kind == 'W')
		{
		  const struct linx_field *df = &linx_fields[d->field2];
		  ibits = 0;
		  iv = linx_field_value (word, df, &ibits);
		  ival = (int64_t) iv;
		  if (d->is_signed && ibits > 0 && ibits < 64
		      && (iv & ((uint64_t) 1 << (ibits - 1))))
		    ival = (int64_t) (iv | (~(uint64_t) 0 << ibits));
		}
	      (*info->fprintf_func) (info->stream, "[%s, lc0",
				     linx_register_name ((unsigned) base));
	      if (d->scale)
		(*info->fprintf_func) (info->stream, "<<%u", d->scale);
	      if (d->kind == 'V')
		{
		  unsigned int shift = d->aux + (unsigned int) sh;

		  (*info->fprintf_func) (info->stream, ", %s",
					 linx_register_name ((unsigned) iv));
		  if (shift)
		    (*info->fprintf_func) (info->stream, "<<%u", shift);
		}
	      else
		{
		  if (ival < 0)
		    (*info->fprintf_func) (info->stream, ", -%lld",
					   (long long) -ival);
		  else
		    (*info->fprintf_func) (info->stream, ", %lld",
					   (long long) ival);
		}
	      (*info->fprintf_func) (info->stream, "]");
	      break;
	    }
	  case 'b':
	    /* Bare `[reg]` addressing (atomics).  */
	    (*info->fprintf_func) (info->stream, "[%s, 0]",
				   linx_register_name ((unsigned) raw));
	    break;
	  case 'Y':
	    /* PC-relative access: the field holds the byte delta.  */
	    (*info->fprintf_func) (info->stream, "[0x%llx]",
				   (unsigned long long) (memaddr + value));
	    break;
	  case 'M':
	    {
	      uint64_t base = linx_field_value (word, &linx_fields[d->field], NULL);
	      int64_t disp = value;
	      unsigned int dbit = 0;

	      if (d->field2)
		{
		  const struct linx_field *df = &linx_fields[d->field2];
		  uint64_t draw = linx_field_value (word, df, &dbit);

		  disp = (int64_t) draw;
		  if (df->is_signed && dbit > 0 && dbit < 64
		      && (draw & ((uint64_t) 1 << (dbit - 1))))
		    disp = (int64_t) (draw | (~(uint64_t) 0 << dbit));
		  if (d->scale)
		    disp <<= d->scale;
		}
	      if (!d->field)
		{
		  (*info->fprintf_func) (info->stream, "0x%llx",
					 (unsigned long long) disp);
		  break;
		}
	      (*info->fprintf_func) (info->stream, "[%s, %lld]",
				     linx_register_name ((unsigned) base),
				     (long long) disp);
	      break;
	    }
	  case 'S':
	    {
	      const char *fname = linx_fields[d->field].name;
	      const char *nm = NULL;

	      if (strcmp (fname, "SSRID") == 0
		  || strcmp (fname, "SSR_ID") == 0)
		{
		  const char *sn = linx_ssr_name ((unsigned) raw);
		  if (sn)
		    (*info->fprintf_func) (info->stream, "%s", sn);
		  else
		    (*info->fprintf_func) (info->stream, "0x%x",
					   (unsigned) raw & 0xfffu);
		  break;
		}
	      if (strcmp (fname, "DataType") == 0)
		nm = linx_datatype_name ((unsigned) raw);
	      else if (strcmp (fname, "Mode") == 0
		       && (strncasecmp (op->mnemonic, "bstart.m", 8) == 0
			   || strncasecmp (op->mnemonic, "bstart.v", 8) == 0)
		       && raw == 0)
		nm = "VS8";
	      if (nm != NULL)
		(*info->fprintf_func) (info->stream, "%s", nm);
	      else
		(*info->fprintf_func) (info->stream, "%lld",
				       (long long) raw);
	      break;
	    }
	  default:
	    /* Immediates read best in decimal; targets stay hex.  */
	    if (value < 0)
	      (*info->fprintf_func) (info->stream, "-%lld",
				     (long long) -value);
	    else
	      (*info->fprintf_func) (info->stream, "%lld",
				     (long long) value);
	    break;
	  }
      }
  }

  return best_len;
}
""",
        encoding="utf-8",
    )
    (out.parent / "linx-dis.h").write_text(
        """/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef LINX_DIS_H
#define LINX_DIS_H
int print_insn_linx (bfd_vma, struct disassemble_info *);
#endif
""",
        encoding="utf-8",
    )
    # REUSE-IgnoreEnd


def _asm_keyword(asm: str) -> str:
    for kw in ("DIRECT", "COND", "FALL", "RET", "IND", "CALL"):
        if re.search(r"(^|\s)" + kw + r"([,<\s]|$)", asm):
            return kw
    return ""


def derive_asm_template(item: dict, fields: list[dict]) -> list[str] | None:
    """Synthesize a gas operand template from the catalog operands.

    Only simple, unambiguous forms are accepted; forms with selector
    symbols, optional/alternative operands, or fixed LB destinations need
    hand-written handling and are left for ASM_TEMPLATES.
    """
    fnames = [f["name"] for f in fields]
    descs = describe_operands(item, fields, 0,
                              {n: i for i, n in enumerate(fnames)})
    toks: list[str] = []
    for d in descs:
        kind = d["kind"]
        fidx = d.get("field", 0)
        name = fnames[fidx] if fidx < len(fnames) else ""
        if kind in ("R", "D", "d"):
            if not name:
                return None
            toks.append("R:" + name)
        elif kind in ("I", "U"):
            if not name:
                return None
            fld = fields[fidx] if fidx < len(fields) else {}
            toks.append(("I:" if fld.get("signed") else "U:") + name)
        elif kind == "T":
            if not name:
                return None
            toks.append("T:" + name)
        elif kind == "M":
            f2 = d.get("field2", 0)
            disp = fnames[f2] if f2 < len(fnames) else ""
            if not _is_imm_name(disp):
                return None
            toks.append(f"M:{name}:{disp}:{d.get('scale', 0)}")
        elif kind == "X":
            f2 = d.get("field2", 0)
            ireg = fnames[f2] if f2 < len(fnames) else ""
            f4 = d.get("field4", 0)
            ty = fnames[f4] if f4 < len(fnames) else ""
            toks.append(f"M2:{name}:{ireg}:{ty}")
        elif kind == "b":
            toks.append("B:" + name)
        elif kind == "Y":
            toks.append("Y:" + name)
        elif kind == "V":
            base = fnames[d["field"]] if d["field"] < len(fnames) else ""
            ix = fnames[d["field2"]] if d["field2"] < len(fnames) else ""
            sh = fnames[d["field3"]] if d.get("field3") and d["field3"] < len(fnames) else ""
            toks.append(f"V:{base}:{ix}:{sh}:{d.get('aux', 0)}")
        elif kind == "W":
            base = fnames[d["field"]] if d["field"] < len(fnames) else ""
            ix = fnames[d["field2"]] if d["field2"] < len(fnames) else ""
            toks.append(f"W:{base}:{ix}:{d.get('scale', 0)}")
        elif kind == "C":
            lo = fnames[d["field"]] if d["field"] < len(fnames) else ""
            hi = fnames[d["field2"]] if d["field2"] < len(fnames) else ""
            toks.append(f"C:{lo}:{hi}:{d.get('scale', 6)}")
        elif kind == "E":
            toks.append("N:empty")
        elif kind == "l":
            pass
        elif kind == "L":
            if d.get("width", 0):
                toks.append("L:")
        elif kind == "S":
            if not name:
                return None
            toks.append("U:" + name)
        elif kind in ("q", "a"):
            # Implicit destinations are accepted by gas as extra `->x`
            # operands; they do not occupy a template slot.
            pass
        else:
            return None
    return toks


def auto_asm_templates(data: dict) -> dict[str, list[str]]:
    """Build templates for catalog forms not covered by ASM_TEMPLATES."""
    curated = {k.upper() for k in ASM_TEMPLATES}
    auto: dict[str, list[str]] = {}
    for item in data["instructions"]:
        asm = item["asm"]
        mn_tok = asm.split(" ", 1)[0]
        has_suffix = any(x in asm for x in (
            ".{T}", ".{srcT2dstT}", ".{st2dt}", "{.l1,.l2,.l3}"))
        atomic_suffix = re.match(r"^([^<\s]+)<\.\{", mn_tok)
        local_suffix = re.match(r"^([^<\s]+)<\.local>$", mn_tok)
        opt_suffix = re.match(r"^([^<\s\[]+)\[\.\{.*\}\]$", mn_tok)
        if has_suffix:
            base_mn = re.split(r"\.\{|\{\.|\[\.\{", mn_tok, 1)[0]
            if "{" in base_mn or "<" in base_mn:
                continue
        elif atomic_suffix:
            base_mn = atomic_suffix.group(1)
        elif local_suffix:
            base_mn = local_suffix.group(1)
        elif opt_suffix:
            if item["mnemonic"] == "HL.QMT":
                continue
            base_mn = opt_suffix.group(1)
        else:
            if "{" in mn_tok or "<" in mn_tok:
                continue
        kw = _asm_keyword(asm)
        key = item["mnemonic"] + (":" + kw if kw else "")
        keyu = key.upper()
        if keyu in curated or keyu in auto:
            continue
        kws = [k for k in ("FALL", "IND", "RET", "DIRECT", "COND", "CALL")
               if re.search(r"(^|[\s{])" + k + r"([,<}\s]|$)", asm)]
        if len(kws) > 1:
            continue
        if any(x in asm for x in ("<gpr>", "|", "{FALL", "{IND", "{RET")):
            continue
        if "=" in asm and item["mnemonic"] not in ("ERCOV", "ESAVE",
                                                   "MSET", "MCOPY"):
            continue
        # Skip brace alternatives other than mnemonic suffix/modifier
        # lists, register modifiers and the destination `->{t,u,Rd}`.
        _chk = re.sub(r"<\.\{[^}]*\}>", "", asm)
        _chk = re.sub(r"<\{[^}]*\}>", "", _chk)
        _chk = re.sub(r"\{\.l1[^}]*\}", "", _chk)
        _chk = re.sub(r"\.\{[^}]*\}", "", _chk)
        _chk = re.sub(r"\[\.\{[^}]*\}\]", "", _chk)
        _chk = re.sub(r"->\{[^}]*\}", "", _chk)
        _chk = re.sub(r"\{->[^}]*\}", "", _chk)
        if "{" in _chk or "}" in _chk:
            continue
        if item["mnemonic"] == "B.HINT":
            continue
        # Symbolic selector placeholders (`<VS8, VS16>`) and paired
        # imml/imms immediates are printed differently by LLVM; leave them
        # for explicit handling rather than emitting a wrong template.
        placeholders = re.findall(r"(?<!<)<(?![<.])[A-Za-z][A-Za-z0-9_#]*", asm)
        if any(p.lstrip("<").lower() not in ("label", "lc0")
               and not re.fullmatch(r"T\d+", p.lstrip("<"), re.I)
               and not re.fullmatch(r"VS\d+", p.lstrip("<"), re.I)
               for p in placeholders):
            continue
        if item["mnemonic"] in ("FEXIT", "FENTRY", "FRET.STK", "FRET.RA"):
            continue
        mask, match, fields = part_info(item)
        fnames = [f["name"] for f in fields]
        toks = derive_asm_template(item, fields)
        if toks is None:
            continue
        if not toks:
            chunks = [c.strip() for c in _split_operands(asm) if c.strip()]
            if (item["mnemonic"] != "BSTART.GMOV"
                    and any(not all(t.upper() in _KEYWORDS
                                    for t in re.findall(r"[A-Za-z_][A-Za-z0-9_]*", c))
                            and "label" not in c.lower()
                            for c in chunks)):
                continue
        auto[keyu] = toks
    return auto


def emit_asm(out: Path, data: dict, uid_row: dict[str, int]) -> None:
    """生成 gas 使用的子集表。键可以是 `mnemonic:KEYWORD`。"""
    templates = dict(ASM_TEMPLATES)
    auto = auto_asm_templates(data)
    for key, tmpl in auto.items():
        # auto keys are upper-case; restore catalog spelling for pick().
        templates.setdefault(key, tmpl)
    by_mn: dict[str, list[dict]] = {}
    for item in data["instructions"]:
        by_mn.setdefault(item["mnemonic"], []).append(item)
    by_asm: dict[str, list[dict]] = {}
    for item in data["instructions"]:
        by_asm.setdefault(item["asm"], []).append(item)

    uid_fallback = {item["mnemonic"].lower(): n
                    for n, item in enumerate(data["instructions"])}

    def pick(key: str):
        mn, _, kw = key.partition(":")
        # The catalog spells the 48-bit fused call with a space.
        cat_mn = CATALOG_ALIAS.get(mn, mn)
        if not kw:
            cands = by_mn.get(cat_mn, [])
            return (min(cands, key=lambda i: i["length_bits"]) if cands else None)
        for item in by_mn.get(cat_mn, []):
            asm = item["asm"]
            if re.search(r"(^|\s)" + re.escape(kw) + r"([,<\s]|$)", asm):
                return item
        for asm, items in by_asm.items():
            if kw in asm and mn.replace(".STD", "") in asm:
                return min(items, key=lambda i: i["length_bits"])
        return None

    rows: list[str] = []
    missing: list[str] = []
    for key, tmpl in sorted(templates.items()):
        mn, _, kw = key.partition(":")
        item = pick(key)
        if item is None:
            missing.append(key)
            continue
        mask, match, fields = part_info(item)
        if key.upper() in ENCODING_OVERRIDES:
            mask, match, _ = ENCODING_OVERRIDES[key.upper()]
        ops = [t for t in tmpl if not t.startswith("K:")]
        tmpl_c = ", ".join(f'"{t}"' for t in ops) or "0"
        rows.append(
            '  {{"{mn}", "{kw}", {len}, 0x{mask:016x}U, 0x{match:016x}U, {{ {tmpl}}}, {nf}, {idx}}},'.format(
                mn=mn.lower(), kw=kw.lower(), len=item["length_bits"],
                mask=mask, match=match, tmpl=tmpl_c, nf=len(ops),
                idx=uid_row.get(item["uid"], 0),
            )
        )
    if missing:
        print("WARN: unmapped asm forms: " + ", ".join(missing), file=sys.stderr)

    # REUSE-IgnoreStart
    out.write_text(
        "/* SPDX-License-Identifier: GPL-3.0-or-later */\n"
        "/* Generated by gen_linx_binutils.py.  Do not edit.  */\n"
        '#include "opcode/linx.h"\n\n'
        "const struct linx_asm_form linx_asm_forms[] = {\n"
        + "\n".join(rows)
        + "\n};\n\n"
        + f"const unsigned int linx_num_asm_forms = {len(rows)};\n",
        encoding="utf-8",
    )
    # REUSE-IgnoreEnd


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--isa", default=str(DEFAULT_ISA))
    ap.add_argument("--binutils", required=True, help="binutils source root")
    args = ap.parse_args()

    isa = Path(args.isa)
    root = Path(args.binutils)
    if not isa.exists():
        print(f"ERROR: ISA JSON missing: {isa}", file=sys.stderr)
        return 2
    for sub in ("include/opcode", "opcodes"):
        (root / sub).mkdir(parents=True, exist_ok=True)

    data = load_isa(isa)
    emit_header(root / "include/opcode/linx.h")
    emit_note_header(
        root / "gas/config/linx-note.h",
        release=data.get("version", "0.58.6"),
        abi="pto-isa-%s-mode-function-v1" % data.get("version", "0.58.6"),
        projection="a757f2e50ec8050d2131b6b9ad38657511df80cf3f9424d5f009ea6e0cc35839",
    )
    uid_row = emit_opc(data, root / "opcodes/linx-opc.c")
    emit_dis(out=root / "opcodes/linx-dis.c")
    emit_asm(root / "opcodes/linx-asm.c", data, uid_row)

    print(f"wrote include/opcode/linx.h")
    print(f"wrote gas/config/linx-note.h")
    print(f"wrote opcodes/linx-opc.c ({len(data['instructions'])} forms)")
    print(f"wrote opcodes/linx-dis.c")
    auto = auto_asm_templates(data)
    print(f"wrote opcodes/linx-asm.c ({len(ASM_TEMPLATES)} curated + {len(auto)} auto asm forms)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
