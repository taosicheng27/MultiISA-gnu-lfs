/* SPDX-License-Identifier: LGPL-2.1-or-later */
/* SPDX-FileCopyrightText: 1995-2026 Free Software Foundation, Inc. and MultiISA-gnu-lfs Contributors */
/* Fixture: Linx glibc dl-prop.h identity block (0.58.3), minimal. */
#ifndef _DL_PROP_H
#define _DL_PROP_H
/* PTO ISA 0.58.3 ELF identity descriptor. Keep this byte-for-byte in sync
   with the canonical ISA specification record in config/isa/linxisa-v0.58.json. */
#define LINX_PTO_ISA_IDENTITY_JSON \
"{\"encoding_abi\":\"pto-isa-0.58.3-mode-function-v1\"," \
"\"encoding_projection_sha256\":" \
"\"8a48b80e04484c70870f155bf9efc79d2a805cf99e809f4e4e8a7e6a7eb34172\"," \
"\"release\":\"0.58.3\"}"
#define LINX_PTO_NOTE_SCAN_MAX 4096
#endif
