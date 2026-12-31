#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026, The Gluur authors
# The factory reset, in folders: with the power cut before each single step, and what the system does around it.
# Needs Linux with BusyBox, "mountpoint", "pgrep" and a C compiler (CC). No root rights, no QEMU. Half a minute.
#
#   run.sh [GROUP]    erase, images, file, both: cuts, for each way to ask. wishes: when there is no reset.
#                     locked: the first partition cannot be written, so the old owner's key stays there.
#                     device: the real program. Without a GROUP all run side by side, each in a folder of its own.
#
# It does not show what a file system does with a write that was not finished: the test in QEMU is
# images/nanokvm/tests/reset.py of gluur/gluur.
# shellcheck disable=SC2015 # "a && b || fail": fail does not return
set -eu
umask 022
here=$(cd "$(dirname "$0")" && pwd)
group=${1:-}
if [ -z "$group" ]; then
	all=
	for g in erase images file both wishes locked device; do
		"$here/run.sh" $g &
		all="$all $!"
	done
	bad=0
	for one in $all; do wait "$one" || bad=1; done
	[ $bad = 0 ] && echo "ok: all groups"
	exit $bad
fi
LIB=$here/../../rootfs/usr/lib/gluur
export LIB
top=$(mktemp -d "${TMPDIR:-/tmp}/reset-test.XXXXXX")
trap 'rm -rf "$top"' EXIT
WORK=$top/w
export WORK
fail() { echo "FAIL: $*" >&2; [ ! -e "$WORK/log" ] || cat "$WORK/log" >&2; exit 1; }

# A device that was in use for a while
old_device() { # wish, or nothing
	rm -rf "$WORK"
	mkdir -p "$WORK/base/state/system" "$WORK/base/state/web" "$WORK/p1" "$WORK/p3" "$WORK/images/folder"
	chmod 700 "$WORK/base/state/system"
	cd "$WORK/base"
	mkdir -p state/net versions/0.9/bin ssh misc log board seedrng lost+found "own folder"
	echo 15 > "$WORK/mark"
	for f in state/system/time-dhcp state/system/clock state/system/usb-drive-minutes state/system/usb-drive-now state/web/auth.toml state/net/wifi state/system/root-password state/.hidden versions/0.9/bin/gluur versions/current versions/retired.new \
		ssh/ssh_host_ed25519_key hostname mac mdns-name gluur.conf misc/shutdowntime log/start-0001.txt server-hung "own folder/a b" .hidden \
		board/hw seedrng/seed.credit; do
		echo "$f" > "$f"
	done
	ln -s state/web link
	echo "old key" > versions/retired
	chmod 640 versions/retired
	for f in fip.bin uEnv.txt no-wifi no-hw-pins authorized_keys hostname resolv.conf eth.nodhcp ethmac usb-drive; do echo $f > "$WORK/p1/$f"; done
	echo '[admin]' > "$WORK/p3/gluur.toml"
	echo a > "$WORK/images/a.iso"
	echo b > "$WORK/images/folder/b.iso"
	cd "$here"
	[ -z "$1" ] || server_wish "$1"
}
server_wish() { (umask 077 && printf '%s\n' "$1" > "$WORK/base/state/system/factory-reset"); }

run() { # start or take ; CUT, VERSION, TRIAL and LOCKED count
	echo 0 > "$WORK/steps"
	: > "$WORK/log"
	status=0
	busybox sh "$here/driver.sh" "$1" > "$WORK/out" 2>&1 || status=$?
	! grep -v -i '^killed$' "$WORK/out" || fail "it says something"
}
was_cut() { [ "$(tail -n 1 "$WORK/log")" = cut ]; }
take() { run take; [ $status = 0 ] || fail "the wish is not taken"; }

# Everything but the wish and the mark for the first partition, and the partitions as they are
picture() {
	(cd "$WORK" && find base p1 p3 images mark ! -iname 'factory-reset*' ! -name 'boot-not-erased*' ! -type d -exec sh -c 'for f; do echo "$f $(stat -c %a "$f") $(cksum < "$f" 2> /dev/null)"; done' _ {} + | sort)
}
all_is_there() { [ "$(picture)" = "$before" ]; }
wish_is_there() { [ -e "$WORK/base/state/system/factory-reset" ] && [ -e "$WORK/base/state/system/factory-reset.version" ]; }
no_wish() { [ -z "$(find "$WORK/base" "$WORK/p1" "$WORK/p3" -iname 'factory-reset*')" ]; }

