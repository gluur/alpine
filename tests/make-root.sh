#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# make-root.sh DIRECTORY   an x86-64 root for the tests, with strace and a DHCP server.
# APK is apk.static, CACHE a directory for downloads.
set -eu
top=$(cd "$(dirname "$0")/.." && pwd)
dir=$1
[ ! -e "$dir" ] || { echo "$dir exists" >&2; exit 1; }
tar=$(mktemp "${TMPDIR:-/tmp}/root.XXXXXX")
trap 'rm -f "$tar"' EXIT
ARCH=x86_64 "$top/build-rootfs.sh" --cache "${CACHE:-$top/out/cache}" "$tar"
mkdir -p "$dir"
tar -xzf "$tar" -C "$dir"
"${APK:-apk.static}" add --root "$dir" --arch x86_64 --usermode --no-scripts --no-cache --no-progress --quiet \
	--repositories-file "$dir/etc/apk/repositories" strace busybox-extras
ln -s /bin/busybox-extras "$dir/usr/sbin/udhcpd"
