#!/bin/sh
# Runs the scripts of the root file system in throw-away copies of it, next to
# upstream's own scripts (tests/services/upstream, unchanged). Hardware is
# plain files; strace records the commands and the writes in order.
#
#   ROOT  an unpacked x86-64 root of build-rootfs.sh with strace added
#         (tests/make-root.sh makes it); it is copied, not changed
#
# Needs unshare with user namespaces. No root rights.
# shellcheck disable=SC2015 # "a && b || fail": fail does not return
set -eu
PATH=$PATH:/usr/sbin:/sbin
here=$(cd "$(dirname "$0")" && pwd)
: "${ROOT:?}"
work=$(mktemp -d "${TMPDIR:-/tmp}/services-test.XXXXXX")
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
r=$work/root
U=/upstream
I=/kvmapp/system/init.d

new_root() {
	rm -rf "$r"
	cp -a "$ROOT" "$r"
	rm "$r/etc/resolv.conf"
	: > "$r/etc/resolv.conf"
	: > "$r/etc/profile" # S00kmod reads it, and it would take /stubs out of PATH
	mkdir -p "$r/upstream" "$r/stubs" "$r/sys/class/cvi-base" "$r/proc/cviusb" "$r/sys/kernel/config"
	cp "$here"/upstream/* "$r/upstream/"
	chmod 755 "$r"/upstream/*
	echo "UID: 01234567_89abcdef" > "$r/sys/class/cvi-base/base_uid"
	: > "$r/proc/cviusb/otg_role"
	for name in "$@"; do
		printf '#!/bin/sh\nexit 0\n' > "$r/stubs/$name"
		chmod 755 "$r/stubs/$name"
	done
}

stub() { # name ; body on stdin
	{ echo '#!/bin/sh'; cat; } > "$r/stubs/$1"
	chmod 755 "$r/stubs/$1"
}

in_root() {
	unshare -Urn chroot "$r" /usr/bin/env -i PATH=/stubs:/usr/sbin:/usr/bin:/sbin:/bin "$@" < /dev/null
}

# With processes, mounts, a network and a few devices of its own.
in_machine() {
	mkdir -p "$r/dev"
	for d in null zero random urandom; do : > "$r/dev/$d"; done
	# shellcheck disable=SC2016
	unshare -Urnmpf --kill-child sh -c '
		root=$1
		shift
		for d in null zero random urandom; do mount --bind /dev/$d "$root/dev/$d" || exit 1; done
		# A second host at the other end of eth0. BusyBox cannot make this.
		mount -t proc proc /proc
		unshare -n sleep 60 &
		sleep 0.3
		ip link add eth0 type veth peer name peer0 netns $! || exit 1
		exec chroot "$root" /usr/bin/env -i PEER=$! PATH=/usr/sbin:/usr/bin:/sbin:/bin "$@"' _ "$r" "$@" < /dev/null
}

# With /proc: strace needs it to name the file that is written to. Without it
# only the commands are in the trace.
in_root_proc() {
	# shellcheck disable=SC2016
	unshare -Urnmpf --kill-child sh -c '
		root=$1
		shift
		mount -t proc proc "$root/proc" || exit 1
		exec chroot "$root" /usr/bin/env -i PATH=/stubs:/usr/sbin:/usr/bin:/sbin:/bin "$@"' _ "$r" "$@" < /dev/null
}

# The commands and the writes to /sys, /proc and /etc/kvm, in order.
trace() {
	rm -f "$r/trace"
	${tracer:-in_root} strace -f -qq -y -s 200 -e trace=execve,write,writev -e signal=none -o /trace "$@" > "$work/log" 2>&1 || :
	# An attribute gets its value in one write, or the last piece replaces it.
	! grep -E 'writev\([0-9]*</(sys|proc)/' "$r/trace" || fail "a value in pieces: $*"
	sed -n -e 's|^[0-9]* *execve("/stubs/\([^"]*\)", \[\(.*\)\], 0x.*|run \2|p' \
		-e 's|^[0-9]* *write([0-9]*<\(/sys/[^>]*\)>, \(".*"\), [0-9]*).*|\1 \2|p' \
		-e 's|^[0-9]* *write([0-9]*<\(/etc/kvm/[^>]*\)>, \(".*"\), [0-9]*).*|\1 \2|p' \
		-e 's|^[0-9]* *write([0-9]*<\(/proc/[^>]*\)>, \(".*"\), [0-9]*).*|\1 \2|p' "$r/trace" |
		sed 's/, 0x[0-9a-f]* .*$//'
}

same() { diff "$work/a" "$work/b" > "$work/diff" || { cat "$work/diff"; fail "$1"; }; }

# --- kernel modules
new_root insmod
# S00kmod changes to the directory first.
trace $U/S00kmod start | sed 's|"soph_|"/mnt/system/ko/soph_|' > "$work/a"
trace /usr/lib/gluur/kmod start > "$work/b"
same "kernel modules"
[ "$(wc -l < "$work/a")" -gt 20 ] || fail "no modules in the trace"
echo "ok: kmod loads the $(wc -l < "$work/a") modules of S00kmod in the same order with the same parameters"

# Files with only the text that a module has about itself.
fake_module() { # file, parameter
	mkdir -p "${1%/*}"
	printf 'license=GPL\0parm=%s:some text\0parmtype=%s:int\0' "$2" "$2" > "$1"
}
release=$(uname -r)
for case in "ko|mclk0|" "ko|lt_int|, \"lt_int=1\"" "tree|mclk0|" "tree|lt_int|, \"lt_int=1\""; do
	IFS='|' read -r place parameter want <<-EOF
		$case
	EOF
	new_root insmod
	fake_module "$r/mnt/system/ko/soph_mipi_rx.ko" mclk0
	dir=/mnt/system/ko
	if [ "$place" = tree ]; then
		dir=/lib/modules/$release/extra
		fake_module "$r/lib/modules/$release/kernel/net/wireless/cfg80211.ko" x
		fake_module "$r/lib/modules/$release/kernel/i2c-gpio.ko" x
	fi
	fake_module "$r$dir/soph_mipi_rx.ko" "$parameter"
	trace /usr/lib/gluur/kmod start > "$work/b"
	grep -qxF "run \"insmod\", \"$dir/soph_mipi_rx.ko\"$want" "$work/b" || fail "lt_int: $case: $(grep mipi "$work/b")"
	if [ "$place" = tree ]; then
		trace /usr/lib/gluur/kmod wifi > "$work/b"
		grep -q "\"/lib/modules/$release/kernel/net/wireless/cfg80211.ko\"" "$work/b" || fail "cfg80211 of the running kernel"
	fi
done
echo "ok: soph_mipi_rx gets lt_int=1 only if it has the parameter; modules of the running kernel come first"

# --- board
board_root() { # present devices "bus address", hw, hdmi_version
	new_root devmem insmod rmmod reboot sync
	stub i2cdetect <<-EOF
		# -ry BUS FIRST LAST
		case " $1 " in *" \$2-\$3 "*) echo "30: \${3#0x}" ;; *) echo "30: --" ;; esac
	EOF
	stub mountpoint <<-EOF
		exit ${unmounted:-0}
	EOF
	mkdir -p "$r/etc/kvm" "$r/sys/class/gpio"
	for n in 371 451 502 503 504 505 506 507; do
		mkdir "$r/sys/class/gpio/gpio$n"
	done
	# The directories cannot appear by themselves here, so they are there from
	# the start, and the check for them is taken out.
	# shellcheck disable=SC2016
	sed -i 's/\[ -e "$GPIO\/gpio$1" \] || //' "$r/usr/lib/gluur/board"
	[ -z "$2" ] || echo "$2" > "$r/etc/kvm/hw"
	[ -z "$3" ] || echo "$3" > "$r/etc/kvm/hdmi_version"
}
tracer=in_root_proc
count=0
for case in "|alpha|" "|alpha|ue" "|beta|ue" "|beta|c" "|pcie|ux" "|pcie|" "1-0x3d||" "||" "4-0x2c||" \
	"4-0x2b||" "4-0x2b 4-0x44||" "5-0x3c 4-0x2b||" "5-0x3c||" "1-0x3d|beta|"; do
	IFS='|' read -r devices hw version <<-EOF
		$case
	EOF
	for action in start re-detect re-init get_hdmi_version; do
		for side in a b; do
			board_root "$devices" "$hw" "$version"
			if [ $side = a ]; then script=$U/S15kvmhwd; else script=$I/S15kvmhwd; fi
			trace $script $action | grep -vE '^run "(sync|mountpoint)"' > "$work/$side" || :
			cat "$r"/etc/kvm/hw "$r"/etc/kvm/hdmi_version >> "$work/$side" 2> /dev/null || :
		done
		same "board: $case $action"
		[ $action != start ] || grep -q '^/sys/class/gpio/gpio[0-9]*/' "$work/b" || fail "no pin writes in the trace: $case"
		# "out" is low, which lets go of the buttons of the host.
		! grep -E '/gpio(503|505|507)/' "$work/b" | grep -vE '/direction "(in|out)' || fail "a button is pressed: $case"
		count=$((count + 1))
	done
	! grep -E '0x0300(11[6-9])|gpio(45[02-9])/' "$work/b" || fail "unexpected register"
done
board_root "" beta ue
trace $I/S15kvmhwd start | sed -n 's/.*"devmem", "\(0x[0-9A-F]*\)".*/\1/p' | sort | tr '\n' ' '
echo
echo "ok: board makes the same commands and writes as S15kvmhwd in $count cases, and never presses power or reset"

for case in "beta|0" "pcie|0" "alpha|0" "pcie|1"; do
	hw=${case%|*}
	unmounted=0
	for side in a b; do
		[ $side = a ] || unmounted=${case#*|}
		board_root "" "$hw" ue
		[ "$side $unmounted" != "b 0" ] || : > "$r/boot/no-hw-pins"
		trace $I/S15kvmhwd start | grep -v '^run "mountpoint"' > "$work/$side"
	done
	unmounted=0
	grep -q 'gpio503' "$work/a" || fail "no-hw-pins: nothing to compare with"
	# What is left out is these lines and no others.
	grep -vE 'gpio(503|505|451)/|export "(503|505|451)|0x0300105C|0x03001054' "$work/a" > "$work/want" || :
	diff "$work/want" "$work/b" || fail "no-hw-pins: $case"
done
echo "ok: with no-hw-pins, or without /boot, board leaves out GPIO 503, 505 and 451 and nothing else"

tracer=
# --- USB gadget. configfs makes some directories by itself; "mkdir" does here.
usb_root() {
	new_root sleep
	mkdir -p "$r/sys/kernel/config/usb_gadget" "$r/sys/class/udc/4340000.usb" "$r/sys/bus/platform/drivers/dwc2"
	stub mkdir <<-'EOF'
		/bin/mkdir "$@" || exit 1
		for d; do
			case "$d" in
			*g0) /bin/mkdir "$d/strings" "$d/configs" "$d/functions" "$d/os_desc" ;;
			*ncm.usb0) /bin/mkdir -p "$d/os_desc/interface.ncm" ;;
			*rndis.usb0) /bin/mkdir -p "$d/os_desc/interface.rndis" ;;
			*mass_storage.disk0) /bin/mkdir "$d/lun.0" ;;
			*c.1) /bin/mkdir "$d/strings" ;;
			esac
		done
	EOF
}
tree() { # every attribute and link with its content
	(cd "$r" && find sys/kernel/config sys/bus proc/cviusb -type f -exec sh -c 'for f; do echo "$f $(od -An -v -tx1 "$f" | tr -d " \n")"; done' _ {} +
		find sys/kernel/config -type l -exec sh -c 'for f; do echo "$f -> $(readlink "$f")"; done' _ {} +) | sort
}
count=0
partition=$(printf '/dev/mmcblk0p3\n' | od -An -v -tx1 | tr -d ' \n')
names='sys/kernel/config/usb_gadget/g0/strings/0x409/(manufacturer|product)'
for mode in S03usbdev S03usbhid; do
	for flags in "" "BIOS" "usb.notwakeup" "usb.ncm" "usb.rndis0" "usb.ncm usb.rndis0" "usb.disk0" \
		"usb.disk0=/data/x.img" "usb.disk0 usb.disk0.ro" "disable_hid usb.disk0" "usb.vid=0x1234 usb.pid=0x5678" \
		"usb.rndis0 usb.disk0 BIOS"; do
		for actions in start "start stop" "start stop start" "start restart_phy" "start stop_start" "start restart"; do
			for side in a b; do
				usb_root
				for flag in $flags; do
					case "$flag" in
					*=*) echo "${flag#*=}" > "$r/boot/${flag%%=*}" ;;
					*) : > "$r/boot/$flag" ;;
					esac
				done
				if [ $side = a ]; then script=$U/$mode; else script=$I/$mode; fi
				for action in $actions; do in_root $script "$action" > "$work/log" 2>&1 || :; done
				tree > "$work/$side"
			done
			# An empty /boot/usb.disk0 meant partition 3: it is never shown.
			sed -i "s,^\(sys/kernel/config/.*/lun.0/file\) $partition\$,,; /^\$/d" "$work/a"
			! grep -q "$partition" "$work/b" || fail "partition 3 is shown: $mode, $flags"
			# The only other difference: the names of the maker and the product.
			[ "$(grep -cE "$names" "$work/a")" = 2 ] && [ "$(grep -cE "$names" "$work/b")" = 2 ] || fail "usb: names"
			sed -i -E "s,^($names) (7369706565640a|4e616e6f4b564d0a)\$,\1 476c7575720a," "$work/a" # sipeed, NanoKVM: Gluur
			same "usb: $mode, $flags, $actions"
			[ "$(wc -l < "$work/a")" -gt 12 ] || fail "usb: empty tree"
			count=$((count + 1))
		done
	done
