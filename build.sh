#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Builds the static riscv64 programs of tools/ into out/. CC must be a compiler for
# riscv64 musl; with zig 0.17.1:
#   CC="zig cc -target riscv64-linux-musl -mcpu=baseline_rv64"
# baseline_rv64 is rv64gc. Do not raise it: the C906 core has none of the
# later ratified extensions.
set -eu
cd "$(dirname "$0")"
: "${CC:?set CC to a riscv64 musl C compiler}"
mkdir -p out
for name in devmem card firewall; do
	$CC -O2 -Wall -Wextra -static -s -o out/$name tools/$name.c
done
(cd out && sha256sum devmem card firewall)
