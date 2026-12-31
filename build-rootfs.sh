#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Makes an Alpine Linux root file system for Gluur as a tar archive.
#
#   build-rootfs.sh [--vendor DIR] [--cache DIR] OUTPUT.tar.gz
#
# --vendor DIR  files that are not ours to give away, copied into the archive:
#                 DIR/ko/         -> /mnt/system/ko        modules of the stock kernel
#                 DIR/modules/    -> /lib/modules          one directory per kernel release
#                 DIR/fw_vcodec/  -> /usr/share/fw_vcodec  encoder firmware
#                 DIR/firmware/   -> /lib/firmware         Wi-Fi firmware
# --cache DIR   downloads (default: ./out/cache)
#
# Without --vendor the directories are there, but empty. The server is not in the
# archive: it belongs in /usr/bin/gluur, where the image builder puts it.
# Needs Linux, curl, GNU tar, and apk.static (APK=...). build.sh must have run.
# No root rights are needed and no program of the new system is run.
#
# packages.lock, or packages.armv7.lock, pins every package. Alpine keeps only the newest build of each
# package, so a pinned version can disappear; UPDATE_LOCK=1 takes the current
# versions and writes the file again.
set -eu
umask 022

top=$(cd "$(dirname "$0")" && pwd)
ARCH=${ARCH:-riscv64} # or armv7, for boards with the RV1106; x86_64 only for tests
case "$ARCH" in
riscv64) lock=$top/packages.lock tools=$top/out sum=a063c755016f21902d3fee36674737e9dffd2008b610eeefe59221512c93cd72 ;;
armv7) lock=$top/packages.armv7.lock tools=$top/out/armv7 sum=8613f913a130001b88e2477f6c032da5c170eb7854aff9a5f3e25c6225235469 ;;
*) lock='' tools=$top/out sum='' ;;
esac
MIRROR=${MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
VERSION=3.25.1
APK=${APK:-apk.static}
vendor='' cache=$top/out/cache
die() { echo "build-rootfs: $*" >&2; exit 1; }

while [ $# -gt 1 ]; do
	case "$1" in
	--vendor) vendor=$2 ;;
	--cache) cache=$2 ;;
	*) die "unknown option $1" ;;
	esac
	shift 2
done
[ $# = 1 ] || die "usage: $0 [--vendor DIR] [--cache DIR] OUTPUT.tar.gz"
case "$1" in -*) die "unknown option $1" ;; esac
output=$1
[ -z "$vendor" ] || [ -s "$vendor/fw_vcodec/coda980.bin" ] || die "no fw_vcodec/coda980.bin in $vendor"
[ -z "$vendor" ] || [ -n "$(find "$vendor/" -path '*/ko/*' -name soph_vc_driver.ko -o -path '*/modules/*' -name soph_vc_driver.ko)" ] ||
	die "no soph_vc_driver.ko in $vendor/ko or $vendor/modules"

mkdir -p "$cache"
minirootfs=alpine-minirootfs-$VERSION-$ARCH.tar.gz
[ -s "$cache/$minirootfs" ] ||
	curl -fsS -o "$cache/$minirootfs" "$MIRROR/v${VERSION%.*}/releases/$ARCH/$minirootfs"
if [ -n "$sum" ]; then
	echo "$sum  $cache/$minirootfs" |
		sha256sum -c - > /dev/null || die "wrong checksum: $cache/$minirootfs"
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/rootfs.XXXXXX")
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
root=$work/root
mkdir "$root"
tar -xzf "$cache/$minirootfs" -C "$root" --no-same-owner

# Package scripts are not run: they are programs of the other architecture.
# What they would have done and we need is done below.
world=$(cat "$top/packages.txt")
if [ -n "$lock" ] && [ -z "${UPDATE_LOCK:-}" ]; then
	wanted=$(cat "$lock")
else
	wanted=$world
fi
# shellcheck disable=SC2086
"$APK" add --root "$root" --arch "$ARCH" --usermode --no-scripts --no-cache --no-progress --quiet \
	--repository "$MIRROR/v${VERSION%.*}/main" --repository "$MIRROR/v${VERSION%.*}/community" \
	--repositories-file /dev/null $wanted
