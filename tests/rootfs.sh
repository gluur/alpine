#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Builds the riscv64 archive twice, without and with stand-ins for the files
# that are not ours, and looks inside. APK and CACHE as in make-root.sh.
set -eu
top=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/rootfs-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
build() { "$top/build-rootfs.sh" --cache "${CACHE:-$top/out/cache}" "$@" > "$work/log" 2>&1; }
has() { grep -qxF "./$1" "$work/list" || fail "not in the archive: $1"; }

build "$work/a.tar.gz" || fail "$(cat "$work/log")"
build "$work/b.tar.gz" || fail "$(cat "$work/log")"
cmp "$work/a.tar.gz" "$work/b.tar.gz" || fail "two builds differ"
tar -tzf "$work/a.tar.gz" > "$work/list"
for f in sbin/init bin/bbsuid sbin/openrc usr/sbin/sshd usr/sbin/i2cdetect sbin/mke2fs usr/sbin/parted \
	usr/sbin/avahi-daemon sbin/wpa_supplicant sbin/devmem sbin/gluur-card sbin/gluur-firewall etc/init.d/gluur usr/share/gluur/alpine-version etc/init.d/gluur-mdns usr/share/fw_vcodec/ mnt/system/ko/ lib/modules/; do
	has "$f"
done
! grep -E '^\./kvmapp|/init\.d/S[0-9]|NanoKVM' "$work/list" || fail "a part of the stock system"
tar -xzOf "$work/a.tar.gz" ./etc/conf.d/gluur | grep -qx 'gluur_usb_id=' || fail "a USB number"
tar -tvzf "$work/a.tar.gz" ./etc/resolv.conf | grep -q ' -> /run/gluur-net/resolv.conf$' || fail "link /etc/resolv.conf"
! grep -E '\.ko$|fw_vcodec/.|ssh_host_|authorized_keys|wifi\.|kvm/pwd' "$work/list" || fail "should not be there"
tar -xzOf "$work/a.tar.gz" ./usr/share/gluur/shadow | cut -d : -f 2 | grep -qv '^[*!]$' && fail "an account has a password"
[ "$(tar -tvzf "$work/a.tar.gz" --numeric-owner | awk '$2 != "0/0"' | wc -l)" = 0 ] || fail "files that are not root's"

tar -tvzf "$work/a.tar.gz" | grep -qE '^drwxrwxrwt .* \./tmp/$' || fail "mode of /tmp"
# The system is read-only: what changes is somewhere else.
for link in "var/tmp -> ../tmp" "etc/kvm -> ../var/lib/gluur/board" "etc/hosts -> ../run/gluur-hosts" "var/run -> ../run" "etc/shadow -> ../run/gluur-shadow"; do
	tar -tvzf "$work/a.tar.gz" | grep -qF " ./$link" || fail "link $link"
done
[ "$(grep -c '^\./var/lib/gluur/' "$work/list")" = 1 ] || fail "something in /var/lib/gluur"

tar -xzOf "$work/a.tar.gz" ./usr/share/gluur/date | grep -qxE '1[0-9]{9}' || fail "the date of the version"

for role in web:8101 video:8102 input:8103 drive:8104 net:8105 screen:8106 look:8107 acme:8108; do
	name=gluur-${role%:*} id=${role#*:}
	tar -xzOf "$work/a.tar.gz" ./etc/passwd | grep -qx "$name:x:$id:$id:[^:]*:/var/empty:/sbin/nologin" || fail "user $name"
	tar -xzOf "$work/a.tar.gz" ./etc/group | grep -qx "$name:x:$id:" || fail "group $name"
	tar -xzOf "$work/a.tar.gz" ./usr/share/gluur/shadow | grep -q "^$name:!:" || fail "$name is not locked"
done

! tar -xzOf "$work/a.tar.gz" ./usr/lib/sysctl.d/00-alpine.conf | grep -q bpf || fail "a setting for bpf(), which the kernels do not have"

tar -tvzf "$work/a.tar.gz" ./etc/profile.d/gluur-prompt.sh | grep -q '^-rw-r--r-- ' || fail "the prompt: mode"
for f in motd issue; do
	tar -xzOf "$work/a.tar.gz" "./etc/$f" > "$work/text"
	! grep -qi 'welcome to alpine\|setup-alpine' "$work/text" || fail "/etc/$f is Alpine's"
	grep -qi gluur "$work/text" || fail "/etc/$f does not say gluur"
	! LC_ALL=C grep -q '[^ -~]' "$work/text" || fail "/etc/$f: not only ASCII"
	tar -tvzf "$work/a.tar.gz" "./etc/$f" | grep -q '^-rw-r--r-- ' || fail "/etc/$f: mode"
done

v=$work/vendor
mkdir -p "$v/ko/3rd" "$v/modules/5.10.0-test/extra" "$v/fw_vcodec" "$v/firmware/x"
! build --vendor "$v" "$work/c.tar.gz" || fail "empty vendor directory accepted"
for f in ko/soph_vc_driver.ko ko/3rd/a.ko modules/5.10.0-test/extra/b.ko fw_vcodec/coda980.bin fw_vcodec/monet.bin firmware/x/y; do
	echo x > "$v/$f"
done
build --vendor "$v" "$work/c.tar.gz" || fail "$(cat "$work/log")"
tar -tzf "$work/c.tar.gz" > "$work/list"
for f in mnt/system/ko/soph_vc_driver.ko mnt/system/ko/3rd/a.ko lib/modules/5.10.0-test/extra/b.ko \
	usr/share/fw_vcodec/coda980.bin usr/share/fw_vcodec/monet.bin lib/firmware/x/y; do
	has "$f"
done
echo "ok: the archive is the same each time, holds what it should, and nothing secret"
