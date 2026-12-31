# SPDX-License-Identifier: BSD-3-Clause
# shellcheck shell=sh
# Shared by the scripts in this directory.
export PATH="${PATH:-/usr/bin:/bin}:/usr/sbin:/usr/bin:/sbin:/bin"

# The disk with this system: the card, or the eMMC of a board that has one. Our
# boot loader names one of its partitions in root=, and Linux always calls the
# eMMC of such a board mmcblk0 and the card mmcblk1.
DISK=mmcblk0
if read -r words 2> /dev/null < /proc/cmdline; then
	case " $words" in *" root=/dev/mmcblk1p"*) DISK=mmcblk1 ;; esac
fi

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

# A name for the device: one part of a name in DNS.
is_hostname() {
	case "$1" in '' | -* | *- | *[!A-Za-z0-9-]*) return 1 ;; esac
	[ ${#1} -le 63 ]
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

# Where the owner's settings on the first partition are. A factory reset that could not erase those of the old owner
# there leaves this file, see "reset.sh": then none of them counts, or an old key could still log in. Not for what
# is about the hardware, such as "no-hw-pins".
UNERASED=/var/lib/gluur/boot-not-erased
GIVEN=/boot
# shellcheck disable=SC2034 # used by the others
[ ! -e $UNERASED ] || GIVEN=/run/gluur-nothing-given
export UNERASED

# "SD", or "MMC" for an eMMC
disk_kind() { cat "/sys/class/block/$1/device/type" 2> /dev/null || echo unknown; }

# The name of the card, on a board that started from its eMMC. Not to be used
# for a system on a card: then the other disk has the original system.
extra_card() {
	[ "$(disk_kind "$DISK")" = MMC ] || return 1
	for other in /sys/class/block/mmcblk[0-9]; do
		other=${other##*/}
		[ "$other" != "$DISK" ] && [ "$(disk_kind "$other")" = SD ] || continue
		echo "$other"
		return 0
	done
	return 1
}

# ext4 in a place of a disk that has no partition yet, and on the card when
# this ends. Without discarding the blocks first, which can take minutes.
new_file_system() { # disk, start and count in sectors, label, more options
	place=$(losetup -f) && losetup -o $(($2 * 512)) "$place" "/dev/$1" || return 1
	blocks=$(($3 / 8)) label=$4
	shift 4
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

kill_pidfile() {
	[ -e "$1" ] || return 0
	kill "$(cat "$1")" 2> /dev/null || :
	rm -f "$1"
}

# The board for which this image was made, if the hardware cannot tell or has
# nothing of a NanoKVM: the builder of the image writes the file. Anything else in it counts as no file.
marked_board() {
	[ -f /etc/gluur-board ] && [ ! -L /etc/gluur-board ] || return 1
	case "$(cat /etc/gluur-board 2> /dev/null)" in
	nanokvm-lite) echo nanokvm-lite ;;
	jetkvm | picokvm) rv1106_board ;;
	*) return 1 ;;
	esac
}

# One image is for both. The boot loader finds out which board it is and starts
# Linux with the device tree of that one.
TREE=/proc/device-tree/compatible
rv1106_board() {
	case "$(tr '\0' ' ' 2> /dev/null < $TREE)" in
	jetkvm,*) echo jetkvm ;;
	luckfox,picokvm*) echo picokvm ;;
	*) cat /etc/gluur-board ;;
	esac
}

# The boards with the RV1106 of Rockchip: JetKVM and PicoKVM. See "rv1106".
is_rv1106() {
	case "$(marked_board)" in
	jetkvm | picokvm) return 0 ;;
	*) return 1 ;;
	esac
}
