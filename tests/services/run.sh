#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Runs the scripts of the root file system in throw-away copies of it, next to
# upstream's own scripts (tests/services/upstream, unchanged). Hardware is
# plain files; strace records the commands and the writes in order.
#
#   ROOT  an unpacked x86-64 root of build-rootfs.sh with strace added
#         (tests/make-root.sh makes it); it is copied, not changed
#   CC    a compiler for this machine that can link statically, for gluur-card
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
release=5.10.0-test # of the kernel, for the scripts

new_root() {
	rm -rf "$r"
	cp -a "$ROOT" "$r"
	rm "$r/etc/resolv.conf"
	: > "$r/etc/resolv.conf"
	: > "$r/etc/profile" # S00kmod reads it, and it would take /stubs out of PATH
	(umask 022 && cd "$r/var/lib/gluur" && mkdir -p state versions board log misc seedrng && mkdir -m 700 ssh)
	mkdir -p "$r/run"
	mkdir -p "$r/upstream" "$r/stubs" "$r/sys/class/cvi-base" "$r/proc/cviusb" "$r/sys/kernel/config"
	cp "$here"/upstream/* "$r/upstream/"
	chmod 755 "$r"/upstream/*
	echo "UID: 01234567_89abcdef" > "$r/sys/class/cvi-base/base_uid"
	: > "$r/proc/cviusb/otg_role"
	echo "echo $release" | stub uname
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

# Upstream's script knows the GPIO lines by the global numbers of Linux 5.10, and ours by chip and line. A trace has
# the global numbers, and only for a line of the right chip. The other lines keep the folder of the chip.
for n in 371:0:19 451:2:3 502:3:22 503:3:23 504:3:24 505:3:25 506:3:26 507:3:27; do
	IFS=: read -r old chip line <<-EOF
		$n
	EOF
	echo "s,^/sys/class/gpio/chip$chip/gpio$line/,/sys/class/gpio/gpio$old/,"
	printf 's,^(/sys/class/gpio/)chip%s/(un)?(export ")%s([^0-9]),\\1\\2\\3%s\\4,\n' "$chip" "$line" "$old"
done > "$work/numbers"

# The commands and the writes to /sys, /proc and /etc/kvm, a link, in order.
trace() {
	rm -f "$r/trace"
	${tracer:-in_root} strace -f -qq -y -s 200 -e trace=execve,write,writev -e signal=none -o /trace "$@" > "$work/log" 2>&1 || :
	# An attribute gets its value in one write, or the last piece replaces it.
	! grep -E 'writev\([0-9]*</(sys|proc)/' "$r/trace" || fail "a value in pieces: $*"
	sed -n -e 's|^[0-9]* *execve("/stubs/\([^"]*\)", \[\(.*\)\], 0x.*|run \2|p' \
		-e 's|^[0-9]* *write([0-9]*<\(/sys/[^>]*\)>, \(".*"\), [0-9]*).*|\1 \2|p' \
		-e 's|^[0-9]* *write([0-9]*<\(/var/lib/gluur/board/[^>]*\)>, \(".*"\), [0-9]*).*|\1 \2|p' \
		-e 's|^[0-9]* *write([0-9]*<\(/proc/[^>]*\)>, \(".*"\), [0-9]*).*|\1 \2|p' "$r/trace" |
		sed -e 's/, 0x[0-9a-f]* .*$//' -e '/^run "uname"/d' | sed -E -f "$work/numbers"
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

release=7.3.0-test
new_root insmod
trace /usr/lib/gluur/kmod start > "$work/a"
release=5.10.0-test
# The order is that of the kernel's own list.
for m in soph_sys soph_base soph_mipi_rx soph_vi soph_vpss soph_vcodec soph_jpeg soph_vc_driver nk_srtp; do
	more=
	[ $m != soph_vc_driver ] || more=', "MaxVencChnNum=9", "MaxVdecChnNum=9"'
	echo "run \"insmod\", \"/mnt/system/ko/$m.ko\"$more"
done > "$work/b"
same "kernel modules of Linux 7"
new_root
! in_root /usr/lib/gluur/kmod start > "$work/log" 2>&1 || fail "missing modules are no failure"
[ "$(grep -c '^cannot load ' "$work/log")" = 22 ] || fail "not each missing module is named: $(cat "$work/log")"
echo "ok: kmod loads the nine modules that the server needs with Linux 7, and says which one is missing"

# Files with only the text that a module has about itself.
fake_module() { # file, parameter
	mkdir -p "${1%/*}"
	printf 'license=GPL\0parm=%s:some text\0parmtype=%s:int\0' "$2" "$2" > "$1"
}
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
# The numbers of the card: AIC8800D80, AIC8800DC, AIC8800D80X2
for case in "0xc8a1 0x0082 aic_fw_path|" "0xc8a1 0xc08d aic_fw_path|aic8800DC" "0xc8a1 0x2082 aic_fw_path|aic8800D80X2" "0xc8a1 0xc08d testmode|" \
	"0xc8a1 0xc08d aic_fw_path no-firmware|" "0x024c 0xb733 aic_fw_path|" "none none aic_fw_path|"; do
	read -r vendor device parameter firmware <<-EOF
		${case%|*}
	EOF
	want=${case#*|}
	new_root insmod
	mkdir -p "$r/sys/bus/sdio/devices" "$r/sys/module"
	if [ "$vendor" != none ]; then
		mkdir "$r/sys/bus/sdio/devices/mmc1:0001:1"
		echo "$vendor" > "$r/sys/bus/sdio/devices/mmc1:0001:1/vendor"
		echo "$device" > "$r/sys/bus/sdio/devices/mmc1:0001:1/device"
	fi
	[ -n "$firmware" ] || mkdir -p "$r/lib/firmware/aic8800_sdio/aic8800DC" "$r/lib/firmware/aic8800_sdio/aic8800D80X2"
	fake_module "$r/mnt/system/ko/aic8800_bsp.ko" "$parameter"
	trace /usr/lib/gluur/kmod wifi > "$work/b"
	[ -z "$want" ] || want=", \"aic_fw_path=/lib/firmware/aic8800_sdio/$want\""
	grep -qxF "run \"insmod\", \"/mnt/system/ko/aic8800_bsp.ko\"$want" "$work/b" && [ "$(wc -l < "$work/b")" = 4 ] || fail "aic_fw_path: $case: $(cat "$work/b" "$work/log")"
done
# The kernel of the board looks for a chip only when it is asked. Without one no driver is loaded.
for chip in yes no; do
	new_root insmod sleep
	mkdir -p "$r/sys/bus/sdio/devices" "$r/sys/module" "$r/sys/class/mmc_host/mmc0" "$r/sys/class/mmc_host/mmc1"
	: > "$r/sys/class/mmc_host/mmc1/rescan"
	[ $chip = no ] || mkdir "$r/sys/bus/sdio/devices/mmc1:0001:1"
	status=0
	in_root /usr/lib/gluur/kmod wifi > /dev/null 2>&1 || status=$?
	[ "$(cat "$r/sys/class/mmc_host/mmc1/rescan")" = 1 ] || fail "nobody asks the bus for a Wi-Fi chip"
	trace /usr/lib/gluur/kmod wifi > "$work/b"
	loads=$(grep -c '"insmod"' "$work/b" || :)
	case $chip in
	yes) [ "$loads" -gt 0 ] && [ $status != 3 ] || fail "a Wi-Fi chip, but no driver" ;;
	no) [ "$loads" = 0 ] && [ $status = 3 ] || fail "Wi-Fi drivers without a chip: $status $(cat "$work/b")" ;;
	esac
done
# In Linux 7 the driver of the slot starts again. The slot of the SD card has no "no-sd".
for chip in yes no; do
	new_root insmod sleep
	mkdir -p "$r/sys/bus/sdio/devices" "$r/sys/module" "$r/sys/class/mmc_host" "$r/sys/drivers/sdhci"
	for n in 0 1; do
		mkdir -p "$r/sys/slot$n.mmc/of_node" "$r/sys/slot$n.mmc/host/mmc$n"
		ln -s ../../slot$n.mmc/host/mmc$n "$r/sys/class/mmc_host/mmc$n"
		ln -s ../../../slot$n.mmc "$r/sys/slot$n.mmc/host/mmc$n/device"
		ln -s ../drivers/sdhci "$r/sys/slot$n.mmc/driver"
	done
	: > "$r/sys/slot1.mmc/of_node/no-sd"
	: > "$r/sys/drivers/sdhci/unbind"
	: > "$r/sys/drivers/sdhci/bind"
	[ $chip = no ] || mkdir "$r/sys/bus/sdio/devices/mmc1:0001:1"
	tracer=in_root_proc
	trace /usr/lib/gluur/kmod wifi > "$work/b"
	tracer=
	grep '^/sys/' "$work/b" > "$work/log" || :
	printf '/sys/drivers/sdhci/%s "slot1.mmc\\n"\n' unbind bind | diff - "$work/log" || fail "the slot for Wi-Fi: $(cat "$work/b")"
	loads=$(grep -c '"insmod"' "$work/b" || :)
	case "$chip $loads" in "yes 0" | "no "[1-9]*) fail "Wi-Fi in Linux 7, chip $chip: $loads drivers" ;; esac
done
echo "ok: without a Wi-Fi chip no Wi-Fi driver is loaded"
echo "ok: aic8800_bsp gets the folder with the firmware of the AIC8800DC and AIC8800D80X2, if it has the parameter"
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
	for n in 371 451 502 503 504 505 506 507; do
		mkdir -p "$r/sys/class/gpio/gpio$n" # for upstream's script
	done
	# For ours: the folders of Linux 7, in an order that is not that of the addresses.
	for n in 0:5021000:19 1:3022000: 2:3021000:3 3:3020000:22 3:3020000:23 3:3020000:24 3:3020000:25 3:3020000:26 3:3020000:27; do
		IFS=: read -r chip label n <<-EOF
			$n
		EOF
		mkdir -p "$r/sys/class/gpio/chip$chip${n:+/gpio$n}"
		echo "$label.gpio" > "$r/sys/class/gpio/chip$chip/label"
	done
	# The directories cannot appear by themselves here, so they are there from
	# the start, and the check for them is taken out.
	# shellcheck disable=SC2016
	sed -i 's/\[ -e "$chip\/gpio$n" \] || //' "$r/usr/lib/gluur/board"
	# shellcheck disable=SC2016
	! grep -q -- '-e "$chip' "$r/usr/lib/gluur/board" || fail "the check for a line is still in board"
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
			if [ $side = a ]; then script=$U/S15kvmhwd; else script=/usr/lib/gluur/board; fi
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
trace /usr/lib/gluur/board start | sed -n 's/.*"devmem", "\(0x[0-9A-F]*\)".*/\1/p' | sort | tr '\n' ' '
echo
echo "ok: board makes the same commands and writes as S15kvmhwd in $count cases, and never presses power or reset"

# Without the chip of the buttons nothing else is taken for it.
board_root "" beta ue
echo other.gpio > "$r/sys/class/gpio/chip3/label"
trace /usr/lib/gluur/board start > "$work/b"
grep -q '^GPIO A23: there is no chip 3020000.gpio$' "$work/log" || fail "a missing GPIO chip is not named: $(cat "$work/log")"
[ "$(grep '^/sys/class/gpio/' "$work/b" | grep -cv '/gpio451/\|export "451')" = 0 ] || fail "a missing GPIO chip: $(cat "$work/b")"
grep -q '/gpio451/value' "$work/b" || fail "a missing GPIO chip: the others are not used"
echo "ok: without the GPIO chip of the buttons, board says so and uses no other line"

for case in "beta|0" "pcie|0" "alpha|0" "pcie|1"; do
	hw=${case%|*}
	unmounted=0
	for side in a b; do
		[ $side = a ] || unmounted=${case#*|}
		board_root "" "$hw" ue
		[ "$side $unmounted" != "b 0" ] || : > "$r/boot/no-hw-pins"
		trace /usr/lib/gluur/board start | grep -v '^run "mountpoint"' > "$work/$side"
	done
	unmounted=0
	grep -q 'gpio503' "$work/a" || fail "no-hw-pins: nothing to compare with"
	# What is left out is these lines and no others.
	grep -vE 'gpio(503|505|451)/|export "(503|505|451)|0x0300105C|0x03001054' "$work/a" > "$work/want" || :
	diff "$work/want" "$work/b" || fail "no-hw-pins: $case"
done
# The boot loader shows a picture on the display.
for case in "|beta" "|pcie" "|alpha" "4-0x2b|" "5-0x3c|" "1-0x3d|"; do
	for side in a b; do
		board_root "${case%|*}" "${case#*|}" ""
		[ -z "${case#*|}" ] || echo ue > "$r/etc/kvm/hdmi_version"
		line="gluur.system=a gluur.start=kept"
		[ $side = a ] || line="$line gluur.screen=cube"
		echo "x $line" > "$r/line"
		sed -i 's,/proc/cmdline,/line,' "$r/usr/lib/gluur/board"
		trace /usr/lib/gluur/board start > "$work/$side"
	done
	sed 's,\(gpio502/direction "\)out,\1high,' "$work/a" > "$work/want"
	diff "$work/want" "$work/b" || fail "a picture: $case"
	case $case in *alpha* | 1-*) ;; *) grep -q 'gpio502/direction "high' "$work/b" || fail "a picture: $case: cleared" ;; esac
	! grep -q 'gpio502/.*"\(out\|0\)' "$work/b" || fail "a picture: $case: low"
done
echo "ok: with a picture of the boot loader, board never pulls the reset line of the display low, and does all else as before"

echo "ok: with no-hw-pins, or without /boot, board leaves out GPIO A23, A25 and B3 and nothing else"

# The image for the NanoKVM Lite has a mark.
lite='gpio(503|505|507|502|371)/|export "(503|505|507|502|371)|0x0300105C|0x03001054|"insmod"'
for case in "|beta|start" "|beta|re-init" "|pcie|start" "|alpha|start" "|alpha|re-init"; do
	IFS='|' read -r devices hw action <<-EOF
		$case
	EOF
	for side in a b; do
		board_root "$devices" "$hw" ue
		[ $side = a ] || echo nanokvm-lite > "$r/etc/gluur-board"
		trace /usr/lib/gluur/board "$action" > "$work/$side"
	done
	grep -q 'gpio503' "$work/a" && grep -q '0x0300105C' "$work/a" || fail "Lite: nothing to compare with"
	grep -vE "$lite" "$work/a" > "$work/want" || :
	diff "$work/want" "$work/b" || fail "Lite: $case"
	[ "$hw" = alpha ] || grep -q 'gpio451/value' "$work/b" || fail "Lite: $case: 451 has to be as on the Cube"
done
# Also while the board is not known yet: then nothing looks for a display, and the rest is as on a Cube.
for devices in "" "4-0x2c" "4-0x2b 4-0x44" "4-0x2b"; do
	for side in a b; do
		board_root "$devices" "" ""
		[ $side = a ] || echo nanokvm-lite > "$r/etc/gluur-board"
		trace /usr/lib/gluur/board start > "$work/$side"
		cat "$r"/etc/kvm/hw "$r"/etc/kvm/hdmi_version > "$work/found.$side" 2> /dev/null || :
	done
	! grep -E "$lite|\"-ry\", \"[15]\"" "$work/b" || fail "Lite: a pin of the header is used: $devices"
	grep -q 'gpio506/value' "$work/b" && grep -q 'gpio451/value' "$work/b" || fail "Lite: Wi-Fi or HDMI chip: $devices"
	diff "$work/found.a" "$work/found.b" || fail "Lite: other findings: $devices"
done
# A mark that is damaged or not known changes nothing.
for mark in "" nanokvm nanokvm-lit nanokvm-lite2 "nanokvm-lite x" "nanokvm-lite
nanokvm-lite" "NanoKVM-Lite" link; do
	for side in a b; do
		board_root "" beta ue
		if [ $side = a ]; then :
		elif [ "$mark" = link ]; then echo nanokvm-lite > "$r/etc/x"; ln -s x "$r/etc/gluur-board"
		else echo "$mark" > "$r/etc/gluur-board"; fi
		trace /usr/lib/gluur/board start > "$work/$side"
	done
	same "a mark that is not known: $mark"
done
echo "ok: with the mark of the NanoKVM Lite, board leaves the buttons and the display alone and finds the same hardware; another mark counts as none"

# One image for both boards with the RV1106: the device tree says which one it is.
for case in "jetkvm,jetkvm-v2|jetkvm" "jetkvm,jetkvm-v2-sdmmc|jetkvm" "luckfox,picokvm|picokvm" "x,y|same" "|same"; do
	for mark in jetkvm picokvm nanokvm-lite; do
		board_root "" beta ue
		echo $mark > "$r/etc/gluur-board"
		[ -z "${case%|*}" ] || printf '%s\0rockchip,rv1106g3\0rockchip,rv1106\0' "${case%|*}" > "$r/tree"
		sed -i 's,^TREE=.*,TREE=/tree,' "$r/usr/lib/gluur/common.sh"
		want=${case#*|}
		[ "$want" != same ] && [ $mark != nanokvm-lite ] || want=$mark
		is=$(unshare -Ur chroot "$r" /bin/sh -c '. /usr/lib/gluur/common.sh; marked_board')
		[ "$is" = "$want" ] || fail "device tree '${case%|*}' with the mark $mark: $is"
	done
done
echo "ok: a JetKVM and a PicoKVM are told apart by the device tree, and other boards never look there"

tracer=
# --- file systems, with stand-ins for the programs that need a real card. images/nanokvm/tests of gluur/gluur does this for real.
fs_root() { # partitions "name:start:size"
	new_root mke2fs mount umount sync e2fsck blockdev mknod logger
	stub mountpoint <<-EOF
		exit 1
	EOF
	stub losetup <<-'EOF'
		case "$1" in
		-f) echo /dev/loop0 ;;
		-d) ;;
		*) echo "losetup $*" >> /places ;;
		esac
	EOF
	stub dumpe2fs <<-EOF
		[ "\$2" != /dev/loop0 ] || { cat /super 2> /dev/null; exit; }
		exit ${unreadable:-0}
	EOF
	stub gluur-card <<-'EOF'
		[ "$1" = link ] || exit 1
		p=/sys/class/block/mmcblk0p$2
		mkdir -p $p
		echo "179:$2" > $p/dev; echo "$3" > $p/start; echo "$4" > $p/size
		echo "link $2 $3 $4" >> /places
	EOF
	for p in $1; do
		IFS=: read -r name first size <<-EOF
			$p
		EOF
		mkdir -p "$r/sys/class/block/$name"
		echo "179:0" > "$r/sys/class/block/$name/dev"
		echo "$first" > "$r/sys/class/block/$name/start"
		echo "$size" > "$r/sys/class/block/$name/size"
	done
}
calls() { trace "$@" | sed -n 's/^run //p' | tr -d '",' | grep -E '^(losetup -o|mke2fs|gluur-card|mount |e2fsck)' > "$work/b" || :; }
# The order of these is what makes a power cut harmless.
order() { cut -d ' ' -f 1,2 "$work/b" | tr '\n' ',' ; }
big="mmcblk0:0:62333952"
p7="mmcblk0p7:692224:524288"
p8="mmcblk0p8:1216512:2097152"
p9="mmcblk0p9:3313664:59019264"

