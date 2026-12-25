#!/bin/sh
# Builds the static riscv64 programs into out/. CC and CXX must be compilers
# for riscv64 musl; with zig 0.17.1:
#   CC="zig cc -target riscv64-linux-musl -mcpu=baseline_rv64"
# baseline_rv64 is rv64gc. Do not raise it: the C906 core has none of the
# later ratified extensions.
set -eu
cd "$(dirname "$0")"
: "${CC:?set CC to a riscv64 musl C compiler}" "${CXX:?set CXX to a riscv64 musl C++ compiler}"
rm -rf out/obj
mkdir -p out/obj
make -C kvm_system OUT="$PWD/out/obj" CC="$CC" CXX="$CXX" CFLAGS="-O2 -Wall -Wno-unknown-pragmas" LDFLAGS=-s
cp out/obj/kvm_system out/kvm_system
$CC -O2 -Wall -Wextra -static -s -o out/devmem tools/devmem.c
rm -rf out/obj
(cd out && sha256sum kvm_system devmem)