# Whatever happened: the key of the old owner never counts for a new one.
old_key_is_safe() {
	[ -e "$WORK/base/state/web" ] || [ ! -e "$WORK/p1/authorized_keys" ] || [ -e "$MARK" ] || fail "$what: the old key would work"
}
MARK=$WORK/base/boot-not-erased

is_erased() { # images: kept or erased
	left=$(cd "$WORK/base" && find . -mindepth 1 | sort | tr '\n' ' ')
	[ "$left" = "./board ./board/hw ./lost+found ./seedrng ./seedrng/seed.credit ./versions ./versions/retired " ] || fail "$what: left: $left"
	[ "$(stat -c %a "$WORK/base/versions/retired") $(cat "$WORK/base/versions/retired")" = "640 old key" ] || fail "$what: the ended keys"
	left=$(cd "$WORK/p1" && echo *)
	[ "$left" = "fip.bin no-hw-pins no-wifi uEnv.txt" ] || fail "$what: on the first partition: $left"
	[ "$(cd "$WORK/p3" && echo *)" = gluur.toml ] || fail "$what: gluur.toml is gone"
	if [ "$1" = kept ]; then [ "$(cd "$WORK/images" && echo * */*)" = "a.iso folder folder/b.iso" ]; else [ -z "$(ls "$WORK/images")" ] && [ -d "$WORK/images" ]; fi ||
		fail "$what: images are not $1"
}

# --- what is in the log of a whole reset: each border between two file systems has a "sync"
in_order() {
	awk '
		/^sync$/ { dirty = 0; next }
		/^(say|end) / { next }
		/^rename base\/state base\/state.old$/ { if (dirty) exit 1; dirty = 1; decided = 1; next }
		/^remove at\// { next } # only a copy, until it is written
		/^write p/ { if (dirty && !decided) exit 1; next } # the wish comes before the file goes. Unmounting writes everything
		/^remove base\/state.old\/system\/factory-reset$/ { if (dirty) exit 1; dirty = 1; last = 1; next }
		last && !/^remove base\/state.old/ { exit 1 } # nothing of the reset after the wish
		/^remove / && decided { if (dirty && !erasing) exit 1; erasing = 1; dirty = 1; next }
		{ dirty = 1 }
		END { if (dirty || !last) exit 1 }' "$WORK/log"
}

# --- the power goes before each step
number=0
case $group in
erase) way="erase|kept" ;;
images) way="erase images|erased" ;;
file) way="file|kept" ;;
both) way="file and wish|erased" ;;
wishes | locked | device) way= ;;
*) echo "usage: $0 [erase|images|file|both|wishes|locked|device]" >&2; exit 2 ;;
esac
if [ -n "$way" ]; then
	# Once each step, and then every fifth one with more cuts in the starts after it
	for again in 0 3; do
		n=0
		while :; do
			n=$((n + (again == 0 ? 1 : 5))) what="$way, cut before step $n, then after $again more"
			case "$way" in
			file*)
				old_device ''
				: > "$WORK/p1/Factory-Reset"
				: > "$WORK/p3/FACTORY-RESET.TXT"
				[ "${way%|*}" = file ] || { server_wish "erase images"; take; }
				;;
			*) old_device "${way%|*}"; take ;;
			esac
			before=$(picture)
			CUT=$n
			export CUT
			run start
			unset CUT
			was_cut || break
			number=$((number + 1))
			old_key_is_safe
			if [ -e "$WORK/base/state" ]; then
				all_is_there || fail "$what: something is gone, but the reset is not decided"
				wish_is_there || [ -n "$(find "$WORK/p1" "$WORK/p3" -iname 'factory-reset*')" ] || fail "$what: the wish is forgotten"
				[ ! -e "$WORK/base/state.old" ] || fail "$what: two folders"
			fi
			# More cuts: the wish with its "sync" needs some steps in a row.
			tries=0
			while [ $again != 0 ] && [ $tries -lt 40 ]; do
				tries=$((tries + 1)) CUT=$((again + 1))
				export CUT
				run start
				unset CUT
				was_cut || break
				old_key_is_safe
			done
			run start
			[ $status = 0 ] || fail "$what: status $status"
			is_erased "${way#*|}"
			[ "$(cat "$WORK/mark")" = default ] || fail "$what: the time of the USB drive"
			# A new owner: nothing happens to the new settings.
			mkdir -p "$WORK/base/state/system"
			echo new > "$WORK/base/state/new"
			run start
			[ $status = 0 ] && [ -e "$WORK/base/state/new" ] && ! grep -qvE '^(end|sync)' "$WORK/log" || fail "$what: the start after it"
		done
		[ "$status" = 0 ] || fail "$what: status $status"
		in_order || fail "$what: a sync is missing"
		is_erased "${way#*|}"
		[ $n -gt 40 ] || fail "$what: only $n steps"
	done
	echo "ok: ${way%|*}: the power is cut $number times, before each step of a reset: all is there with the wish, or all is erased at the next start"
	exit 0