fs_root "$big $p7"
rm -rf "$r/var/lib/gluur"; mkdir "$r/var/lib/gluur"
calls /usr/lib/gluur/state start
[ "$(order)" = "losetup -o,mke2fs -q,gluur-card link,e2fsck -p,mount -t," ] || fail "state: first start: $(cat "$work/b" "$work/log")"
grep -q '^mke2fs .* -L GLUUR-STATE .* /dev/loop0 262144$' "$work/b" && grep -qx "gluur-card link 8 1216512 2097152" "$work/b" &&
	grep -qx "losetup -o 622854144 /dev/loop0 /dev/mmcblk0" "$work/b" || fail "state: place: $(cat "$work/b")"
[ "$(cd "$r/var/lib/gluur" && echo *) $(stat -c %a "$r/var/lib/gluur/ssh")" = "board log misc seedrng ssh state versions 700" ] || fail "state: folders"
[ ! -e "$r/run/gluur-state-lost" ] && grep -q localhost "$r/etc/hosts" || fail "state: said to be lost"
fs_root "$big $p7 $p8"
calls /usr/lib/gluur/state start
[ "$(order)" = "e2fsck -p,mount -t," ] || fail "state: later start: $(cat "$work/b")"
# What cannot be repaired, a full card, another layout: RAM, and everybody knows
for case in "$big $p7 $p8|exit 8" "$big|" "mmcblk0:0:3200000 $p7|"; do
	fs_root "${case%|*}"
	echo "${case#*|}" | stub e2fsck
	calls /usr/lib/gluur/state start
	[ -e "$r/run/gluur-state-lost" ] && [ "$(tail -n 1 "$work/b" | cut -d ' ' -f 1-3)" = "mount -t tmpfs" ] || fail "state: $case: $(cat "$work/b" "$work/log")"
	! grep -q '^mke2fs' "$work/b" || fail "state: formatted: $case"
	grep -q 'NOT USED' "$work/log" || fail "state: says nothing: $case"
