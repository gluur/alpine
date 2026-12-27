# SPDX-License-Identifier: BSD-3-Clause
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

# In sectors of 512 bytes: "start" or "size" of a disk or partition.
sectors() { cat "/sys/class/block/$1/$2" 2> /dev/null || echo 0; }

# Is there when nothing on the card can be changed, see "state"
LOST=/run/gluur-state-lost
export LOST

# ext4 in a place of the card that has no partition yet, and on the card when
# this ends. Without discarding the blocks first, which can take minutes.
new_file_system() { # start and count in sectors, label, more options
	place=$(losetup -f) && losetup -o $(($1 * 512)) "$place" /dev/mmcblk0 || return 1
	blocks=$(($2 / 8)) label=$3
	shift 3
	mke2fs -q -F -t ext4 -L "$label" "$@" -b 4096 -e remount-ro \
		-O ^orphan_file,^metadata_csum_seed -E nodiscard "$place" $blocks && blockdev --flushbufs "$place"
	made=$?
	losetup -d "$place"
	sync
	return $made
}

# The node in /dev of a partition such as mmcblk0p4. Without the name no
# program can give the whole partition to the attached computer as a USB disk;
# what is mounted stays.
show_node() {
	# shellcheck disable=SC2046 # major and minor
	[ -b "/dev/$1" ] || mknod -m 600 "/dev/$1" b $(tr ':' ' ' < "/sys/class/block/$1/dev")
}
hide_node() { rm -f "/dev/$1"; }

# How many public keys there are in a file. Fails if there is none, or a line
# that is not one.
count_keys() {
	[ -s "$1" ] || return 1
	! grep -q 'PRIVATE KEY' "$1" || return 1
	lines=$(grep -vcE '^[[:space:]]*(#|$)' "$1")
	[ "$lines" -gt 0 ] && [ "$(tr -d '\r' < "$1" | ssh-keygen -l -f - 2> /dev/null | wc -l)" -eq "$lines" ] || return 1
	echo "$lines"
}

kill_pidfile() {
	[ -e "$1" ] || return 0
	kill "$(cat "$1")" 2> /dev/null || :
	rm -f "$1"
}

# The board for which this image was made, if the hardware cannot tell: the
# builder of the image writes the file. Anything else in it counts as no file.
marked_board() {
	[ -f /etc/gluur-board ] && [ ! -L /etc/gluur-board ] || return 1
	case "$(cat /etc/gluur-board 2> /dev/null)" in
	nanokvm-lite) echo nanokvm-lite ;;
	*) return 1 ;;
	esac
}
