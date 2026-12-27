#!/bin/sh
# Builds the static riscv64 program devmem into out/. CC must be a compiler for
# riscv64 musl; with zig 0.17.1:
#   CC="zig cc -target riscv64-linux-musl -mcpu=baseline_rv64"
# baseline_rv64 is rv64gc. Do not raise it: the C906 core has none of the
# later ratified extensions.
set -eu
cd "$(dirname "$0")"
: "${CC:?set CC to a riscv64 musl C compiler}"
mkdir -p out
$CC -O2 -Wall -Wextra -static -s -o out/devmem tools/devmem.c
(cd out && sha256sum devmem)