done
fs_root "$big $p7 $p8"
stub e2fsck <<-'EOF'
	case "$1" in -p) exit 4 ;; *) exit 1 ;; esac
EOF
calls /usr/lib/gluur/state start
[ "$(order)" = "e2fsck -p,e2fsck -f,mount -t," ] && [ ! -e "$r/run/gluur-state-lost" ] || fail "state: repair: $(cat "$work/b")"

data_case() { # what, expected: made kept used refused
	calls /usr/lib/gluur/data start
	case "$2" in
	made) want="losetup -o,mke2fs -q,gluur-card link,e2fsck -p,mount -t," ;;
	kept) want="gluur-card link,e2fsck -p,mount -t," ;;
	used) want="e2fsck -p,mount -t," ;;
	refused) want=$3 ;;
	esac
	[ "$(order)" = "$want" ] || fail "data: $1: $(cat "$work/b" "$work/log")"
	[ "$2" = refused ] || grep -qx 'mount -t ext4 -o nosuidnodevnoexecnoatime /dev/mmcblk0p9 /data' "$work/b" || fail "data: $1: not mounted: $(cat "$work/b")"
	grep -q '^/data: ' "$work/log" || fail "data: $1: nothing in the log"
}
used="Filesystem volume name:   GLUUR-DATA
Last mount time:          Fri Dec 25 12:00:00 2026
Block count:              7259136
Block size:               4096"
fs_root "$big $p7 $p8"
data_case "empty card" made
grep -qx 'gluur-card link 9 3313664 59019264' "$work/b" && grep -q '^mke2fs .* -L GLUUR-DATA .* /dev/loop0 7377408$' "$work/b" || fail "data: place: $(cat "$work/b")"
fs_root "$big $p7 $p8"
echo "$used" > "$r/super"
data_case "new image on a used card" kept
fs_root "$big $p7 $p8"
echo "$used" | sed 's/7259136/7377409/' > "$r/super"
data_case "a larger one than the card" made
fs_root "$big $p7 $p8"
echo "$used" | sed 's/Fri.*/n\/a/' > "$r/super"
data_case "never mounted" made
fs_root "$big $p7 $p8 $p9"
data_case "later start" used
fs_root "$big $p7 $p8 $p9"
stub e2fsck <<-'EOF'
	exit 4