fi

nothing() { # text
	what=$1
	all_is_there || fail "$what: something is erased"
	no_wish || fail "$what: the wish is still there"
}
W=$WORK/base/state/system/factory-reset

if [ "$group" = wishes ]; then

# --- while the wish is taken
n=0 what="the wish is taken"
while :; do
	n=$((n + 1))
	old_device erase
	before=$(picture)
	CUT=$n
	export CUT
	run take
	unset CUT
	was_cut || break
	run start
	if [ -e "$WORK/base/state" ]; then all_is_there && no_wish || fail "$what, cut $n"; else is_erased kept; fi
done
echo "ok: a cut before the system took the wish: nothing is erased, and the wish is gone"

# --- no reset
for script in ": > \$W" "printf erase > \$W" "printf 'erase\n\n' > \$W" "echo 'erase all' > \$W" "echo 'erase images ' > \$W" "echo ERASE > \$W" \
	"head -c 100000 /dev/zero > \$W" "printf 'erase\0\n' > \$W" "echo erase > \$W; chmod 644 \$W" "echo erase > \$W.x; mv \$W.x \$W.y; ln -s \$W.y \$W" "mkdir \$W; echo erase > \$W/a"; do
	for when in take start; do
		old_device ''
		before=$(picture)
		(umask 077 && eval "$script")
		# At the start it is the only thing that is wrong.
		[ $when = take ] || (umask 077 && echo 1.0 > "$W.version")
		run $when
		rm -f "$W.y"
		[ $status != 0 ] || fail "$script: no error"
		nothing "$script"
	done
done
echo "ok: another text, mode or kind of file is no wish"

old_device erase; take
before=$(picture)
VERSION=1.1; export VERSION; run start; unset VERSION
nothing "a wish of another version"
old_device erase
before=$(picture)
run start
nothing "a wish that no system took"
old_device erase; take
before=$(picture)
TRIAL=yes; export TRIAL; run start; unset TRIAL
nothing "a system on trial"
old_device erase; take
mv "$WORK/base/state" "$WORK/elsewhere"
ln -s ../elsewhere "$WORK/base/state"
run start
[ $status != 0 ] && [ -e "$WORK/elsewhere/web/auth.toml" ] && [ -e "$WORK/base/hostname" ] || fail "the folder is a link"
echo "ok: no reset for a wish of another version, one that was not taken, on trial, or if the folder cannot get another name in one step"

for place in p1 p3; do
	old_device "$([ $place = p1 ] || echo erase)"
	: > "$WORK/$place/factory-reset"
	before=$(picture)
	LOCKED=$place; export LOCKED
	run start
	[ $status != 0 ] && all_is_there && [ ! -e "$W" ] && grep -q 'cannot be removed' "$WORK/log" || fail "a file that stays on $place"
	run start
	unset LOCKED
	all_is_there || fail "a file that stays on $place, the second start"
done
old_device ''
: > "$WORK/p1/factory-reset"
before=$(picture)
TRIAL=yes; export TRIAL; run start; unset TRIAL
all_is_there && [ ! -e "$W" ] && [ -e "$WORK/p1/factory-reset" ] || fail "a file while a system is on trial"
old_device ''
mkdir "$WORK/p1/factory-reset"
: > "$WORK/p1/factory-reset.txt.txt"
: > "$WORK/p1/my-factory-reset"
before=$(picture)
run start
[ $status = 0 ] && all_is_there || fail "files with other names"
echo "ok: no reset by a file that cannot be removed, during a trial, or with another name"