done
# The files above hold the sum of all writes. In the kernel each write replaces
# the value, so the single writes have to be the same too.
tracer=in_root_proc
for mode in S03usbdev S03usbhid; do
	for flags in "" "BIOS usb.ncm usb.rndis0 usb.disk0"; do
		for side in a b; do
			usb_root
			for flag in $flags; do : > "$r/boot/$flag"; done
			if [ $side = a ]; then script=$U/$mode; else script=$I/$mode; fi
			trace $script start | grep '^/sys/kernel/config' | sort > "$work/$side"
		done
		sed -i -E 's,^(/sys/kernel/config/usb_gadget/g0/strings/0x409/(manufacturer|product)) .*,\1 "Gluur\\n",' "$work/a"
		sed -i '/lun.0\/file "\/dev\/mmcblk0p3/d' "$work/a"
		same "usb writes: $mode, $flags"
		grep -q 'report_desc ".\{60,\}"' "$work/b" || fail "no HID descriptor in the trace"
	done
done
tracer=
for disk in /dev/mmcblk0p3 /dev/mmcblk0p4 /dev/mmcblk0 /data/link; do
	usb_root
	mkdir -p "$r/data"
	ln -s /dev/mmcblk0p3 "$r/data/link"
	echo $disk > "$r/boot/usb.disk0"
	in_root $I/S03usbdev start > "$work/log" 2>&1 || :
	[ -d "$r/sys/kernel/config/usb_gadget/g0/functions/mass_storage.disk0" ] || fail "no drive"
	[ ! -s "$r/sys/kernel/config/usb_gadget/g0/functions/mass_storage.disk0/lun.0/file" ] || fail "$disk is shown to the host"