EOF
data_case "damaged" refused "e2fsck -p,"
unreadable=1
fs_root "$big $p7 $p8 $p9"
unreadable=0
data_case "another file system" refused ""
fs_root "$big $p7"
data_case "no partition 8" refused ""
fs_root "mmcblk0:0:3800000 $p7 $p8"
data_case "small card" refused ""
grep -q 'card is too small' "$work/log" || fail "small card: $(cat "$work/log")"
fs_root "$big $p7 $p8"
stub mke2fs <<-'EOF'
	exit 1
EOF
data_case "formatting fails" refused "losetup -o,mke2fs -q,"
echo "ok: state and data make the file system first and then the partition, never format one that exists, and say why something is not used"

# --- names and addresses
new_root ip hostname
trace /usr/lib/gluur/identity > "$work/b"
hash=$(printf 'UID: 01234567_89abcdef\n' | sha512sum | cut -c 1-4)
mac=48:da:35:6f:${hash%??}:${hash#??}
grep -q "\"address\", \"$mac\"" "$work/b" || fail "mac: $(cat "$work/b")"
[ "$(cat "$r/var/lib/gluur/hostname")" = "gluur-$hash" ] && grep -q "127.0.1.1.*gluur-$hash" "$r/etc/hosts" || fail hostname
printf 'my-kvm\r\n' > "$r/boot/hostname"
printf '02:00:00:00:00:01\r\n' > "$r/boot/eth.mac"
trace /usr/lib/gluur/identity > "$work/b"
grep -q '"address", "02:00:00:00:00:01"' "$work/b" && [ "$(cat "$r/var/lib/gluur/hostname")" = my-kvm ] &&
	[ "$(grep -c 127.0.1.1 "$r/etc/hosts")" = 1 ] || fail "names from /boot"
echo erase > "$r/var/lib/gluur/boot-not-erased"
rm "$r/var/lib/gluur/hostname"
trace /usr/lib/gluur/identity > "$work/b"
grep -q "\"address\", \"$mac\"" "$work/b" && [ "$(cat "$r/var/lib/gluur/hostname")" = "gluur-$hash" ] || fail "names of an old owner on /boot: $(cat "$work/b")"
rm "$r/var/lib/gluur/boot-not-erased"
echo "ok: hostname and MAC address, not those on /boot while a reset could not erase them"

# --- the number of the chip is missing, because a video module did not load
uid=$r/sys/class/cvi-base/base_uid
is_address() { # address, what
	trace /usr/lib/gluur/identity > "$work/b"
	grep -q "\"address\", \"$1\"" "$work/b" || fail "MAC address, $2: $(cat "$work/b" "$work/log")"
}
new_root ip hostname
mkdir -p "$r/sys/class/net/eth0"; echo ae:93:16:84:15:9a > "$r/sys/class/net/eth0/address"
is_address "$mac" "with the number"
mv "$uid" "$work/uid"
is_address "$mac" "without the number"
[ "$(cat "$r/var/lib/gluur/hostname")" = "gluur-$hash" ] || fail "hostname without the number"
echo "UID: 00000000_00000000" > "$uid"
is_address "$mac" "the number is only zeros"
rm "$r/var/lib/gluur/mac" "$uid"
is_address "$mac" "the first start of this version, only the hostname is there"
echo damaged > "$r/var/lib/gluur/mac"
is_address "$mac" "a damaged file"
rm "$r/var/lib/gluur/mac" "$r/var/lib/gluur/hostname"
is_address ae:93:16:84:15:9a "a new device"
echo 02:00:00:00:00:02 > "$r/sys/class/net/eth0/address"
is_address ae:93:16:84:15:9a "a new device, second start"
cp "$work/uid" "$uid"
is_address "$mac" "the number is back"
grep -q '^	need .*gluur-kmod' "$r/etc/init.d/gluur-identity" || fail "gluur-identity does not wait for the modules"
echo "ok: without the number of the chip eth0 keeps its address, also at the first start of this version"

# --- a new name while the system runs
state_name=$r/var/lib/gluur/state/system/hostname
rename_root() {
	new_root ip hostname
	mkdir -p "$r/var/lib/gluur/state/system" "$r/sys/class/net/eth0"
	echo ae:93:16:84:15:9a > "$r/sys/class/net/eth0/address"
	stub hostname <<-'EOF'
		if [ $# = 0 ]; then cat /name; else echo "$1" > /name; fi
	EOF
	stub ip <<-'EOF'
		echo "$*" >> /ip
	EOF
	printf '#!/bin/sh\necho "$*" >> /mdns\n' > "$r/usr/lib/gluur/mdns"
	in_root /usr/lib/gluur/identity > "$work/log" 2>&1 || fail "rename: the start: $(cat "$work/log")"
	rm -f "$r/ip" "$r/mdns"
	cp "$r/var/lib/gluur/mac" "$work/mac"
}
renames() { # name in the file, name in use afterwards, owner or own, what
	[ "$1" = - ] || printf '%s' "$1" > "$state_name"
	in_root /usr/lib/gluur/identity name > "$work/log" 2>&1 || fail "rename: $4: $(cat "$work/log")"
	[ "$(cat "$r/name") $(cat "$r/var/lib/gluur/hostname")" = "$2 $2" ] || fail "rename: $4: $(cat "$r/name" "$r/var/lib/gluur/hostname")"
	[ "$(grep -c "^127.0.1.1	$2\$" "$r/etc/hosts") $(wc -l < "$r/etc/hosts")" = "1 3" ] || fail "rename: $4: hosts: $(cat "$r/etc/hosts")"
	[ ! -e "$r/ip" ] && cmp "$r/var/lib/gluur/mac" "$work/mac" || fail "rename: $4: eth0 or its address was touched"
	[ "$(cat "$r/mdns" 2> /dev/null)" = change ] || fail "rename: $4: mdns $(cat "$r/mdns")"
	# The chosen name and the default are two files, and neither can be read as the other.
	if [ "$3" = owner ]; then want=$2; else want=none; fi
	[ "$(cat "$r/run/gluur-hostname" 2> /dev/null || echo none)" = "$want" ] || fail "rename: $4: the chosen name: $(cat "$r/run/gluur-hostname")"
	[ "$(cat "$r/run/gluur-hostname-default")" = "default gluur" ] || fail "rename: $4: the default: $(cat "$r/run/gluur-hostname-default")"
	rm -f "$r/mdns"
}
line='
'
rename_root
renames "first$line" first owner "a name"
renames "Second-2" Second-2 owner "another one"
renames "Second-2$line" Second-2 owner "the same again"
renames "$line" "gluur-$hash" own "an empty line"
renames "kvm-beef$line" kvm-beef owner "four digits at the end"
rm "$state_name"
renames - "gluur-$hash" own "no file"
renames "kept$line" kept owner "before the wrong ones"
# shellcheck disable=SC2016
for bad in "a b" -a a- "$(printf '%064d' 0)" ../x "a${line}b" 'a;b' 'a$(b)' "a.b" "$(printf '\303\251')" "$(printf '%0200d' 0)"; do
	renames "$bad$line" "gluur-$hash" own "a wrong name: $bad"
done
rm "$state_name"; echo linked > "$r/other"; ln -s /other "$state_name"
renames - "gluur-$hash" own "a link"
rm "$state_name"; mkdir "$state_name"
renames - "gluur-$hash" own "a folder"
rmdir "$state_name"
# A power cut while something was stored
echo half > "$r/var/lib/gluur/hostname.new"; echo half > "$r/run/gluur-hosts.new"
renames "whole$line" whole owner "after a power cut"
# The next start gives the same name and address.
next() { # name, what
	rm -rf "$r/ip" "$r/run"; mkdir "$r/run" # as after a restart
	in_root /usr/lib/gluur/config start > "$work/log" 2>&1 || :
	in_root /usr/lib/gluur/identity >> "$work/log" 2>&1 || :
	[ "$(cat "$r/name")" = "$1" ] && grep -q "address $mac\$" "$r/ip" || fail "rename: the next start, $2: $(cat "$r/name" "$r/ip" "$work/log")"
	rm -f "$r/ip"
}
next whole "a name"
echo > "$state_name"
next "gluur-$hash" "empty again"

# The number of the chip is missing: digits in a name of the owner are never those of the address.
uid=$r/sys/class/cvi-base/base_uid
rename_root
rm "$uid"
renames "kvm-beef" kvm-beef owner "without the number"
next kvm-beef "without the number"
renames "" "gluur-$hash" own "without the number, from the address"
renames "gluur-beef" gluur-beef owner "like one of ours"
rm "$r/var/lib/gluur/mac"
rm -rf "$r/ip" "$r/run"; mkdir "$r/run"
in_root /usr/lib/gluur/config start > "$work/log" 2>&1 || :
in_root /usr/lib/gluur/identity >> "$work/log" 2>&1 || :
grep -q "address ae:93:16:84:15:9a$" "$r/ip" || fail "rename: the owner's digits became the address: $(cat "$r/ip")"

# "system-apply now" does it last, and a wrong name does not count as its error.
rename_root
echo "from-the-page" > "$state_name"
in_root /usr/lib/gluur/system-apply now > "$work/log" 2>&1 && status=0 || status=$?
[ "$(cat "$r/name")" = from-the-page ] || fail "rename: system-apply: $(cat "$work/log")"
echo "a b" > "$state_name"
in_root /usr/lib/gluur/system-apply now > "$work/log" 2>&1 && again=0 || again=$?
[ "$again $(cat "$r/name")" = "$status gluur-$hash" ] || fail "rename: system-apply, a wrong name: $again, $status: $(cat "$work/log")"
# What is announced without a chosen name, also while there is one. "is_hostname" takes no line of that file.
for case in "||gluur" "my-kvm||my-kvm" "|kvm|kvm-$hash" "my-kvm|kvm|my-kvm" "a b||gluur"; do
	IFS='|' read -r boot_name boot_prefix want <<-EOF
		$case
	EOF
	rename_root
	[ -z "$boot_name" ] || echo "$boot_name" > "$r/boot/hostname"
	[ -z "$boot_prefix" ] || echo "$boot_prefix" > "$r/boot/hostname.prefix"
	for chosen in chosen ''; do
		echo "$chosen" > "$state_name"
		rm -rf "$r/run"; mkdir "$r/run"
		in_root /usr/lib/gluur/config start > "$work/log" 2>&1 || :
		in_root /usr/lib/gluur/identity >> "$work/log" 2>&1 || :
		[ "$(cat "$r/run/gluur-hostname-default")" = "default $want" ] || fail "rename: the default, $case, $chosen: $(cat "$r/run/gluur-hostname-default")"
		[ "$(cat "$r/run/gluur-hostname" 2> /dev/null)" = "$chosen" ] || fail "rename: chosen, $case: $(cat "$r/run/gluur-hostname")"
	done
done
# shellcheck disable=SC2016
in_root sh -c '. /usr/lib/gluur/common.sh; ! is_hostname "$(cat /run/gluur-hostname-default)"' || fail "rename: the default counts as a name"
echo "ok: a new hostname counts at once and at the next start, empty is the one from the chip, a damaged one too; eth0 and its address never change"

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
		[ ! -e /address ] || echo "Registering new address record for 192.0.2.7 on eth0.IPv4." >&2
		echo "Server startup complete. Host name is $name.local. Local service cookie is 1." >&2
		if [ "$name" = gluur ] && [ -e /taken ]; then
			sleep 0.5
			echo "Withdrawing address record for 192.0.2.7 on eth0." >&2
			echo "Host name conflict, retrying with gluur-2" >&2
			sleep 0.5
			[ ! -e /address ] || echo "Registering new address record for 192.0.2.7 on eth0.IPv4." >&2
			echo "Server startup complete. Host name is gluur-2.local. Local service cookie is 1." >&2
		fi
		while [ -e /avahi ]; do
			[ ! -e /say ] || { cat /say >&2; rm /say; }
			sleep 0.2
		done
		;;
	esac
EOF
chmod 755 "$r/usr/sbin/avahi-daemon"
printf '#!/bin/sh\necho "$*" >> /said\n' > "$r/stubs/logger"
printf '#!/bin/sh\necho own-name\n' > "$r/stubs/hostname"
chmod 755 "$r/stubs/logger" "$r/stubs/hostname"
stored=$r/var/lib/gluur/mdns-name
mdns() { # seconds
	rm -f "$r/names" "$r/said"
	in_root_proc sh -c "/usr/lib/gluur/mdns start; sleep $1; cp /run/gluur-avahi.conf /conf; /usr/lib/gluur/mdns stop; sleep 0.5" > "$work/log" 2>&1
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
grep -qx 'enable-dbus=no' "$r/conf" || fail "mdns: D-Bus"
[ "$(grep -cxE 'use-ipv6=no|publish-aaaa-on-ipv4=yes' "$r/conf")" = 2 ] && [ "$(grep -c '^use-ipv6=' "$r/conf")" = 1 ] || fail "mdns: IPv4 only"
sed -i 's/^gluur_listen=.*/gluur_listen=[::]:443/' "$r/etc/conf.d/gluur"
mdns 1
grep -qx 'use-ipv6=yes' "$r/conf" || fail "mdns: IPv6"
# --- a new hostname while it runs
rm -f "$stored" "$r/taken"
sed -i 's/^gluur_listen=.*/gluur_listen=0.0.0.0:443/' "$r/etc/conf.d/gluur"
stub hostname <<-'EOF'
	cat /name
EOF
cat > "$r/change.sh" <<-'EOF'
	now() { sleep "${2:-1}"; echo "$1: $(cat /run/gluur-name 2> /dev/null || echo none)"; }
	name() { if [ -z "$1" ]; then rm -f /run/gluur-hostname; else echo "$1" > /run/gluur-hostname; fi; echo "${1:-gluur-1234}" > /name; /usr/lib/gluur/mdns change; }
	echo gluur-1234 > /name
	name early; now "the service is off"
	name ''
	/usr/lib/gluur/mdns start; now start
	name one; now one
	name two; now two
	before=$(wc -l < /names)
	name two; now "the same" 0
	[ "$(wc -l < /names)" = "$before" ] || echo "started again for nothing"
	name gluur; now "taken" 2
	name three & name three & wait; now "two at once"
	name ''; now "the own one"
	pkill -9 -f 'avahi-daemon -f'; rm -f /avahi; now "killed"
	name ''; now "after that"
	/usr/lib/gluur/mdns stop; now stopped
	name four; now "still off"
	[ "$(pgrep -f 'avahi-daemon|mdns' | wc -l)" = 0 ] || { echo "left over"; ps; }
EOF
: > "$r/taken"
echo gluur-3 > "$stored"
in_root_proc sh /change.sh > "$work/b" 2> "$work/log" || :
cat > "$work/a" <<-'EOF'
	the service is off: none
	start: gluur-3.local
	one: one.local
	two: two.local
	the same: two.local
	taken: gluur-2.local
	two at once: three.local
	the own one: gluur-3.local
	killed: none
	after that: gluur-3.local
	stopped: none
	still off: none
EOF
same "mdns: a new hostname: $(cat "$work/log")"
rm -f "$r/avahi" "$r/run/gluur-hostname"
echo "ok: mdns: a new hostname is announced at once, also the next free one; nothing happens for the same name or while the service is off"
# --- the file with the name, for the display
rm -f "$stored" "$r/taken"
sed -i 's/^gluur_listen=.*/gluur_listen=0.0.0.0:443/' "$r/etc/conf.d/gluur"
cat > "$r/names.sh" <<-'EOF'
	now() { sleep "${2:-1}"; echo "$1: $(cat /run/gluur-name 2>&1 | sed 's/.*No such file.*/none/') $(ls /run/gluur-name.new 2> /dev/null)"; }
	say() { echo "$*" > /say; }
	/usr/lib/gluur/mdns start; now start
	say "Registering new address record for fe80::1 on eth0.*."; now "a second address"
	say "Withdrawing address record for 192.0.2.7 on eth0."; now "one left"
	say "Withdrawing address record for fe80::1 on eth0."; now "no address"
	say "Registering new address record for 127.0.0.1 on lo.IPv4."; now "only loopback"
	say "Registering new address record for 192.0.2.70 on eth0.IPv4."; now "address again"
	say "Host name conflict, retrying with gluur-7"; now conflict
	say "Server startup complete. Host name is gluur-7.local. Local service cookie is 2."; now "another name"
	/usr/lib/gluur/mdns stop; now stopped
	/usr/lib/gluur/mdns start; now "started again"
	pkill -9 -f 'avahi-daemon -f'; now killed
EOF
printf '192.0.2.7\n' > "$r/address"
in_root_proc sh /names.sh > "$work/b" 2> "$work/log" || :
cat > "$work/a" <<-'EOF'
	start: gluur.local
	a second address: gluur.local
	one left: none
	no address: none
	only loopback: none
	address again: gluur.local
	conflict: none
	another name: gluur-7.local
	stopped: none
	started again: gluur.local
	killed: none
EOF
sed -i 's/ *$//' "$work/b"
same "mdns: the file with the name"
[ "$(stat -c %a "$r/run")" != 777 ] || fail "mdns: who may write the name"
echo "ok: mdns: /run/gluur-name has the name while it is announced, also after a conflict; not without an address, stopped or killed"
echo "ok: mdns: gluur, or the next free name, which stays; the name of the owner; IPv6 only if the server has it"

# --- /boot/no-wifi: no driver is loaded
new_root
mkdir -p "$r/boot"
sed -n '/^start()/,/^}/p' "$here/../../rootfs/etc/init.d/gluur-wifi" > "$work/wifi-start"
grep -q 'kmod wifi' "$work/wifi-start" || fail "the Wi-Fi service changed"
for flag in no yes; do
	sed "s,/boot/no-wifi,$work/no-wifi,; s,/usr/lib/gluur/kmod,echo kmod,; s,sleep 1,:," "$work/wifi-start" > "$work/wifi-$flag"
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
mkdir -p "$r/tmp"
echo keep > "$r/var/lib/gluur/log/notes.txt"
echo secret-word > "$r/etc/kvm/wifi.pass"
for n in $(seq 1 17); do
	rm -rf "$r/run/gluur"
	in_root /usr/lib/gluur/bootlog early 2> /dev/null
	if [ "$n" = 17 ]; then in_root /usr/lib/gluur/bootlog wait 0 2> /dev/null; else in_root /usr/lib/gluur/bootlog late 2> /dev/null; fi
done
[ "$(cd "$r/var/lib/gluur/log" && echo *)" = "notes.txt$(for n in 08 09 10 11 12 13 14 15 16 17; do printf " start-00%s.txt" "$n"; done)" ] ||
	fail "bootlog keeps: $(ls "$r/var/lib/gluur/log")"
grep -q "end of the start" "$r/var/lib/gluur/log/start-0016.txt" && grep -q "services listed" "$r/var/lib/gluur/log/start-0016.txt" || fail "bootlog late"
grep -q "DID NOT REACH" "$r/var/lib/gluur/log/start-0017.txt" || fail "bootlog wait"
! grep -rq secret-word "$r/var/lib/gluur/log" || fail "secret in the log"
echo "ok: bootlog keeps the last ten starts and says when a start did not finish"

# --- Ethernet, in a real network with a second host (10.7.0.9 and DHCP)
eth_case() { # file eth.nodhcp or "", expected address, expected gateway, expected name server
	new_root
	ln -sf /run/gluur-net/resolv.conf "$r/etc/resolv.conf"
	mkdir -p "$r/run/gluur-net" # as net-guard does
	[ -z "${CHOSEN:-}" ] || echo "$CHOSEN" > "$r/boot/resolv.conf"
	[ -z "$1" ] || printf '%b' "$1" > "$r/boot/eth.nodhcp"
	[ -z "${UNERASED:-}" ] || echo erase > "$r/var/lib/gluur/boot-not-erased"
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
		option ntpsrv 10.7.0.6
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
		cat /run/gluur-net/ntp 2> /dev/null
		cat /tmp/udhcpd.pid 2> /dev/null | xargs -r kill
		/usr/lib/gluur/eth stop
	EOF
	in_machine DHCP="${DHCP:-}" sh /net.sh > "$work/b" 2> "$work/log" || :
	printf '%s\n%s\n%s \nlink\n' "$2" "$3" "$4" > "$work/a"
	[ -z "${DHCP:-}" ] || echo 10.7.0.6 >> "$work/a"
	diff "$work/a" "$work/b" || { cat "$work/log"; fail "eth: $1"; }
}
DHCP=1 eth_case "" 10.7.0.100/24 10.7.0.9 "10.7.0.8 10.7.0.7"
DHCP=1 CHOSEN="nameserver 192.0.2.53" eth_case "" 10.7.0.100/24 10.7.0.9 192.0.2.53
DHCP=1 UNERASED=1 CHOSEN="nameserver 192.0.2.53" eth_case "10.7.0.20/24 10.7.0.9\n" 10.7.0.100/24 10.7.0.9 "10.7.0.8 10.7.0.7"
eth_case "10.7.0.20/24 10.7.0.9\n" 10.7.0.20/24 10.7.0.9 10.7.0.9
eth_case "\n10.7.0.9/24\r\n 10.7.0.21/24 \r\n10.7.0.22" 10.7.0.21/24 10.7.0.1 10.7.0.1
eth_case "10.7.0.1/24" 10.7.0.1/24 10.7.0.254 10.7.0.254
eth_case "10.7.0.30/99" 10.7.0.30/16 10.7.0.1 10.7.0.1
echo "ok: eth: DHCP, fixed address, address in use skipped, computed gateway, name servers of the owner, not those that a reset could not erase; resolv.conf stays a link"

# --- settings from the configuration partition. The card is a folder here and the
# program is made up; tests/qemu.py of gluur/gluur does it for real.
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
out=$r/var/lib/gluur/state/system
ssh-keygen -q -t ed25519 -N '' -C k1 -f "$work/k1"
# "system-apply" checks and applies this one, see tests/login
keys=$out/authorized_keys

conf_root
conf "empty partition"
runs "import " "without files"
[ -z "$(ls "$r/card")" ] && [ ! -e "$r/writable" ] || fail "config: writes to a card without files"
# Also a folder that an older version left open
[ "$(stat -c %a "$r/var/lib/gluur" "$r/var/lib/gluur/state" "$out" | tr '\n' ' ')" = "755 700 700 " ] || fail "config: modes of the state"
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

# Nothing can be stored: the setup is closed and the card is left alone.
conf_root
echo x > "$r/card/gluur.toml"
: > "$r/run/gluur-state-lost"
conf "nothing can be stored"
runs "closed " "nothing can be stored"
[ "$status" = 1 ] && [ "$(ls "$r/card")" = gluur.toml ] || fail "config: nothing can be stored"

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
echo kvm-1 > "$r/want/hostname"; cp "$work/k1.pub" "$r/want/authorized_keys"
conf "all"
[ "$status" = 0 ] && cmp "$keys" "$work/k1.pub" || fail "config: keys: $(cat "$work/log")"
named kvm-1
# At every start, whatever is with the card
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
in_root /usr/lib/gluur/identity > "$work/b" 2>&1 || :
[ "$(cat "$r/var/lib/gluur/hostname")" = kvm-1 ] || fail "config: identity does not take the hostname"

# Values that the program should not have let through
long=$(printf '%064d' 0)
for bad in "hostname a b" "hostname -a" "hostname a-" "hostname $long" "hostname ../x"; do
	conf_root
	mkdir -p "$out"
	printf '%s\n' "${bad#* }" > "$out/${bad%% *}"
	conf "$bad"
	named ""
	grep -q "NOT applied" "$work/log" || fail "config: accepted: $bad"
done
for text in '' '\n'; do
	conf_root
	mkdir -p "$out"
	# shellcheck disable=SC2059
	printf "$text" > "$out/hostname"
	conf "no name"
	named ""
	! grep -q "NOT applied" "$work/log" || fail "config: an empty name is no mistake"
done
conf_root
mkdir -p "$out"
echo good > "$r/good"
ln -s /good "$out/hostname"
conf "link"
named ""
grep -q "NOT applied: hostname" "$work/log" || fail "config: follows a link"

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
	for name in mv rm cp cat sync chmod umount; do
		[ $name = umount ] || rm -f "$r/stubs/$name"
		[ $name != umount ] || mv "$r/stubs/umount" "$r/umount"
		real=$(case $name in sync) echo : ;; umount) echo /umount ;; *) echo /bin/$name ;; esac)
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
[ "$steps" -gt 5 ] && [ "$steps" -lt 150 ] || fail "config: $steps places for a cut"
rm -rf "$work/clean"
echo "ok: config: runs the program when the partition is mounted, closes the setup when it is not; applies its files at each start if they are right, also after an end at each of $steps commands; no secret in the log"

