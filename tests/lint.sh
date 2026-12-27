#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Runs shellcheck on every script. OpenRC services use "local" and variables that
# only OpenRC reads.
set -eu
cd "$(dirname "$0")/.."
shellcheck ./*.sh tests/*.sh tests/*/*.sh
shellcheck -s sh rootfs/usr/lib/gluur/common.sh
for f in rootfs/usr/lib/gluur/*; do
	shellcheck -x -e SC1091,SC2154 "$f"
done
shellcheck -s sh -e SC2034,SC3043 rootfs/etc/init.d/* rootfs/etc/conf.d/*
echo "ok: shellcheck"