rm -rf "$WORK"
mkdir -p "$WORK/base/lost+found" "$WORK/p1"
: > "$WORK/p1/factory-reset.txt"
run start
[ $status = 0 ] && [ ! -e "$WORK/base/state" ] && [ -z "$(ls "$WORK/p1")" ] || fail "a new card with the file"
old_device erase; take
rm -rf "$WORK/base/versions" "$WORK/p1" "$WORK/p3"
run start
[ $status = 0 ] && [ ! -e "$WORK/base/state.old" ] && [ ! -e "$WORK/base/hostname" ] || fail "without versions and partitions"
echo "ok: a new card with the file, and a device without versions of the server"

	exit 0
fi

if [ "$group" = locked ]; then
	unfinished() {
		[ ! -e "$WORK/base/state.old" ] && [ ! -e "$WORK/base/hostname" ] && [ ! -e "$WORK/base/state/web" ] && no_wish || fail "$what: not as new"
		[ "$(cat "$MARK")" = erase ] && [ -e "$WORK/p1/authorized_keys" ] || fail "$what: the mark"
		grep -q 'ARE STILL THERE' "$WORK/log" || fail "$what: nobody says it"
	}
	n=0
	while :; do
		n=$((n + 1)) what="the first partition is locked, cut before step $n"
		old_device erase; take
		before=$(picture)
		CUT=$n LOCKED=p1
		export CUT LOCKED
		run start
		unset CUT
		was_cut || break
		old_key_is_safe
		! all_is_there || [ ! -e "$MARK" ] || [ "$(cat "$MARK")" = asked ] || fail "$what: it says that it is decided"
		if [ $((n % 2)) = 0 ] && [ -e "$WORK/base/state" ]; then
			# No reset any more, so the settings of the owner count again.
			VERSION=1.1; export VERSION; run start; unset VERSION
			nothing "$what, and then another version"
			[ ! -e "$MARK" ] && [ ! -e "$MARK.new" ] || fail "$what: the mark stays without a reset"
			continue
		fi
		run start
		[ $status = 0 ] || fail "$what: status $status"
		unfinished
	done
	[ "$status" = 0 ] && [ $n -gt 40 ] || fail "$what: $status"
	unfinished
	# A new owner. A wish that is not valid, and one more reset, do not bring the key back.
	mkdir -p "$WORK/base/state/system"
	echo new > "$WORK/base/state/new"
	what="the second start"; run start
	[ $status = 0 ] && [ -e "$WORK/base/state/new" ] || fail "$what: $status"
	unfinished
	what="a wrong wish"; server_wish nonsense; run start
	[ $status != 0 ] && [ -e "$WORK/base/state/new" ] || fail "$what: $status"
	unfinished
	what="one more reset"; server_wish erase; take; run start
	[ $status = 0 ] && [ ! -e "$WORK/base/state/new" ] || fail "$what: $status"
	unfinished
	# The partition cannot even be read
	mv "$WORK/p1" "$WORK/away"
	what="no first partition"; run start
	[ $status = 0 ] && [ "$(cat "$MARK")" = erase ] || fail "$what: the mark"
	mv "$WORK/away" "$WORK/p1"
	unset LOCKED
	cp -a "$WORK" "$top/copy"
	n=0
	while :; do
		n=$((n + 1)) what="erased later, cut before step $n"
		rm -rf "$WORK"; cp -a "$top/copy" "$WORK"
		CUT=$n; export CUT
		run start
		unset CUT
		was_cut || break
		old_key_is_safe
	done
	[ $n -gt 3 ] || fail "$what: only $n steps"
	is_erased kept
	echo "ok: the first partition cannot be written: the device is as new and the old keys do not count, whenever the power goes, until a start erases them"

	what="the mark cannot be written"
	for way in wish file; do
		old_device ''
		if [ $way = file ]; then : > "$WORK/p1/factory-reset"; else server_wish erase; take; fi
		before=$(picture)
		mkdir "$MARK.new"
		: > "$MARK.new/x"
		run start
		[ $status != 0 ] && [ ! -e "$MARK" ] || fail "$what: $status"
		rm -rf "$MARK.new"
		nothing "$what"
	done
	echo "ok: no reset if the mark cannot be written"
	exit 0
fi