# --- The version in the start messages, before anything is mounted
new_root
hello() { # version, manifest, what it says
	rm -f "$r/etc/gluur-system-version" "$r/usr/share/gluur/manifest.txt"
	mkdir -p "$r/usr/share/gluur"
	[ "$1" = - ] || printf '%s\n' "$1" > "$r/etc/gluur-system-version"
	[ "$2" = - ] || printf '%b' "$2" > "$r/usr/share/gluur/manifest.txt"
	said=$(in_root /usr/lib/gluur/hello 2>&1) || fail "hello: $1, $2: ends with an error"
	[ "$said" = "$3" ] || fail "hello: $1, $2: $said"
}
hello 0.1.0-rc.7 'Gluur image\nfor: NanoKVM Cube, NanoKVM PCIe\nversion: 9\n' "Gluur 0.1.0-rc.7 for NanoKVM Cube and NanoKVM PCIe"
hello 1.2.3 'Gluur image\nfor: NanoKVM Lite\n' "Gluur 1.2.3 for NanoKVM Lite"
hello 1.2.3 'x\nfor: A, B, C\n' "Gluur 1.2.3 for A, B and C"
hello 1.2.3 'Gluur image\n' "Gluur 1.2.3"
hello 1.2.3 - "Gluur 1.2.3"
hello - 'for: NanoKVM Lite\n' ""
hello "" 'for: NanoKVM Lite\n' ""
[ "$(grep '^::sysinit:' "$r/etc/inittab" | grep -A1 'gluur/hello$')" = "::sysinit:/usr/lib/gluur/hello
::sysinit:/sbin/openrc sysinit" ] || fail "hello: init does not run it right before OpenRC"
echo "ok: the start messages begin with the version and the boards"

# --- SSH, with the real sshd
new_root
mkdir -p "$r/var/empty"
ssh-keygen -q -t ed25519 -N '' -f "$work/key"
printf '%s\r\n' "$(cat "$work/key.pub")" > "$r/keys"
# A remount with the options from /proc/mounts fails here: tmpfs shows the user outside of this machine.
mkdir -p "$r/stub"
# shellcheck disable=SC2016
printf '#!/bin/sh\nexec /bin/mount -t tmpfs "$1" "$2" boot "$3"\n' > "$r/stub/mount"
chmod 755 "$r/stub/mount"
cat > "$r/ssh.sh" <<-EOF
	mount -t proc proc /proc
	mount -t tmpfs -o ro boot /boot
	ip link set lo up
	S=/var/lib/gluur/state/system/ssh
	n() { sleep 1; echo "\$1 \$(pidof sshd | wc -w)"; }
	/usr/lib/gluur/ssh start; n "no key"
	mkdir -p /var/lib/gluur/state/system; echo on > \$S; /usr/lib/gluur/ssh start; n "on without a key"
	export PATH=/stub:\$PATH; mount -o remount,rw /boot; mv /keys /boot/authorized_keys
	echo off > \$S; /usr/lib/gluur/system-apply start > /dev/null 2>&1
	echo off > \$S; /usr/lib/gluur/ssh start; n "off wins over the key"
	echo nonsense > \$S; /usr/lib/gluur/ssh start; n nonsense
	echo on > /good; ln -sf /good \$S; /usr/lib/gluur/ssh start; n link
	rm \$S; /usr/lib/gluur/ssh start; /usr/lib/gluur/ssh start; n "key in the image"
	stat -c %a /run/gluur-system/authorized_keys /var/lib/gluur/ssh/ssh_host_ed25519_key
	/usr/sbin/sshd -T -h /var/lib/gluur/ssh/ssh_host_ed25519_key | tr A-Z a-z | grep -E '^(permitrootlogin|permitemptypasswords|passwordauthentication|kbdinteractiveauthentication) ' | sort
	grep -c . /run/gluur-system/authorized_keys
	echo off > \$S; /usr/lib/gluur/ssh stop; n off
	/usr/lib/gluur/ssh start; n start
	: > /boot/start_ssh_once; /usr/lib/gluur/ssh start; n once; ls /boot/start_ssh_once 2>&1; grep -c ' /boot tmpfs ro' /proc/mounts
	/usr/lib/gluur/ssh stop; n stop
	echo on > \$S; /usr/lib/gluur/ssh start; n on
	/usr/lib/gluur/ssh restart; n restart
	D=/var/lib/gluur/ssh; E=\$D/ssh_host_ecdsa_key
	keys() { ssh-keygen -l -f \$E | cut -d ' ' -f 1; ssh-keygen -y -f \$E | cut -d ' ' -f 1-2 > /pub; cut -d ' ' -f 1-2 \$E.pub | cmp - /pub; stat -c %a \$E; cksum < \$D/ssh_host_ed25519_key.pub | cmp - /ed; ls \$D | wc -l; }
	cksum < \$D/ssh_host_ed25519_key.pub > /ed; keys
	rm \$E \$E.pub; ssh-keygen -q -t ecdsa -b 256 -N '' -C '' -f \$E
	/usr/lib/gluur/ssh restart; keys; cksum < \$E > /ec
	/usr/lib/gluur/ssh restart; keys; cksum < \$E | cmp - /ec
	/usr/lib/gluur/ssh stop
EOF
in_machine sh /ssh.sh > "$work/b" 2>&1 || :
cat > "$work/a" <<-'EOF'
	SSH does not start
	no key 0
	There is no key and no password for SSH
	SSH does not start
	on without a key 0
	SSH does not start
	off wins over the key 0
	SSH does not start
	nonsense 0
	SSH does not start
	link 0
	key in the image 1
	600
	600
	kbdinteractiveauthentication no
	passwordauthentication no
	permitemptypasswords no
	permitrootlogin prohibit-password
	1
	off 0
	SSH does not start
	start 0
	once 1
	ls: /boot/start_ssh_once: No such file or directory
	1
	stop 0
	on 1
	restart 1
	384
	600
	4
	The ECDSA host key is a new one, with P-384
	384
	600
	4
	384
	600
	4
EOF
sed -i 's/ *$//' "$work/b"
same "ssh"
echo "ok: ssh: off without a key in the image, keys only, host keys at the first start, start_ssh_once, restart"

# --- the USB drive: what the page sees, the time in the mark, and "open"
new_root
W=$r/var/lib/gluur/state/system
mkdir -p "$W" "$r/boot"
truncate -s 60M "$r/card"
${CC:-cc} -O2 -static -o "$r/sbin/gluur-card" "$here/../../tools/card.c"
echo ' root=/dev/mmcblk0p2 gluur.system=a gluur.start=kept ' > "$r/proc/cmdline"
# shellcheck disable=SC2016 # the text of U-Boot, as it is
printf '%s\n' 'gluur_idle=15' 'gluur_wish=if test "${gluur_once}" = usb;then x;fi' 'sdboot=mmc dev 0;run gluur_drive;false' > "$r/boot/uEnv.txt"
printf '\000' >> "$r/boot/uEnv.txt"
# As our fip.bin is made: the lists, and U-Boot packed behind 32 bytes of its own header
fip() { # text in U-Boot
	python3 -I - "$r/boot/fip.bin" "$1" <<'P'
import lzma, struct, sys
fip = bytearray(16384)
struct.pack_into("<I", fip, 224, 4096)
struct.pack_into("<I", fip, 4096 + 68, 8192)
data = lzma.compress(b"x" * 4000 + sys.argv[2].encode() + b"y" * 4000, lzma.FORMAT_ALONE)
open(sys.argv[1], "wb").write(bytes(fip[:8192 + 32]) + data + bytes(500))
P
}
fip "Gluur SD card"
stub start-stop-daemon <<-'EOF'
	echo "$*" >> /restarts
EOF
stub logger <<-'EOF'
	:
EOF
drive() { in_root env GLUUR_CARD=/card /usr/lib/gluur/usb-drive "$@" > "$work/log" 2>&1; }
mark() { in_root env GLUUR_CARD=/card gluur-card "$@"; }
says() { cat "$r/run/gluur-usb-drive" 2> /dev/null || echo nothing; }
# shellcheck disable=SC2059 # a format
give() { (umask 077 && printf "$2" > "$W/$1"); }
asked() { [ -e "$r/restarts" ] && echo yes || echo no; }
is() { [ "$2" = "$3" ] || fail "usb drive: $1: $2, not $3: $(cat "$work/log")"; }
drive start || :
is "no mark" "$(says)" nothing
mark mark a no
drive start
is "the time of uEnv.txt" "$(says)" "minutes 15"
is "readable for the server" "$(stat -c %a "$r/run/gluur-usb-drive")" 644
give usb-drive-minutes '60\n'
drive now
is "the time of the page" "$(says) $(mark idle)" "minutes 60 60"
is "one write" "$(mark mark)" "2 a no"
drive now
is "the same again" "$(mark mark)" "2 a no"
for wrong in '2\n' '60' '60\n\n' '' 'open\n'; do
	give usb-drive-minutes "$wrong"
	drive now
	is "not a time: $wrong" "$(mark mark) $(mark idle)" "2 a no 60"
done
give usb-drive-minutes '0\n'
chmod 644 "$W/usb-drive-minutes"
drive now
is "readable by others" "$(mark idle)" 60
rm "$W/usb-drive-minutes"
give usb-drive-now 'open\n'
drive start
is "left over at a start" "$(mark mark) $(asked) $(ls "$W")" "2 a no no "
for wrong in 'open' 'shut\n' 'open\nopen\n'; do
	give usb-drive-now "$wrong"
	drive now || :
	is "not the request: $wrong" "$(mark mark) $(asked) $(ls "$W")" "2 a no no "
done
mark mark a yes
give usb-drive-now 'open\n'
drive now || :
is "an update waits" "$(mark mark) $(asked) $(ls "$W")" "3 a yes no "
mark mark a no
echo ' gluur.system=b gluur.start=trial ' > "$r/proc/cmdline"
give usb-drive-now 'open\n'
drive now || :
is "on trial" "$(mark mark) $(asked) $(ls "$W")" "4 a no no "
# The server has kept it
mark mark b no
mkdir -p "$r/proc/77"
printf 'gluur\000role\000update\000' > "$r/proc/77/cmdline"
give usb-drive-now 'open\n'
drive now || :
is "an update is written" "$(mark mark) $(asked) $(ls "$W")" "5 b no no "
rm -r "$r/proc/77"
give usb-drive-now 'open\n'
drive now
is "open" "$(mark mark) $(mark idle) $(asked) $(ls "$W")" "6 b usb 60 yes "
grep -q "usb-drive -- restart" "$r/restarts" || fail "usb drive: no restart"
rm "$r/restarts"
mark mark b no
for without in "boot file" "drive in it" uEnv; do
	fip "Gluur SD card"
	cp "$r/boot/uEnv.txt" "$work/env"
	case $without in
	"boot file") rm "$r/boot/fip.bin" ;;
	"drive in it") fip "Sipeed" ;;
	uEnv) echo 'sdboot=boot' > "$r/boot/uEnv.txt" ;;
	esac
	give usb-drive-now 'open\n'
	drive now || :
	is "without $without" "$(says) $(mark mark) $(asked) $(ls "$W")" "nothing 7 b no no "
	cp "$work/env" "$r/boot/uEnv.txt"
done
echo "ok: usb drive: said only if it can be opened; the time goes into the mark once; open only when wanted, not on trial or in an update"
