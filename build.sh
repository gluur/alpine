#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Builds the static programs of tools/ into out/, for riscv64, or with ARCH=armv7 into
# out/armv7. CC must be a compiler for that and musl; with zig 0.17.1:
#   CC="zig cc -target riscv64-linux-musl -mcpu=baseline_rv64"
#   CC="zig cc -target arm-linux-musleabihf -mcpu=cortex_a7"      with ARCH=armv7
# baseline_rv64 is rv64gc. Do not raise it: the C906 core has none of the
# later ratified extensions.
set -eu
cd "$(dirname "$0")"
: "${CC:?set CC to a C compiler for the board and musl}"
out=out
[ "${ARCH:-riscv64}" = riscv64 ] || out=out/$ARCH
mkdir -p "$out"
for name in devmem card firewall; do
	# devmem is only for the registers of the SG2002.
	$CC -O2 -Wall -Wextra -static -s -o "$out/$name" tools/$name.c
done
(cd "$out" && sha256sum devmem card firewall)