# --- "factory-reset" itself, in copies of the scripts with other paths. Stand-ins for what needs a real card.
R=$WORK/root
${CC:-cc} -O2 -Wall -Wextra -Werror -o "$top/gluur-card" "$here/../../tools/card.c"
card() { GLUUR_CARD=$R/disk "$top/gluur-card" "$@"; }
says() { card mark | cut -d ' ' -f 2-; }
new_machine() { # words for Linux, what the mark says: a system and no, yes or usb, or nothing
	old_device ''
	mkdir -p "$R/lib" "$R/run" "$R/etc/conf.d" "$R/var/lib" "$R/proc" "$R/sys/class/block/mmcblk0p1" "$R/sys/class/block/mmcblk0p3" "$R/bin" "$R/dev" "$R/boot"
	for f in "$LIB"/*; do
		sed -e "s,/usr/lib/gluur,$R/lib,g" -e "s,/var/lib/gluur,$WORK/base,g" -e "s,/proc/cmdline,$R/proc/cmdline,g" -e "s,/dev/kmsg,/dev/null,g" -e "s,\"/dev/,\"$R/dev/,g" \
			-e "s,/etc/,$R/etc/,g" -e "s,/run/,$R/run/,g" -e "s,/sys/,$R/sys/,g" -e "s,/boot/,$R/boot/,g" -e "s,=/boot\$,=$R/boot," "$f" > "$R/lib/${f##*/}"
		chmod 755 "$R/lib/${f##*/}"
	done
	sed "s,/var/lib/gluur,$WORK/base,g" "$LIB/../../../etc/conf.d/gluur" > "$R/etc/conf.d/gluur"
	rm "$WORK/base/gluur.conf" "$WORK/base/state/system/usb-drive-now"
	echo 1.0 > "$R/etc/gluur-system-version"
	echo "$1" > "$R/proc/cmdline"
	truncate -s 64M "$R/disk"
	case "$2" in
	'') ;;
	*usb) card mark "${2% *}" no && card drive && card idle 15 ;;
	*) card mark "${2% *}" "${2#* }" && card idle 15 ;;
	esac
	stub gluur-card "GLUUR_CARD=$R/disk exec $top/gluur-card \"\$@\""
	stub pgrep "[ -e $R/updates ]"
	stub start-stop-daemon "echo \"\$*\" >> $R/did"
	stub reboot "echo reboot >> $R/did"
	stub sleep :
	stub logger :
	stub mknod :
	# mount -t vfat -o WORDS /dev/mmcblk0pN FOLDER
	stub mount "case \$2 in remount*) exit 0 ;; esac; case \$4,\$5 in rw*p1) [ ! -e $R/locked ] || exit 1 ;; esac; p=p\${5##*p}; echo \$p > $R/mounted; rmdir \$6; cp -a $WORK/\$p \$6"
	stub umount "p=\$(cat $R/mounted); rm -rf $WORK/\$p; cp -a \$1 $WORK/\$p; rm -rf \$1; mkdir \$1"
	: > "$R/did"
}
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$R/bin/$1"; chmod 755 "$R/bin/$1"; }
machine() {
	status=0
	RESET_OWNER=$(id -u) PATH=$R/bin:$PATH busybox sh "$R/lib/factory-reset" "$1" > "$WORK/log" 2>&1 || status=$?
}
KEPT='console=x gluur.system=a gluur.start=kept root=/dev/mmcblk0p2'

new_machine "$KEPT" "a no"
before=$(picture)
machine start
what="a normal start"
[ $status = 0 ] && all_is_there || fail "$what"
[ "$(cat "$R/run/gluur-factory-reset") $(stat -c %a "$R/run/gluur-factory-reset")" = "possible 644" ] || fail "$what: the page does not offer it"
machine take
[ $status = 0 ] && [ ! -s "$R/did" ] || fail "no wish: something happens"
server_wish erase
machine take
[ $status = 0 ] && all_is_there && wish_is_there && grep -q 'factory-reset -- restart$' "$R/did" || fail "a wish: $status, $(cat "$R/did")"
machine restart
grep -qx reboot "$R/did" && all_is_there && wish_is_there || fail "no restart"
machine start
what="the start after it"
[ $status = 0 ] && [ -e "$R/run/gluur-factory-reset" ] || fail "$what"
is_erased kept
echo "ok: from the wish of the server to the new device, with the real program"

