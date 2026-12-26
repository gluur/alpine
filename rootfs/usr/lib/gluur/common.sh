# shellcheck shell=sh
# Shared by the scripts in this directory.
export PATH="${PATH:-/usr/bin:/bin}:/usr/sbin:/usr/bin:/sbin:/bin"

# A sysfs or configfs attribute, or a small file with one line. With echo and
# not printf: each write replaces the value of an attribute, and BusyBox's
# printf may send the newline separately.
# shellcheck disable=SC3037
put() { echo "$1" > "$2"; }

# The first line of a file without surrounding white space and carriage return.
first_line() {
	[ -f "$1" ] || return 1
	tr -d '\r' < "$1" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e q
}

# Four hexadecimal digits that stay the same for this board, from the chip's
# number. Upstream derives the MAC addresses, the hostname and the private
# networks from the same digits. Empty if the number cannot be read.
uid_hash() {
	[ -r "/sys/class/cvi-base/base_uid" ] || return 0
	sha512sum "/sys/class/cvi-base/base_uid" | cut -c 1-4
}

# "10.a.b" from the two bytes of uid_hash; "swap" puts the second byte first.
private_net() {
	hash=$(uid_hash)
	hash=${hash:-0102}
	id2=$(printf '%d' "0x${hash%??}")
	id3=$(printf '%d' "0x${hash#??}")
	[ "$id2" != "$id3" ] || id2=$((id2 + 1))
	[ "$id2" -lt 255 ] || id2=253
	[ "$id3" -lt 255 ] || id3=254
	if [ "${1:-}" = swap ]; then
		echo "10.$id3.$id2"
	else
		echo "10.$id2.$id3"
	fi
}

is_mac() {
	printf '%s\n' "$1" | grep -qiE '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'
}

# The file of a kernel module: from the tree of the running kernel if that has
# it, or from the vendor's directory for the stock kernel.
module_file() {
	tree=/lib/modules/$(uname -r)
	file=
	[ ! -d "$tree" ] || file=$(find "$tree/" -name "$1.ko" | head -n 1)
	[ -n "$file" ] || file=$(find /mnt/system/ko/ -name "$1.ko" | head -n 1)
	echo "${file:-/mnt/system/ko/$1.ko}"
}

# BusyBox's modinfo wants a modules.dep even for a file given by its path, and
# there is none for the stock modules. This is the field that it prints.
module_has_parameter() { # file, parameter
	grep -qF "parmtype=$2:" "$1" 2> /dev/null
}

# Does the server define the USB device itself? Only one can be connected.
usb_by_server() {
	(
		usb_by_server=no
		# shellcheck disable=SC1091
		. /etc/conf.d/gluur
		[ "$usb_by_server" = yes ]
	) 2> /dev/null
}

# Is it the Rust server that runs? It manages the network itself.
rust_server() {
	(
		gluur_server=go
		# shellcheck disable=SC1091
		. /etc/conf.d/gluur
		[ "$gluur_server" = rust ]
	) 2> /dev/null
}

# In sectors of 512 bytes: "start" or "size" of a disk or partition.
sectors() { cat "/sys/class/block/$1/$2" 2> /dev/null || echo 0; }

# Is this block device (a name such as mmcblk0p3) the mounted root?
is_root_device() {
	dev=$(cat "/sys/class/block/$1/dev" 2> /dev/null) || return 1
	[ "$dev" = "$(mountpoint -d "/" 2> /dev/null)" ]
}

# The node in /dev of a partition such as mmcblk0p4. The Go server can give a
# whole partition to the attached computer as a USB disk, by that name. Without
# the name it cannot; what is mounted stays.
show_node() {
	# shellcheck disable=SC2046 # major and minor
	[ -b "/dev/$1" ] || mknod -m 600 "/dev/$1" b $(tr ':' ' ' < "/sys/class/block/$1/dev")
}
hide_node() { rm -f "/dev/$1"; }

# The configuration partition. First only to look, without writing to it.
CARD_PART=mmcblk0p3
CARD=/run/gluur-config
open_card() {
	mkdir -p "$CARD"
	show_node $CARD_PART
	mount -t vfat -o ro,nodev,nosuid,noexec,umask=077 "/dev/$CARD_PART" "$CARD" 2> /dev/null && return 0
	hide_node $CARD_PART
	return 1
}
# As with /data, the Go server cannot give it to the attached computer.
close_card() {
	sync
	umount "$CARD" || umount -l "$CARD"
	hide_node $CARD_PART
}

# result.txt without what "setup-code" puts at its end.
# shellcheck disable=SC2034 # used there
RESULT_MARK="--- Setup code for the first login ---"
result_text() { awk '/^---/ { exit } { print }' "$1" 2> /dev/null; }

# How many public keys there are in a file. Fails if there is none, or a line
# that is not one.
count_keys() {
	[ -s "$1" ] || return 1
	! grep -q 'PRIVATE KEY' "$1" || return 1
	lines=$(grep -vcE '^[[:space:]]*(#|$)' "$1")
	[ "$lines" -gt 0 ] && [ "$(tr -d '\r' < "$1" | ssh-keygen -l -f - 2> /dev/null | wc -l)" -eq "$lines" ] || return 1
	echo "$lines"
}

udhcpd_conf() { # interface, first three numbers of the network
	cat <<EOF
start $2.100
end $2.200
interface $1
pidfile /var/run/udhcpd.$1.pid
lease_file /var/lib/misc/udhcpd.$1.leases
option subnet 255.255.255.0
option lease 864000
EOF
}

kill_pidfile() {
	[ -e "$1" ] || return 0
	kill "$(cat "$1")" 2> /dev/null || :
	rm -f "$1"
}
