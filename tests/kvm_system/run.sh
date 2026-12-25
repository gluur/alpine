#!/bin/sh
# Compares this kvm_system with the upstream source it was made from (the only
# differences allowed are the name in the texts and the pixels of the logos), and runs
# the whole program in a throw-away root directory. Needs a compiler for this
# machine (CC, CXX), git, and unshare with user namespaces. ALPINE_ROOT is an
# unpacked Alpine minirootfs for this machine; it is copied, not changed.
set -eu
PATH=$PATH:/usr/sbin:/sbin
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../.." && pwd)
import=$(git -C "$top" log --format=%H --reverse -- kvm_system/src/main.cpp | head -n 1)
work=$(mktemp -d "${TMPDIR:-/tmp}/kvm_system-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
: "${ALPINE_ROOT:?}" "${CXX:=c++}" "${CC:=cc}"
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. the same calls, upstream source and ours
mkdir "$work/upstream"
git -C "$top" archive "$import" kvm_system | tar -xf - -C "$work/upstream"
# The name of the setup Wi-Fi, in the text and the QR code that show it, is the
# only thing changed in upstream's source.
ui=$work/upstream/kvm_system/lib/oled_ui/oled_ui.cpp
[ "$(grep -c NanoKVM "$ui")" = 4 ] || fail "upstream's source is not as expected"
sed -i 's/NanoKVM/Gluur/' "$ui"
flags='-O1 -w -ftrivial-auto-var-init=zero -pthread'
build() { # source directory, output
	inc="-I$top/kvm_system/compat -I$1/include"
	for d in "$1"/lib/*/; do inc="$inc -I$d"; done
	mkdir -p "$2.o"
	for f in "$1"/lib/libqr/*.c; do
		# shellcheck disable=SC2086
		$CC $flags $inc -c -o "$2.o/$(basename "$f").o" "$f"
	done
	# shellcheck disable=SC2046,SC2086
	$CXX -std=gnu++17 $flags $inc -static -o "$2" "$here/harness.cpp" "$here/record_i2c.cpp" \
		"$top/kvm_system/compat/maix_basic.cpp" "$2.o"/*.o \
		$(find "$1/lib" -name '*.cpp' ! -name hdmi.cpp)
}
build "$work/upstream/kvm_system" "$work/harness.upstream"
build "$top/kvm_system" "$work/harness.ours"

new_root() { # variant of the board
	rm -rf "$work/root"
	cp -R "$ALPINE_ROOT" "$work/root"
	r="$work/root"
	mkdir -p "$r/etc/kvm" "$r/kvmapp/kvm" "$r/sys/class/udc/4340000.usb" "$r/proc/cvitek" "$r/boot"
	[ "$1" = none ] || echo "$1" > "$r/etc/kvm/hw"
	echo configured > "$r/sys/class/udc/4340000.usb/state"
	echo 60 > "$r/kvmapp/kvm/now_fps"
	echo 1920 > "$r/kvmapp/kvm/width"
	echo 1080 > "$r/kvmapp/kvm/height"
	echo h264 > "$r/kvmapp/kvm/type"
	echo 3000 > "$r/kvmapp/kvm/qlty"
	printf 'VIDevFPS : 60\n VIFPS : 60\n' > "$r/proc/cvitek/vi_dbg"
	: > "$r/tmp/watchdog"
	: > "$r/tmp/nanokvm_wd"
	rm -f "$r/sbin/reboot"
	printf '#!/bin/sh\necho reboot >> /tmp/calls\n' > "$r/sbin/reboot"
	chmod 755 "$r/sbin/reboot"
}
in_root() {
	exec unshare -Urn chroot "$work/root" /usr/bin/env -i \
		PATH=/usr/sbin:/usr/bin:/sbin:/bin I2C_TRACE=/tmp/i2c "$@"
}

for hw in none alpha beta pcie; do
	for logo in no yes; do
		for side in upstream ours; do
			new_root "$hw"
			[ "$logo" = no ] || printf %32s x > "$work/root/boot/logo.bin"
			cp "$work/harness.$side" "$work/root/harness"
			(in_root /harness) > "$work/$side.out" 2> "$work/$side.err" || fail "$hw: $side: $(cat "$work/$side.err")"
			mv "$work/root/tmp/i2c" "$work/$side.i2c"
		done
		rm -f "$work/logos"
		differ=$(awk -v hw="$hw" -v logos="$work/logos" -f "$here/logo.awk" "$work/upstream.i2c" "$work/ours.i2c") ||
			fail "$hw: I2C traffic differs outside the logos"
		# A PCIe card shows only the small logo, which the owner can replace.
		case "$hw $logo" in
		"pcie yes") [ "$differ" = 0 ] || fail "$hw: a logo of ours in place of the owner's" ;;
		"pcie no") diff "$here/logo-small.txt" "$work/logos" || fail "$hw: logo" ;;
		*" no") cat "$here/logo-large.txt" "$here/logo-small.txt" | diff - "$work/logos" || fail "$hw: logos" ;;
		*) [ "$differ" != 0 ] || fail "$hw: no logo" ;;
		esac
		[ "$logo" = yes ] || plain=$differ
		diff "$work/upstream.out" "$work/ours.out" || fail "$hw: state differs"
	done
	echo "ok: $hw: $(grep -c '^[0-9]' "$work/ours.i2c") transfers, the same as upstream except $plain in the logos, all to $(awk '/^[0-9]/{print "bus " $1 " address 0x" $2}' "$work/ours.i2c" | sort -u | tr '\n' ' ')"
	grep usb= "$work/ours.out" | sed 's/^/    /'
done

# 2. the whole program. in_root ends in exec, so $pid is kvm_system itself.
make -s -C "$top/kvm_system" OUT="$work/obj" I2C="$here/record_i2c.cpp" CXX="$CXX" CC="$CC" CFLAGS="-O2 -w" ||
	fail build
start() {
	cp "$work/obj/kvm_system" "$work/root/kvm_system"
	(in_root "$@") > "$work/log" 2>&1 &
	pid=$!
}
stop() {
	kill -INT "$pid"
	i=0
	while kill -0 "$pid" 2> /dev/null; do
		i=$((i + 1)); [ $i -lt 50 ] || { kill -KILL "$pid"; fail "does not stop on SIGINT"; }
		sleep 0.2
	done
	wait "$pid" || true
}

new_root pcie
rm "$work/root/tmp/watchdog"
start /kvm_system
sleep 4
[ -e "$work/root/etc/kvm/oled_exist" ] || fail "no oled_exist"
stop
tail -n 1 "$work/root/tmp/i2c" | grep -q '^5 3c 40 00$' || fail "display not cleared at the end"
echo "ok: starts, finds the display, stops on SIGINT with the display cleared"

new_root pcie
rm "$work/root/tmp/watchdog"
start /usr/bin/env I2C_ABSENT=0x3c /kvm_system
sleep 2
[ ! -e "$work/root/etc/kvm/oled_exist" ] || fail "oled_exist without a display"
[ "$(grep -c '^[0-9]' "$work/root/tmp/i2c")" = 1 ] || fail "more than the one probe without a display"
stop
echo "ok: without a display there is one probe write, and SIGINT stops the program"

for flag in none /etc/kvm/watchdog /tmp/watchdog; do
	new_root pcie
	rm -f "$work/root/tmp/watchdog" "$work/root/tmp/nanokvm_wd"
	[ $flag = none ] || : > "$work/root$flag"
	start /kvm_system
	sleep 8
	[ ! -e "$work/root/tmp/calls" ] || fail "restart too early"
	sleep 6
	if [ $flag = none ]; then
		[ ! -e "$work/root/tmp/calls" ] || fail "restart without a watchdog flag"
	else
		[ -e "$work/root/tmp/calls" ] || fail "no restart with $flag"
	fi
	stop
done
new_root pcie
start /kvm_system
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do : > "$work/root/tmp/nanokvm_wd"; sleep 1; done
[ ! -e "$work/root/tmp/calls" ] || fail "restart although fed"
stop
echo "ok: the software watchdog restarts after about 11 s without a feed, only with a flag file, not when fed"

new_root pcie
: > "$work/root/kvmapp/kvm_new_app"
: > "$work/root/kvmapp/kvm_new_img"
cp "$work/obj/kvm_system" "$work/root/"
(in_root /kvm_system --migrate) || fail "--migrate"
[ -e "$work/root/kvmapp/kvm_new_app" ] && [ ! -e "$work/root/tmp/calls" ] || fail "migration still there"
echo "ok: no migration"
