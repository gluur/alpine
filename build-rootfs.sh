#!/bin/sh
# Makes an Alpine Linux root file system for Gluur as a tar archive.
#
#   build-rootfs.sh [--vendor DIR] [--server DIR] [--cache DIR] OUTPUT.tar.gz
#
# --vendor DIR  files that are not ours to give away, copied into the archive:
#                 DIR/ko/         -> /mnt/system/ko        modules of the stock kernel
#                 DIR/modules/    -> /lib/modules          one directory per kernel release
#                 DIR/fw_vcodec/  -> /usr/share/fw_vcodec  encoder firmware
#                 DIR/firmware/   -> /lib/firmware         Wi-Fi firmware
#                 DIR/data/       -> /mnt/data             optional
# --server DIR  NanoKVM-Server, web/ and nk_srtp.ko -> /kvmapp/server
# --cache DIR   downloads (default: ./out/cache)
#
# Without --vendor and --server the directories are there, but empty.
# Needs Linux, curl, GNU tar, and apk.static (APK=...). build.sh must have run.
# No root rights are needed and no program of the new system is run.
#
# packages.lock pins every package. Alpine keeps only the newest build of each
# package, so a pinned version can disappear; UPDATE_LOCK=1 takes the current
# versions and writes the file again.
set -eu
umask 022

top=$(cd "$(dirname "$0")" && pwd)
ARCH=${ARCH:-riscv64} # x86_64 only for tests
MIRROR=${MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
VERSION=3.25.1
APK=${APK:-apk.static}
vendor='' server='' cache=$top/out/cache
die() { echo "build-rootfs: $*" >&2; exit 1; }

while [ $# -gt 1 ]; do
	case "$1" in
	--vendor) vendor=$2 ;;
	--server) server=$2 ;;
	--cache) cache=$2 ;;
	*) die "unknown option $1" ;;
	esac
	shift 2
done
[ $# = 1 ] || die "usage: $0 [--vendor DIR] [--server DIR] [--cache DIR] OUTPUT.tar.gz"
case "$1" in -*) die "unknown option $1" ;; esac
output=$1
[ -z "$vendor" ] || [ -s "$vendor/fw_vcodec/coda980.bin" ] || die "no fw_vcodec/coda980.bin in $vendor"
[ -z "$vendor" ] || [ -n "$(find "$vendor/" -path '*/ko/*' -name soph_vc_driver.ko -o -path '*/modules/*' -name soph_vc_driver.ko)" ] ||
	die "no soph_vc_driver.ko in $vendor/ko or $vendor/modules"
[ -z "$server" ] || [ -x "$server/NanoKVM-Server" ] || die "no NanoKVM-Server in $server"

mkdir -p "$cache"
minirootfs=alpine-minirootfs-$VERSION-$ARCH.tar.gz
[ -s "$cache/$minirootfs" ] ||
	curl -fsS -o "$cache/$minirootfs" "$MIRROR/v${VERSION%.*}/releases/$ARCH/$minirootfs"
if [ "$ARCH" = riscv64 ]; then
	echo "a063c755016f21902d3fee36674737e9dffd2008b610eeefe59221512c93cd72  $cache/$minirootfs" |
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
if [ "$ARCH" = riscv64 ] && [ -z "${UPDATE_LOCK:-}" ]; then
	wanted=$(cat "$top/packages.lock")
else
	wanted=$world
fi
# shellcheck disable=SC2086
"$APK" add --root "$root" --arch "$ARCH" --usermode --no-scripts --no-cache --no-progress --quiet \
	--repository "$MIRROR/v${VERSION%.*}/main" --repository "$MIRROR/v${VERSION%.*}/community" \
	--repositories-file /dev/null $wanted
"$APK" list --root "$root" --installed --manifest 2> /dev/null | sort | sed 's/ /=/' > "$work/lock"
if [ "$ARCH" = riscv64 ]; then
	if [ -n "${UPDATE_LOCK:-}" ]; then
		cp "$work/lock" "$top/packages.lock"
	else
		diff "$top/packages.lock" "$work/lock" || die "installed packages differ from packages.lock"
	fi
fi
# By name, so that "apk upgrade" works on the device.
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
# The roles of the Rust server, by the numbers that it uses.
account gluur-web 8101 "Gluur web"
account gluur-video 8102 "Gluur video"
account gluur-input 8103 "Gluur input"
account gluur-drive 8104 "Gluur drive"
account gluur-net 8105 "Gluur network"
grep -q '^root:[*!]' "$root/etc/shadow" || die "root is not locked"