done
for script in S03usbdev S03usbhid; do
	for action in start stop restart stop_start restart_phy; do
		usb_root
		sed -i 's/^usb_by_server=no$/usb_by_server=yes/' "$r/etc/conf.d/gluur"
		in_root $I/$script $action > "$work/log" 2>&1 || fail "usb_by_server: $(cat "$work/log")"
		[ -z "$(find "$r/sys/kernel/config/usb_gadget" "$r/sys/bus/platform/drivers/dwc2" -mindepth 1)" ] && [ ! -s "$r/proc/cviusb/otg_role" ] ||
			fail "$script $action touches the server's USB device"
	done
done
echo "ok: no part of the card is shown to the host; with usb_by_server=yes the scripts do nothing"
echo "ok: and with the same single writes, the HID descriptors in one piece"
echo "ok: usb-gadget leaves the same gadget as S03usbdev and S03usbhid, but for maker and product, in $count cases"

# --- file systems. tests/qemu.py of the image repository does this for real.
fs_root() { # partitions "name:major:minor:start:size", root device number, blocks of the system
	new_root parted mke2fs resize2fs mount umount swapon sleep sync e2fsck blockdev mknod chattr logger
	stub mountpoint <<-EOF
		case "\$1 \$2" in
		"-d /") echo $2 ;;
		*) exit 1 ;;
		esac
	EOF
	stub dumpe2fs <<-EOF
		case "\$2" in
		*p2) echo "Block count:              ${3:-65536}" ;;
		*) cat /super 2> /dev/null; exit ${unreadable:-0} ;;
		esac
	EOF
	# The kernel shows the new partition where parted was told to make it.
	stub parted <<-'EOF'
		[ "$1 $2" = "-s /dev/mmcblk0" ] || exit 1
		set -- $3
		p=/sys/class/block/mmcblk0p4
		mkdir -p $p
		echo 179:4 > $p/dev
		echo "${4%s}" > $p/start
		echo $((${5%s} - ${4%s} + 1)) > $p/size
	EOF
	for p in $1; do
		IFS=: read -r name major minor first size <<-EOF
			$p
		EOF
		mkdir -p "$r/sys/class/block/$name"
		echo "$major:$minor" > "$r/sys/class/block/$name/dev"
		echo "$first" > "$r/sys/class/block/$name/start"
		echo "$size" > "$r/sys/class/block/$name/size"
	done
}
calls() { trace "$@" | sed -n 's/^run //p' | tr -d '",' | grep -E '^(parted|mke2fs|resize|mount |swapon|e2fsck)' > "$work/b" || :; }
big="mmcblk0:179:0:0:62333952"
p2="mmcblk0p2:179:2:98304:4161536"
p3="mmcblk0p3:179:3:65536:32768"
p4="mmcblk0p4:179:4:4259840:58073088"
new=var/lib/gluur/new-data

fs_root "$big $p2 $p3" 179:2
calls /usr/lib/gluur/fs start
grep -q '^resize2fs /dev/mmcblk0p2$' "$work/b" || fail "system not grown: $(cat "$work/b")"
! grep -qE '^(parted|mke2fs)' "$work/b" || fail "fs changes partitions"
fs_root "$big $p2 $p3" 179:2 524288
calls /usr/lib/gluur/fs start
! grep -q '^resize2fs' "$work/b" || fail "system grown twice"