"$APK" list --root "$root" --installed --manifest 2> /dev/null | sort | sed 's/ /=/' > "$work/lock"
if [ -n "$lock" ]; then
	if [ -n "${UPDATE_LOCK:-}" ]; then
		cp "$work/lock" "$lock"
	else
		diff "$lock" "$work/lock" || die "installed packages differ from ${lock##*/}"
	fi
fi
# By name, as "apk add" would write it. The device cannot install packages.
printf '%s\n' "$world" > "$root/etc/apk/world"

# Accounts of the packages: name, id, comment
account() {
	grep -q "^$1:" "$root/etc/group" || echo "$1:x:$2:" >> "$root/etc/group"
	grep -q "^$1:" "$root/etc/passwd" || echo "$1:x:$2:$2:$3:/var/empty:/sbin/nologin" >> "$root/etc/passwd"
	grep -q "^$1:" "$root/etc/shadow" || echo "$1:!::0:::::" >> "$root/etc/shadow"
}
account avahi 86 "Avahi"
account messagebus 101 "D-Bus"
account klogd 102 "klogd"
account wpa_supplicant 103 "wpa_supplicant"
# The roles of the server, by the numbers that it uses.
account gluur-web 8101 "Gluur web"
account gluur-video 8102 "Gluur video"
account gluur-input 8103 "Gluur input"
account gluur-drive 8104 "Gluur drive"
account gluur-net 8105 "Gluur network"
account gluur-screen 8106 "Gluur screen"
account gluur-look 8107 "Gluur look"
account gluur-acme 8108 "Gluur ACME"
grep -q '^root:\*:' "$root/etc/shadow" || die "root is not locked"

cp -R "$top/rootfs/." "$root/"
chmod 755 "$root"/etc/init.d/gluur* "$root"/usr/lib/gluur/*
# There is no D-Bus daemon.
sed -i 's/^#*enable-dbus=.*/enable-dbus=no/' "$root/etc/avahi/avahi-daemon.conf"
grep -q '^enable-dbus=no' "$root/etc/avahi/avahi-daemon.conf" || die "avahi: enable-dbus not set"
# Our service is gluur-ssh. OpenRC reads all services at each start, and for this one it starts sshd, which waits for random numbers.
rm "$root/etc/init.d/sshd" "$root/etc/conf.d/sshd"
# Our service is gluur-time.
rm "$root/etc/init.d/ntpd"
# It would announce SSH, which is normally off.
rm "$root"/etc/avahi/services/*ssh.service
printf '%s\n' "$MIRROR/v${VERSION%.*}/main" "$MIRROR/v${VERSION%.*}/community" > "$root/etc/apk/repositories"
# bootlog reads what the services say. In RAM: only this start counts.
sed -i -e 's/^#*rc_logger=.*/rc_logger="YES"/' -e 's,^#*rc_log_path=.*,rc_log_path="/run/rc.log",' "$root/etc/rc.conf"
[ "$(grep -cxE 'rc_logger="YES"|rc_log_path="/run/rc.log"' "$root/etc/rc.conf")" = 2 ] || die "rc.conf: log not set"
# The name servers live in RAM; the server writes them.
ln -sf /run/gluur-net/resolv.conf "$root/etc/resolv.conf"

mkdir -p "$root/boot" "$root/data" "$root/mnt/system/ko" "$root/lib/modules" \
	"$root/usr/share/fw_vcodec" "$root/usr/share/gluur" "$root/lib/firmware" "$root/var/lib/gluur"
install -m 755 "$tools/devmem" "$root/sbin/devmem"
install -m 755 "$tools/card" "$root/sbin/gluur-card"
install -m 755 "$tools/firewall" "$root/sbin/gluur-firewall"

