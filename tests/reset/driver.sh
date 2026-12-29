#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026, The Gluur authors
# driver.sh start|take   runs rootfs/usr/lib/gluur/reset.sh in the folder $WORK, for run.sh.
#
# Each command that changes something is one step, also each single file of "rm -r" and "find -delete". Before
# step number $CUT this process kills itself: the power is gone. A partition with FAT is a folder: open_place makes
# a copy, and close_place writes the copy back in one step. So a change that was not closed is lost.
# shellcheck disable=SC1091,SC2034,SC2329,SC2016 # used by reset.sh; no variables for sed
set -u
B=busybox
WORK=${WORK:?}
steps=0

step() { # text for the log
	# "$(...)" and "(...)" are processes of their own, so the number is in a file.
	read -r steps < "$WORK/steps"
	steps=$((steps + 1))
	echo "$steps" > "$WORK/steps"
	if [ "$steps" -ge "${CUT:-1000000}" ]; then
		echo "cut" >> "$WORK/log"
		kill -9 $$
		exit 9
	fi
	echo "$*" >> "$WORK/log"
}

remove() { # paths from standard input, the content of a folder before the folder
	while IFS= read -r one; do
		step "remove ${one#"$WORK"/}"
		if [ -d "$one" ] && [ ! -L "$one" ]; then $B rmdir "$one"; else $B rm -f "$one"; fi
	done
}

rm() {
	while [ "${1#-}" != "$1" ]; do shift; done
	for path; do
		if [ -e "$path" ] || [ -L "$path" ]; then
			$B find "$path" -depth > "$WORK/list"
			remove < "$WORK/list"
		fi
	done
}
find() {
	last='' before=''
	for word; do before=$last last=$word; done
	if [ "$last" = -delete ]; then
		all=$(printf '%s\n' "$@" | $B sed '$d')
		(
			IFS='
'
			set -f
			# shellcheck disable=SC2086 # one word for each line
			$B find $all -depth -print
		) > "$WORK/list"
		remove < "$WORK/list"
	elif [ "$last" = + ]; then
		[ "$before" = "{}" ] || exit 8
		all=$(printf '%s\n' "$@" | $B sed '/^-exec$/,$d')
		(
			IFS='
'
			set -f
			# shellcheck disable=SC2086
			$B find $all -print
		) > "$WORK/tops"
		while IFS= read -r top; do rm -rf "$top"; done < "$WORK/tops"
	else
		$B find "$@"
	fi
}
mv() { step "rename ${1#"$WORK"/} ${2#"$WORK"/}"; $B mv "$@"; }
sync() { step sync; }
mkdir() { step "mkdir ${2#"$WORK"/}"; $B mkdir "$@"; }

BASE=$WORK/base AT=$WORK/at FIRST=p1
VERSION=${VERSION-1.0}
RESET_OWNER=$(id -u)
say() { echo "say $*" >> "$WORK/log"; }
on_trial() { [ -n "${TRIAL:-}" ]; }
places() { echo "p1 p3 p4"; } # p4 cannot be mounted
open_place() {
	[ -d "$WORK/$1" ] || return 1
	place=$1 mode=$2
	$B rm -rf "$AT"
	$B cp -a "$WORK/$1" "$AT"
}
close_place() {
	if [ "$mode" = rw ] && [ "${LOCKED:-}" != "$place" ]; then
		step "write $place"
		$B rm -rf "${WORK:?}/${place:?}"
		$B cp -a "$AT" "$WORK/$place"
	fi
	$B rm -rf "$AT"
}
forget_drive() { step "mark"; echo default > "$WORK/mark"; }
erase_images() { find "$WORK/images" -mindepth 1 -delete; }

# shellcheck source=rootfs/usr/lib/gluur/reset.sh
. "${LIB:?}/reset.sh"
case "$1" in
start) start_reset ;;
take) take_wish ;;
esac
status=$?
echo "end $status" >> "$WORK/log"
exit $status