data_case() { # what, expected: made kept refused
	calls /usr/lib/gluur/data start
	made=no mounted=no
	grep -q '^mke2fs .*/dev/mmcblk0p4$' "$work/b" && made=yes
	grep -q '^mount -t ext4 -o nosuidnodevnoexecnoatime /dev/mmcblk0p4 /data$' "$work/b" && mounted=yes
	case "$2" in
	made) want="yes yes" ;;
	kept) want="no yes" ;;
	refused) want="no no" ;;
	esac
	[ "$made $mounted" = "$want" ] || fail "data: $1: $(cat "$work/b" "$work/log")"
	grep -q '^/data: ' "$work/log" || fail "data: $1: nothing in the log"
	[ "$2" = refused ] || [ ! -e "$r/$new" ] || fail "data: $1: the note is still there"
}
used="Filesystem volume name:   GLUUR-DATA
Last mount time:          Fri Dec 25 12:00:00 2026
Block count:              7259136
Block size:               4096"
fs_root "$big $p2 $p3" 179:2
data_case "empty card" made
grep -q '^parted -s /dev/mmcblk0 mkpart primary ext4 4259840s 62332927s$' "$work/b" || fail "place: $(cat "$work/b")"
fs_root "$big $p2 $p3 $p4" 179:2
mkdir -p "$r/var/lib/gluur"; echo "4259840 58073088" > "$r/$new"
data_case "cut while formatting" made
fs_root "$big $p2 $p3 $p4" 179:2
mkdir -p "$r/var/lib/gluur"; echo "4259840 58073088" > "$r/$new"; echo "$used" > "$r/super"
data_case "a note, but in use before" kept
fs_root "$big $p2 $p3" 179:2
echo "$used" > "$r/super"
data_case "new image on a used card" kept
fs_root "$big $p2 $p3 $p4" 179:2
mkdir -p "$r/var/lib/gluur"; echo "4259840 1000" > "$r/$new"
data_case "a note for another place" kept
fs_root "$big $p2 $p3 $p4" 179:2
data_case "no note" kept
fs_root "$big $p2 $p3 $p4" 179:2
stub e2fsck <<-'EOF'
	exit 4
EOF
data_case "damaged" refused
unreadable=1
fs_root "$big $p2 $p3 $p4" 179:2
unreadable=0
data_case "another file system" refused
! grep -q '^e2fsck' "$work/b" || fail "e2fsck on another file system"
fs_root "$big $p2 $p3 $p4" 179:4
data_case "started from partition 4" refused
fs_root "$big" 0:30
data_case "not started from the card" refused
for size in 3872256 4259840 4782080; do
	fs_root "mmcblk0:179:0:0:$size $p3 mmcblk0p2:179:2:98304:$((size < 4259840 ? size - 98304 : 4161536))" 179:2
	data_case "small card, $size" refused
	! grep -q '^parted' "$work/b" || fail "partition on a small card"
	grep -q 'card is too small' "$work/log" || fail "small card: $(cat "$work/log")"
done
fs_root "$big $p2" 179:2
data_case "no partition 3" refused
! grep -q '^parted' "$work/b" || fail "partition with another number"
fs_root "$big mmcblk0p2:179:2:65536:4194304 mmcblk0p3:179:3:4259840:58073088" 179:2
data_case "older layout" refused
! grep -qE '^(parted|e2fsck)' "$work/b" && grep -q 'older layout' "$work/log" || fail "older layout: $(cat "$work/log")"
echo "ok: fs grows the system once; data formats only what it just made, and says why it does not"

# --- names and addresses
new_root ip hostname
trace /usr/lib/gluur/identity > "$work/b"
hash=$(printf 'UID: 01234567_89abcdef\n' | sha512sum | cut -c 1-4)
mac=48:da:35:6f:${hash%??}:${hash#??}
grep -q "\"address\", \"$mac\"" "$work/b" || fail "mac: $(cat "$work/b")"
[ "$(cat "$r/etc/hostname")" = "gluur-$hash" ] && grep -q "127.0.1.1.*gluur-$hash" "$r/etc/hosts" || fail hostname
[ "$(cat "$r/device_key")" = 0123456789abcdef ] || fail "device_key"
printf 'my-kvm\r\n' > "$r/boot/hostname"
printf '02:00:00:00:00:01\r\n' > "$r/boot/eth.mac"
trace /usr/lib/gluur/identity > "$work/b"
grep -q '"address", "02:00:00:00:00:01"' "$work/b" && [ "$(cat "$r/etc/hostname")" = my-kvm ] &&
	[ "$(grep -c 127.0.1.1 "$r/etc/hosts")" = 1 ] || fail "names from /boot"
echo "ok: hostname, MAC address and device_key"

# --- the name for mDNS, with a stand-in for avahi that finds "gluur" taken
new_root hostname
sed -i 's/^STEP=30 /STEP=1 /' "$r/usr/lib/gluur/mdns"
cat > "$r/usr/sbin/avahi-daemon" <<-'EOF'
	#!/bin/sh
	case "$1" in
	-c) [ -e /avahi ] ;;
	-k) rm /avahi ;;
	-f)
		: > /avahi
		name=$(sed -n 's/^host-name=//p' "$2")
		echo "asked for $name" >> /names
		echo "Server startup complete. Host name is $name.local. Local service cookie is 1." >&2
		if [ "$name" = gluur ] && [ -e /taken ]; then
			sleep 0.5
			echo "Host name conflict, retrying with gluur-2" >&2
			echo "Server startup complete. Host name is gluur-2.local. Local service cookie is 1." >&2
		fi
		while [ -e /avahi ]; do sleep 0.2; done
		;;
	esac
