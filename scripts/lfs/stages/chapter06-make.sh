#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# LFS 6.x: make (target).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../../00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"
require_file "$LFS_STAMPS/chapter06-glibc-shared.done"
lfs_build_simple_pkg make make-4.4.1.tar.gz make-4.4.1 --disable-nls