# The system is read-only. What changes is in RAM, or on the partition that is
# mounted on /var/lib/gluur.
ln -s ../var/lib/gluur/board "$root/etc/kvm"
ln -sf ../run/gluur-hosts "$root/etc/hosts"
# "system-apply" makes this file at each start, from the one with all accounts locked.
mv "$root/etc/shadow" "$root/usr/share/gluur/shadow"
ln -s ../run/gluur-shadow "$root/etc/shadow"
rmdir "$root/var/tmp"
ln -s ../tmp "$root/var/tmp"

# Which version of this repository it is, such as v0.1.0 or v0.1.0+3.g1a2b3c4, for the list of parts of the image.
# GLUUR_VERSION says it where there is no Git.
version=${GLUUR_VERSION:-$(git -C "$top" describe --tags --match 'v[0-9]*' --dirty=.dirty 2> /dev/null |
	sed -E -e 's/-([0-9]+)-(g[0-9a-f]+)/+\1.\2/' -e '/\+/!s/\.dirty$/+dirty/')}
[ -n "$version" ] || version=unknown
echo "$version" > "$root/usr/share/gluur/alpine-version"
# When it was made, in seconds since 1970: the clock never starts earlier. It is the date of the commit, so that every build gives the same.
# SOURCE_DATE_EPOCH says it where there is no Git. The builder of the image puts its own, later date here.
date=${SOURCE_DATE_EPOCH:-$(git -C "$top" log -1 --format=%ct 2> /dev/null || stat -c %Y "$root/etc/alpine-release")}
case "$date" in '' | *[!0-9]*) die "not a date: $date" ;; esac
echo "$date" > "$root/usr/share/gluur/date"

runlevel() { # runlevel, services
	level=$root/etc/runlevels/$1
	mkdir -p "$level"
	shift
	for name in "$@"; do
		[ -x "$root/etc/init.d/$name" ] || die "no service $name"
		ln -sf "/etc/init.d/$name" "$level/$name"
	done
}
runlevel sysinit devfs sysfs dmesg gluur-state
runlevel boot root localmount bootmisc hostname gluur-clock sysctl gluur-seed loopback syslog klogd \
	gluur-firewall gluur-fs gluur-bootlog-early gluur-config gluur-kmod gluur-identity gluur-board
runlevel default gluur-eth gluur-ssh gluur-data gluur gluur-wifi gluur-mdns gluur-time gluur-bootlog
runlevel shutdown killprocs mount-ro

copy() { # source, target; without links, so that nothing points outside
	[ -d "$1" ] || return 0
	mkdir -p "$2"
	cp -RL "$1/." "$2/"
}
if [ -n "$vendor" ]; then
	copy "$vendor/ko" "$root/mnt/system/ko"
	copy "$vendor/modules" "$root/lib/modules"
	copy "$vendor/fw_vcodec" "$root/usr/share/fw_vcodec"
	copy "$vendor/firmware" "$root/lib/firmware"
fi

rm -f "$root/var/log/apk.log"
# The kernels of our boards have no bpf(), so this setting is an error at each start.
sed -i '/^# Disable unprivileged use of the bpf(2)/,/^kernel\.unprivileged_bpf_disabled/d' "$root/usr/lib/sysctl.d/00-alpine.conf"
rm -rf "$root"/var/cache/apk/*
# Nothing secret: no host key, no login for root, no Wi-Fi network.
for f in "$root"/etc/ssh/ssh_host_* "$root/root/.ssh" "$root"/var/lib/gluur/* "$root/etc/wpa_supplicant.conf"; do
	[ ! -e "$f" ] || die "must not be in the archive: $f"
done

mkdir -p "$(dirname "$output")"
# All files belong to root. The date is that of the Alpine release.
# bbsuid is installed without read permission, which tar needs.
find "$root" -type f ! -perm -u+r -exec chmod u+r {} +
chmod 1777 "$root/tmp" # lost when unpacked without root rights
tar -cf "$work/rootfs.tar" -C "$root" --sort=name --owner=0 --group=0 --numeric-owner --format=gnu \
	--mtime="@$(stat -c %Y "$root/etc/alpine-release")" .
gzip -n -9 < "$work/rootfs.tar" > "$output"
sha256sum "$output"