EOF
chmod 755 "$r/usr/sbin/avahi-daemon"
printf '#!/bin/sh\necho "$*" >> /said\n' > "$r/stubs/logger"
printf '#!/bin/sh\n[ ! -e /address ] || echo "    inet 192.0.2.7/24"\n' > "$r/stubs/ip"
printf '#!/bin/sh\necho own-name\n' > "$r/stubs/hostname"
chmod 755 "$r/stubs/logger" "$r/stubs/ip" "$r/stubs/hostname"
mkdir -p "$r/var/lib/gluur"
stored=$r/var/lib/gluur/mdns-name
mdns() { # seconds
	rm -f "$r/names" "$r/said"
	in_root_proc sh -c "/etc/init.d/S50avahi-daemon start; sleep $1; cp /run/gluur-avahi.conf /conf; /etc/init.d/S50avahi-daemon stop; sleep 0.5" > "$work/log" 2>&1
	asked=$(cat "$r/names")
}
: > "$r/taken"
mdns 4
[ "$asked" = "asked for gluur" ] && [ ! -e "$stored" ] || fail "mdns: without an address: $asked $(cat "$stored")"
: > "$r/address"
mdns 5
[ "$(cat "$stored")" = gluur-2 ] && grep -q 'Host name conflict' "$r/said" || fail "mdns: name taken: $(cat "$stored" "$r/said" "$work/log")"
rm "$r/taken"
mdns 3
[ "$asked" = "asked for gluur-2" ] && [ "$(cat "$stored")" = gluur-2 ] || fail "mdns: stored name: $asked"
echo 'x y;z' > "$stored"
mdns 1
[ "$asked" = "asked for gluur" ] || fail "mdns: damaged name: $asked"
rm "$stored"
echo my-kvm > "$r/boot/hostname"
mdns 4
[ "$asked" = "asked for own-name" ] && [ ! -e "$stored" ] || fail "mdns: name of the owner: $asked"
rm "$r/boot/hostname"
grep -qx 'enable-dbus=no' "$r/conf" && ! grep -q '^use-ipv6=no' "$r/conf" || fail "mdns: settings for the Go server"
sed -i 's/^gluur_server=.*/gluur_server=rust/' "$r/etc/conf.d/gluur"
mdns 1
[ "$(grep -cxE 'use-ipv6=no|publish-aaaa-on-ipv4=no' "$r/conf")" = 2 ] && [ "$(grep -c '^use-ipv6=' "$r/conf")" = 1 ] || fail "mdns: IPv4 only"
sed -i 's/^gluur_listen=.*/gluur_listen=[::]:443/' "$r/etc/conf.d/gluur"
mdns 1
grep -qx 'use-ipv6=yes' "$r/conf" || fail "mdns: IPv6"
echo "ok: mdns: gluur, or the next free name, which stays; the name of the owner; IPv6 only if the server has it"

# --- /boot/no-wifi: no driver is loaded
new_root
mkdir -p "$r/boot"
sed -n '/^start()/,/^}/p' rootfs/etc/init.d/gluur-wifi > "$work/wifi-start"
grep -q 'kmod wifi' "$work/wifi-start" || fail "the Wi-Fi service changed"
for flag in no yes; do
	sed "s,/boot/no-wifi,$work/no-wifi,; s,/usr/lib/gluur/kmod,echo kmod,; s,/etc/init.d/S30wifi,echo S30wifi,; s,sleep 1,:," "$work/wifi-start" > "$work/wifi-$flag"
	if [ $flag = yes ]; then : > "$work/no-wifi"; else rm -f "$work/no-wifi"; fi
	{ printf '%s() { :; }\n' einfo ebegin eend; cat "$work/wifi-$flag"; echo start; } > "$work/wifi-run"
	dash "$work/wifi-run" > "$work/wifi-out-$flag" || :
done
grep -q '^kmod wifi' "$work/wifi-out-no" || fail "Wi-Fi drivers without no-wifi"
[ ! -s "$work/wifi-out-yes" ] || fail "no-wifi: $(cat "$work/wifi-out-yes")"
echo "ok: with /boot/no-wifi no Wi-Fi driver is loaded"

# --- the start log
new_root
stub mountpoint <<-EOF
	exit 0
EOF
stub rc-status <<-EOF
	echo "services listed"
EOF
mkdir -p "$r/boot/log" "$r/tmp" "$r/etc/kvm"
echo keep > "$r/boot/log/notes.txt"
echo secret-word > "$r/etc/kvm/wifi.pass"
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do
	rm -rf "$r/run/gluur"
	in_root /usr/lib/gluur/bootlog early 2> /dev/null
	if [ $n = 12 ]; then in_root /usr/lib/gluur/bootlog wait 0 2> /dev/null; else in_root /usr/lib/gluur/bootlog late 2> /dev/null; fi
done
[ "$(cd "$r/boot/log" && echo *)" = "notes.txt start-0008.txt start-0009.txt start-0010.txt start-0011.txt start-0012.txt" ] ||
	fail "bootlog keeps: $(ls "$r/boot/log")"
grep -q "end of the start" "$r/boot/log/start-0011.txt" && grep -q "services listed" "$r/boot/log/start-0011.txt" || fail "bootlog late"
grep -q "DID NOT REACH" "$r/boot/log/start-0012.txt" || fail "bootlog wait"
! grep -rq secret-word "$r/boot/log" || fail "secret in the log"
echo "ok: bootlog keeps the last five starts and says when a start did not finish"