new_machine "$KEPT" "a no"
machine start
server_wish erase
machine take
: > "$R/locked"
for what in "the first partition is locked" "the start after it"; do
	machine start
	[ $status = 0 ] && [ "$(cat "$R/run/gluur-factory-reset")" = "possible
unfinished" ] && [ "$(stat -c %a "$R/run/gluur-factory-reset")" = 644 ] || fail "$what: $status, $(cat "$R/run/gluur-factory-reset")"
	[ -e "$WORK/p1/authorized_keys" ] && [ ! -e "$WORK/base/state" ] || fail "$what: not as it should be"
done
rm "$R/locked"
what="not locked any more"
machine start
[ "$(cat "$R/run/gluur-factory-reset")" = possible ] || fail "$what: the page still says it"
is_erased kept
echo "ok: the page sees a reset that is not finished, until it is"

for case in "gluur.start=kept|a yes|" "gluur.start=trial|b no|" "gluur.start=kept|a no|updates" "gluur.start=other|b no|" "gluur.start=other|b usb|" "gluur.start=kept||"; do
	IFS='|' read -r words mark update <<-END
		$case
	END
	new_machine "gluur.system=a $words" "$mark"
	machine start
	[ -z "$update" ] || : > "$R/$update"
	server_wish "erase images"
	before=$(picture)
	machine take
	[ $status != 0 ] && [ ! -s "$R/did" ] || fail "$case: not refused"
	nothing "$case"
done
new_machine "gluur.system=a gluur.start=trial" "a no"
machine start
server_wish erase
machine take
[ $status = 0 ] || fail "after a trial that was confirmed"
: > "$R/updates"
: > "$R/did"
before=$(picture)
machine restart
[ ! -s "$R/did" ] || fail "restarts although an update has begun"
nothing "an update begins in the last moment"
echo "ok: refused while an update is written, waits for its start or is on trial"

# --- the USB drive
new_machine "$KEPT" "a usb"
machine start
what="the drive and a reset"
[ "$(says) $(card idle)" = "a usb 15" ] || fail "$what: a normal start changes the mark: $(card mark)"
echo open > "$WORK/base/state/system/usb-drive-now"
: > "$R/boot/usb-drive"
server_wish erase
machine take
[ $status = 0 ] && [ "$(says) $(card idle)" = "a no 15" ] && [ ! -e "$R/boot/usb-drive" ] && [ ! -e "$WORK/base/state/system/usb-drive-now" ] ||
	fail "$what: $status, the drive still opens: $(card mark)"
card drive
echo open > "$WORK/base/state/system/usb-drive-now"
machine restart
grep -qx reboot "$R/did" && [ "$(says)" = "a no" ] && [ ! -e "$WORK/base/state/system/usb-drive-now" ] || fail "$what: the drive was asked for in the last moment"
machine start
is_erased kept
[ "$(says) $(card idle)" = "a no " ] || fail "$what: the mark afterwards: $(card mark) $(card idle)"
new_machine "$KEPT" "b usb"
: > "$WORK/p1/factory-reset"
machine start
is_erased kept
[ "$(says) $(card idle)" = "b no " ] || fail "$what, by the file: $(card mark) $(card idle)"
new_machine "$KEPT" "a usb"
machine start
chmod 400 "$R/disk"
server_wish erase
before=$(picture)
machine take
[ $status != 0 ] && [ ! -s "$R/did" ] || fail "$what: the mark cannot be changed, but it restarts"
nothing "$what: the mark cannot be changed"
take_line=$(grep -n 'factory-reset take' "$LIB/system-apply" | cut -d : -f 1)
drive_line=$(grep -n 'usb-drive now' "$LIB/system-apply" | tail -n 1 | cut -d : -f 1)
[ "$take_line" -lt "$drive_line" ] || fail "system-apply asks for the drive before the reset"
echo "ok: a reset wins over the USB drive, in the mark and as a file. Its time is the default again, and the same system is kept"

for conf in "gluur_state=/data/state" "gluur_versions=/data/versions" "gluur_system="; do
	new_machine "$KEPT" "a no"
	echo "$conf" > "$WORK/base/gluur.conf"
	before=$(picture)
	machine start
	[ ! -e "$R/run/gluur-factory-reset" ] || fail "$conf: possible"
	server_wish erase
	machine take
	[ $status != 0 ] || fail "$conf: taken"
	nothing "$conf"
done
new_machine "$KEPT" "a no"
echo "if (" > "$WORK/base/gluur.conf"
: > "$WORK/p1/factory-reset"
machine start
what="gluur.conf with a mistake"
[ $status = 0 ] || fail "$what: $status"
is_erased kept
for other in "$R/etc/gluur-system-version" "$R/run/gluur-state-lost"; do
	new_machine "$KEPT" "a no"
	if [ -e "$other" ]; then rm "$other"; else : > "$other"; fi
	before=$(picture)
	machine start
	[ ! -e "$R/run/gluur-factory-reset" ] && all_is_there || fail "possible with another $other"
done
echo "ok: not possible with settings in another place, without a version or without the partition; a damaged gluur.conf does not prevent it"

# --- the folders after it are those of a new card
new_machine "$KEPT" "a no"
: > "$WORK/p3/factory-reset"
# shellcheck disable=SC2016 # no variables here
sed -i -e 's/{ there || make; } .* "$DEV" $DIR; then/true; then/' -e 's/! mountpoint -q $DIR || return 0/:/' "$R/lib/state"
grep -q 'if true; then' "$R/lib/state" || fail "the script \"state\" has changed, so this test has to as well"
folders() { (cd "$WORK/base" && find . -type d ! -name lost+found -exec stat -c '%n %a %u' {} + | sort); }
RESET_OWNER=$(id -u) PATH=$R/bin:$PATH busybox sh "$R/lib/state" start > "$WORK/log" 2>&1 || fail "state"
[ -e "$R/run/gluur-factory-reset" ] && [ -z "$(ls -A "$WORK/base/state")" ] || fail "state: no reset"
after=$(folders)
rm -rf "$WORK/base"
mkdir "$WORK/base"
RESET_OWNER=$(id -u) PATH=$R/bin:$PATH busybox sh "$R/lib/state" start > "$WORK/log" 2>&1 || fail "state, a new card"
[ "$after" = "$(folders)" ] || fail "other folders than on a new card: $after"
echo "ok: \"state\" does the reset first, and then makes the folders as on a new card"

# --- the images, in "data": in the device and on a card of ours. Here p1 is the only partition of that card.
images() { # label
	new_machine "$KEPT" "a no"
	mkdir -p "$R/sys/class/block/mmcblk0p9" "$R/sys/class/block/mmcblk0/device" "$R/sys/class/block/mmcblk1/device" "$R/sys/class/block/mmcblk1p1"
	echo MMC > "$R/sys/class/block/mmcblk0/device/type"
	echo SD > "$R/sys/class/block/mmcblk1/device/type"
	echo 2048 > "$R/sys/class/block/mmcblk1p1/start"
	for p in p9 p1; do
		mkdir -p "$WORK/$p/images/folder" "$WORK/$p/images-of-mine"
		for f in images/a.iso images/.part images/folder/b.iso images-of-mine/c.iso other; do echo x > "$WORK/$p/$f"; done
	done
	stub dumpe2fs "echo 'Filesystem volume name:   $1'"
	stub e2fsck "exit 0"
}
erase_images() { PATH=$R/bin:$PATH busybox sh "$R/lib/data" erase-images > "$WORK/log" 2>&1; }
what="images"
images GLUUR-DATA
erase_images || fail "$what"
for p in p9 p1; do
	[ -d "$WORK/$p/images" ] && [ -z "$(ls -A "$WORK/$p/images")" ] && [ -e "$WORK/$p/other" ] && [ -e "$WORK/$p/images-of-mine/c.iso" ] || fail "$what: $p: $(find "$WORK/$p")"
done
for label in HOLIDAY GLUUR-DATA; do
	images $label
	if [ $label = GLUUR-DATA ]; then for p in p9 p1; do mv "$WORK/$p/images" "$WORK/$p/real" && ln -s real "$WORK/$p/images"; done; fi
	before=$(find "$WORK/p9" "$WORK/p1" | sort)
	erase_images || [ $label = HOLIDAY ] || fail "$what: a link"
	[ "$(find "$WORK/p9" "$WORK/p1" | sort)" = "$before" ] || fail "$what: something is erased with $label"
done
echo "ok: only what is in the folder \"images\" is erased, in the device and on a card of ours; not in another file system, and not behind a link"