# busybox-extras: only the applet we call
ln -sf /bin/busybox-extras "$root/usr/sbin/udhcpd"

cp -R "$top/rootfs/." "$root/"
for name in S03usbdev S15kvmhwd S30wifi S50avahi-daemon S50sshd S80dnsmasq S95nanokvm; do
	cp "$root/kvmapp/system/init.d/$name" "$root/etc/init.d/$name"
done
chmod 755 "$root"/etc/init.d/gluur* "$root"/etc/init.d/S[0-9]* "$root"/kvmapp/system/init.d/* "$root"/usr/lib/gluur/*
# There is no D-Bus daemon.
sed -i 's/^#*enable-dbus=.*/enable-dbus=no/' "$root/etc/avahi/avahi-daemon.conf"
grep -q '^enable-dbus=no' "$root/etc/avahi/avahi-daemon.conf" || die "avahi: enable-dbus not set"
# It would announce SSH, which is normally off.
rm "$root"/etc/avahi/services/*ssh.service
printf '%s\n' "$MIRROR/v${VERSION%.*}/main" "$MIRROR/v${VERSION%.*}/community" > "$root/etc/apk/repositories"
# bootlog reads what the services say. In RAM: only this start counts.
sed -i -e 's/^#*rc_logger=.*/rc_logger="YES"/' -e 's,^#*rc_log_path=.*,rc_log_path="/run/rc.log",' "$root/etc/rc.conf"
[ "$(grep -cxE 'rc_logger="YES"|rc_log_path="/run/rc.log"' "$root/etc/rc.conf")" = 2 ] || die "rc.conf: log not set"
# The name servers live in RAM.
ln -sf ../tmp/resolv.conf "$root/etc/resolv.conf"

mkdir -p "$root/boot" "$root/data" "$root/etc/kvm" "$root/mnt/system/ko" "$root/mnt/data" "$root/lib/modules" \
	"$root/usr/share/fw_vcodec" "$root/lib/firmware" "$root/kvmapp/kvm" "$root/kvmapp/server" \
	"$root/kvmapp/kvm_system" "$root/usr/share/udhcpc/default.script.d"
install -m 755 "$top/out/kvm_system" "$root/kvmapp/kvm_system/kvm_system"
install -m 755 "$top/out/devmem" "$root/sbin/devmem"

runlevel() { # runlevel, services
	level=$root/etc/runlevels/$1
	mkdir -p "$level"
	shift
	for name in "$@"; do
		[ -x "$root/etc/init.d/$name" ] || die "no service $name"
		ln -sf "/etc/init.d/$name" "$level/$name"
	done
}
runlevel sysinit devfs sysfs dmesg
runlevel boot root localmount bootmisc hostname swclock sysctl seedrng loopback syslog klogd \
	gluur-fs gluur-bootlog-early gluur-config gluur-kmod gluur-identity gluur-usb gluur-board
runlevel default gluur-eth gluur-ssh gluur-data gluur gluur-wifi gluur-optional ntpd gluur-bootlog
runlevel shutdown killprocs savecache mount-ro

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
	copy "$vendor/data" "$root/mnt/data"
fi
copy "${server:-/nonexistent}" "$root/kvmapp/server"

rm -f "$root/var/log/apk.log"
rm -rf "$root"/var/cache/apk/*
# Nothing secret: no host key, no login for root, no Wi-Fi network.
for f in "$root"/etc/ssh/ssh_host_* "$root/root/.ssh" "$root"/etc/kvm/* "$root/etc/wpa_supplicant.conf" "$root/etc/hostapd.conf"; do
	[ ! -e "$f" ] || die "must not be in the archive: $f"
done

mkdir -p "$(dirname "$output")"
# All files belong to root. The date is that of the Alpine release.
# bbsuid is installed without read permission, which tar needs.
find "$root" -type f ! -perm -u+r -exec chmod u+r {} +
chmod 1777 "$root/tmp" "$root/var/tmp" # lost when unpacked without root rights
tar -cf "$work/rootfs.tar" -C "$root" --sort=name --owner=0 --group=0 --numeric-owner --format=gnu \
	--mtime="@$(stat -c %Y "$root/etc/alpine-release")" .
gzip -n -9 < "$work/rootfs.tar" > "$output"
sha256sum "$output"