# --- Ethernet, in a real network with a second host (10.7.0.9 and DHCP)
eth_case() { # file eth.nodhcp or "", expected address, expected gateway, expected name server
	new_root
	ln -sf ../tmp/resolv.conf "$r/etc/resolv.conf"
	[ -z "$1" ] || printf '%b' "$1" > "$r/boot/eth.nodhcp"
	mkdir -p "$r/tmp"
	cat > "$r/udhcpd.conf" <<-EOF
		start 10.7.0.100
		end 10.7.0.100
		interface peer0
		lease_file /tmp/leases
		pidfile /tmp/udhcpd.pid
		option subnet 255.255.255.0
		option router 10.7.0.9
		option dns 10.7.0.8 10.7.0.7
		option domain example.test
	EOF
	cat > "$r/net.sh" <<-'EOF'
		mount -t proc proc /proc
		nsenter -t $PEER -n sh -c 'ip addr add 10.7.0.9/24 dev peer0; ip link set peer0 up; : > /tmp/leases; [ -n "$DHCP" ] && udhcpd /udhcpd.conf'
		ip link set eth0 up
		sleep 1
		/usr/lib/gluur/eth start
		sleep 3
		ip -4 -o addr show dev eth0 | awk '{print $4}'
		ip route show | awk '$1 == "default" {print $3}'
		awk '/nameserver/{print $2}' /etc/resolv.conf | tr '\n' ' '
		echo
		[ -L /etc/resolv.conf ] && echo link
		cat /tmp/udhcpd.pid 2> /dev/null | xargs -r kill
		/usr/lib/gluur/eth stop
	EOF
	in_machine DHCP="${DHCP:-}" sh /net.sh > "$work/b" 2> "$work/log" || :
	printf '%s\n%s\n%s \nlink\n' "$2" "$3" "$4" > "$work/a"
	diff "$work/a" "$work/b" || { cat "$work/log"; fail "eth: $1"; }
}
DHCP=1 eth_case "" 10.7.0.100/24 10.7.0.9 "10.7.0.8 10.7.0.7"
eth_case "10.7.0.20/24 10.7.0.9\n" 10.7.0.20/24 10.7.0.9 10.7.0.9
eth_case "\n10.7.0.9/24\r\n 10.7.0.21/24 \r\n10.7.0.22" 10.7.0.21/24 10.7.0.1 10.7.0.1
eth_case "10.7.0.1/24" 10.7.0.1/24 10.7.0.254 10.7.0.254
eth_case "10.7.0.30/99" 10.7.0.30/16 10.7.0.1 10.7.0.1
echo "ok: eth: DHCP, fixed address, address in use skipped, computed gateway; resolv.conf stays a link"

# --- Wi-Fi with stand-ins for the radio programs
new_root ip wpa_supplicant hostapd udhcpd udhcpc killall
printf 'My net' > "$r/boot/wifi.ssid"
printf 'pass word 1' > "$r/boot/wifi.pass"
trace $I/S30wifi start > "$work/b"
grep -q 'run "wpa_supplicant", "-B", "-i", "wlan0"' "$work/b" || fail "no wpa_supplicant"
grep -q '"udhcpc", "-i", "wlan0"' "$work/b" || fail "no udhcpc for wlan0"
[ ! -e "$r/boot/wifi.pass" ] && [ "$(cat "$r/etc/kvm/wifi.pass")" = "pass word 1" ] || fail "wifi.pass not moved"
[ "$(stat -c %a "$r/etc/kvm/wifi.pass" "$r/etc/wpa_supplicant.conf" | sort -u)" = 600 ] || fail "Wi-Fi files can be read by others"
grep -q 'ssid="My net"' "$r/etc/wpa_supplicant.conf" && ! grep -q "pass word" "$r/etc/wpa_supplicant.conf" && ! grep -q "execve.*pass word" "$r/trace" || fail "wpa_supplicant.conf"
echo Gluur > "$r/kvmapp/kvm/ap.ssid"
echo 12345678 > "$r/kvmapp/kvm/ap.pass"
trace $I/S30wifi ap > "$work/b"
grep -q '"hostapd", "-B"' "$work/b" && grep -q '"udhcpd", "-S"' "$work/b" || fail "no access point"
grep -qx ssid=Gluur "$r/etc/hostapd.conf" && grep -qx wpa_passphrase=12345678 "$r/etc/hostapd.conf" || fail hostapd.conf
[ -e "$r/tmp/wifiap" ] || fail "no /tmp/wifiap"
trace $I/S30wifi stop > "$work/b"
[ ! -e "$r/tmp/wifiap" ] || fail "/tmp/wifiap left"
echo "ok: wifi: client, access point and stop"

# --- settings from the configuration partition. The card is a folder here and the
# program is made up; tests/qemu.py of the image repository does it for real.
conf_root() {
	new_root sync logger
	mkdir -p "$r/card" "$r/sys/class/block/mmcblk0p3" "$r/dev" "$r/var/lib" "$r/run"
	echo 179:3 > "$r/sys/class/block/mmcblk0p3/dev"
	: > "$r/dev/mmcblk0p3"
	: > "$r/dev/null"
	stub mknod <<-EOF
		: > /dev/mmcblk0p3
	EOF
	stub mountpoint <<-'EOF'
		[ "$1 $2" = "-d /" ] && echo 179:2
	EOF
	stub pidof <<-'EOF'
		[ "$1" = gluur ] && [ -e /running ]
	EOF
	stub mount <<-'EOF'
		case "$*" in
		"-t vfat -o ro,nodev,nosuid,noexec,umask=077 /dev/mmcblk0p3 /run/gluur-config")
			[ ! -e /unreadable ] && rmdir /run/gluur-config && ln -s /card /run/gluur-config ;;
		"-o remount,rw /run/gluur-config") echo x >> /writable; [ ! -e /readonly ] ;;
		*) echo "mount $*" >> /strange; exit 1 ;;
		esac
	EOF
	stub umount <<-'EOF'
		[ -L "$1" ] && rm "$1" && mkdir "$1"
	EOF
	program <<-'EOF'
		cp /want/* "$out/" 2> /dev/null
		rm -f "$from/gluur.toml" "$from/tls.key" "$from/tls.crt" "$from/authorized_keys"
	EOF
	mkdir "$r/want"
}
program() { # body
	{
		# shellcheck disable=SC2016
		printf '#!/bin/sh\n[ "$*" != "import-config --unreadable --state /var/lib/gluur/state" ] || { echo closed >> /runs; exit 0; }\n'
		# Never on the empty place where the partition should be.
		# shellcheck disable=SC2016
		printf '[ "$1 $2 $3 $4 $6" = "import-config --from /run/gluur-config --system-out --state" ] && [ -L "$3" ] || { echo wrong >> /runs; exit 9; }\n'
		# shellcheck disable=SC2016
		printf 'from=$3 out=$5 state=$7; echo import >> /runs; echo "a secret-word"\n'
		cat
	} > "$r/usr/bin/gluur"
	chmod 755 "$r/usr/bin/gluur"
}
conf() { # runs once and checks what must always be so
	rm -f "$r/run/gluur-hostname"
	in_root /usr/lib/gluur/config start > "$work/log" 2>&1 && status=0 || status=$?
	[ ! -L "$r/run/gluur-config" ] && [ ! -e "$r/strange" ] || fail "config: left mounted: $1"
	[ ! -e "$r/dev/mmcblk0p3" ] || fail "config: the partition can be shown to the host: $1"
	! grep -q secret-word "$work/log" || fail "config: a secret in the log: $1"
}
# What the program was asked to do since the last time.
runs() {
	[ "$(cat "$r/runs" 2> /dev/null | tr '\n' ' ')" = "$1" ] || fail "config: $2: the program was asked for: $(cat "$r/runs"), not $1"
	rm -f "$r/runs"
}
no_next() { ! grep -q '^Open https' "$r/card/result.txt" || fail "config: $1: result.txt says that the page can be used: $(cat "$r/card/result.txt")"; }
res() { grep -qF "$1" "$r/card/result.txt" || fail "config: result.txt should say: $1: $(cat "$r/card/result.txt" "$work/log")"; }
named() { [ "$(cat "$r/run/gluur-hostname" 2> /dev/null)" = "$1" ] || fail "config: hostname, not $1: $(cat "$work/log")"; }
keys=$r/root/.ssh/authorized_keys
out=$r/var/lib/gluur/state/system
for k in k1 k2; do ssh-keygen -q -t ed25519 -N '' -C $k -f "$work/$k"; done

conf_root
conf "empty partition"
runs "import " "without files"
[ -z "$(ls "$r/card")" ] && [ ! -e "$r/writable" ] || fail "config: writes to a card without files"
[ "$(stat -c %a "$r/var/lib/gluur" "$r/var/lib/gluur/state" "$out" | tr '\n' ' ')" = "755 755 700 " ] || fail "config: modes of the state"
echo x > "$r/card/gluur.toml.example"
conf "the example"
[ ! -e "$r/writable" ] || fail "config: writes to a card with nothing but the example"
rm "$r/card/gluur.toml.example"
for name in gluur.toml.txt GLUUR.TXT; do
	echo x > "$r/card/$name"
	rm -f "$r/writable"
	conf "wrong name"
	[ -e "$r/writable" ] || fail "config: the program cannot say that $name is a wrong name"
	rm "$r/card/$name"
done
rm "$r/usr/bin/gluur"
conf "no program, no files"
[ -z "$(ls "$r/card")" ] || fail "config: writes to a card without files"
echo "secret-word" > "$r/card/gluur.toml"
conf "no program"
res "cannot import settings"
[ "$(cat "$r/card/gluur.toml")" = secret-word ] || fail "config: files changed without the program"

conf_root
for i in 1 2; do
	echo x > "$r/card/gluur.toml"
	conf "what comes next, $i"
	[ "$(grep -c '^Open https' "$r/card/result.txt")" = 1 ] || fail "config: what comes next, $i: $(cat "$r/card/result.txt")"
done

conf_root
echo x > "$r/card/tls.key.old"
conf "left by a power cut"
[ -e "$r/writable" ] || fail "config: the rest of a power cut cannot be removed"
echo x > "$r/card/gluur.toml"
: > "$r/running"
conf "server runs"
runs "import " "server runs"

conf_root
echo x > "$r/card/gluur.toml"
echo kvm-1 > "$r/want/hostname"; printf '%s\r' "$(cat "$work/k1.pub")" > "$r/want/authorized_keys"
conf "all"
[ "$status" = 0 ] && cmp "$keys" "$work/k1.pub" && [ "$(stat -c %a "$keys" "$r/root/.ssh" | tr '\n' ' ')" = "600 700 " ] || fail "config: keys: $(cat "$work/log")"
named kvm-1
# At every start, whatever is with the card
cp "$work/k2.pub" "$keys"
: > "$r/unreadable"
runs "import " "all"
conf "damaged"
runs "closed " "cannot be mounted"
[ "$status" = 1 ] && cmp "$keys" "$work/k1.pub" || fail "config: not applied without the partition"
named kvm-1
rm -r "$r/sys/class/block/mmcblk0p3"
conf "no partition"
[ "$status" = 0 ] || fail "config: no partition"
named kvm-1
runs "" "without the partition"
# The keys of the image stay, and nothing is written twice
printf '%s\r\n' "$(cat "$work/k2.pub")" > "$r/boot/authorized_keys"
conf "keys in the image"
cat "$work/k1.pub" "$work/k2.pub" | cmp - "$keys" || fail "config: keys of the image"
before=$(stat -c %i "$keys")
conf "again"
[ "$(stat -c %i "$keys")" = "$before" ] || fail "config: the same keys are written again"
in_root /usr/lib/gluur/identity > "$work/b" 2>&1 || :
[ "$(cat "$r/etc/hostname")" = kvm-1 ] || fail "config: identity does not take the hostname"

# Values that the program should not have let through
long=$(printf '%064d' 0)
for bad in "hostname a b" "hostname -a" "hostname $long" "hostname ../x" "hostname " \
	"authorized_keys nonsense" "authorized_keys -----BEGIN OPENSSH PRIVATE KEY-----"; do
	conf_root
	mkdir -p "$out"
	printf '%s\n' "${bad#* }" > "$out/${bad%% *}"
	conf "$bad"
	named ""
	grep -q "NOT applied" "$work/log" && [ ! -e "$keys" ] || fail "config: accepted: $bad"
done
for link in hostname authorized_keys; do
	conf_root
	mkdir -p "$out"
	echo good > "$r/good"; cp "$work/k1.pub" "$r/good-keys"
	ln -s "/$([ $link = hostname ] && echo good || echo good-keys)" "$out/$link"
	conf "link"
	named ""
	grep -q "NOT applied: $link" "$work/log" && [ ! -e "$keys" ] || fail "config: follows a link: $link"
done

# The program refuses or hangs; what was there before is applied
conf_root
mkdir -p "$out"; echo before > "$out/hostname"
echo x > "$r/card/gluur.toml"
program <<-'EOF'
	exit 1
EOF
conf "refused"
[ "$status" = 1 ] || fail "config: refused"
named before
runs "import " "refused"
program <<-'EOF'
	printf 'Nothing was changed, because\r\n' > "$from/result.txt"
	exit 1
EOF
conf "a mistake"
no_next "a mistake"
# The file is gone, so the mistake is too.
rm "$r/card/gluur.toml"
program < /dev/null
conf "the mistake is gone"
! grep -q "Nothing was" "$r/card/result.txt" || fail "config: result.txt is still about the mistake"
res "Open https://gluur.local/"
rm -f "$r/writable" "$r/runs"
conf "nothing new"
[ ! -e "$r/writable" ] || fail "config: writes to the card without a reason"
runs "import " "nothing new"
# It ends in another way: nobody knows what was in the file.
echo x > "$r/card/gluur.toml"
program <<-'EOF'
	kill -9 $$
EOF
conf "crashes"
[ "$status" = 1 ] || fail "config: crashes"
runs "import closed " "crashes"
mv "$r/card/gluur.toml" "$r/card/Gluur.toml.txt"
conf "crashes with a wrong name"
runs "import closed " "crashes with a wrong name"
rm "$r/card/Gluur.toml.txt"
conf "crashes without a file"
runs "import " "crashes without a file"
echo x > "$r/card/gluur.toml"
program <<-'EOF'
	exec sleep 100
EOF
sed -i 's/^LIMIT=60 /LIMIT=1 /' "$r/usr/lib/gluur/config"
conf "hangs"
[ "$status" = 1 ] || fail "config: hangs"
runs "import closed " "hangs"
named before
conf_root
echo x > "$r/card/gluur.toml"
: > "$r/readonly"
conf "read only"
runs "import " "read only: the program remembers what it did"

# The power goes at each command after the import: it is all there at the next start
conf_root
echo kvm-1 > "$r/want/hostname"; cp "$work/k1.pub" "$r/want/authorized_keys"
echo x > "$r/card/gluur.toml"
rm -rf "$work/clean"
cp -a "$r" "$work/clean"
steps=0
for at in $(seq 1 150); do
	rm -rf "$r"; cp -a "$work/clean" "$r"
	for name in mv rm cp cat sync awk chmod umount; do
		[ $name = umount ] || rm -f "$r/stubs/$name"
		[ $name != umount ] || mv "$r/stubs/umount" "$r/umount"
		real=$(case $name in sync) echo : ;; umount) echo /umount ;; awk) echo /usr/bin/awk ;; *) echo /bin/$name ;; esac)
		stub $name <<-EOF
			echo >> /count # two can run at the same time
			[ ! -e /at ] || [ "\$(wc -l < /count)" -lt "\$(/bin/cat /at)" ] || kill -9 -1
			$real "\$@"
		EOF
	done
	echo "$at" > "$r/at"
	# Not as process 1, which could not be killed from inside.
	# shellcheck disable=SC2016
	in_root_proc sh -c '/usr/lib/gluur/config start; exit $?' > "$work/log" 2>&1 && ended=yes || ended=no
	rm -f "$r/at"
	rm -rf "$r/run/gluur-config"
	conf "cut at $at"
	cmp -s "$keys" "$work/k1.pub" && [ ! -e "$r/card/gluur.toml" ] || fail "config: cut at $at: $(cat "$work/log")"
	named kvm-1
	[ "$ended" = no ] || break
	steps=$at
done
[ "$steps" -gt 8 ] && [ "$steps" -lt 150 ] || fail "config: $steps places for a cut"
rm -rf "$work/clean"
echo "ok: config: runs the program when the partition is mounted, closes the setup when it is not; applies its files at each start if they are right, also after an end at each of $steps commands; no secret in the log"

# --- SSH, with the real sshd
new_root
mkdir -p "$r/etc/kvm" "$r/var/empty" "$r/var/lib/gluur"
ssh-keygen -q -t ed25519 -N '' -f "$work/key"
printf '%s\r\n' "$(cat "$work/key.pub")" > "$r/boot/keys"
cat > "$r/ssh.sh" <<-EOF
	mount -t proc proc /proc
	ip link set lo up
	S=/var/lib/gluur/state/system/ssh
	n() { sleep 1; echo "\$1 \$(pidof sshd | wc -w) \$(ls /etc/kvm)"; }
	$I/S50sshd start; n "no key"
	mkdir -p /var/lib/gluur/state/system; echo on > \$S; $I/S50sshd start; n "on without a key"
	mv /boot/keys /boot/authorized_keys
	echo off > \$S; $I/S50sshd start; n "off wins over the key"
	echo nonsense > \$S; $I/S50sshd start; n nonsense
	echo on > /good; ln -sf /good \$S; $I/S50sshd start; n link
	rm \$S; $I/S50sshd start; $I/S50sshd start; n "key in the image"
	stat -c %a /root/.ssh/authorized_keys /etc/ssh/ssh_host_ed25519_key
	/usr/sbin/sshd -T | tr A-Z a-z | grep -E '^(permitrootlogin|permitemptypasswords|passwordauthentication|kbdinteractiveauthentication) ' | sort
	grep -c . /root/.ssh/authorized_keys
	$I/S50sshd permanent_off; n permanent_off; cat \$S
	$I/S50sshd start; n start
	: > /boot/start_ssh_once; $I/S50sshd start; n once; ls /boot/start_ssh_once 2>&1
	$I/S50sshd stop; sleep 1
	$I/S50sshd permanent_on; n permanent_on; cat \$S
	$I/S50sshd stop
	printf 'Secret-1\nSecret-1\n' | passwd root > /dev/null 2>&1; grep -c '^root:\\$' /etc/shadow
EOF
in_machine sh /ssh.sh > "$work/b" 2>&1 || :
cat > "$work/a" <<-'EOF'
	SSH does not start
	no key 0 ssh_stop
	There is no key for SSH
	SSH does not start
	on without a key 0 ssh_stop
	SSH does not start
	off wins over the key 0 ssh_stop
	SSH does not start
	nonsense 0 ssh_stop
	SSH does not start
	link 0 ssh_stop
	ssh-keygen: generating new host keys: RSA ECDSA ED25519 MLDSA44-ED25519
	key in the image 1
	600
	600
	kbdinteractiveauthentication no
	passwordauthentication no
	permitemptypasswords no
	permitrootlogin prohibit-password
	1
	permanent_off 0 ssh_stop
	off
	SSH does not start
	start 0 ssh_stop
	once 1 ssh_stop
	ls: /boot/start_ssh_once: No such file or directory
	permanent_on 1
	on
	1
EOF
sed -i 's/ *$//' "$work/b"
same "ssh"
echo "ok: ssh: off without a key in the image, keys only, host keys at the first start, ssh_stop, start_ssh_once, permanent_on/off, passwd from standard input"
