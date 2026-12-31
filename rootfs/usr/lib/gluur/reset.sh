# shellcheck shell=sh
# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026, The Gluur authors
# The factory reset: what it erases, and in which order. "factory-reset" uses this with the real card,
# tests/reset/run.sh in a folder.
#
# The power may go at any moment, and then the next start goes on:
#
#   1. The wish is stored: "erase" or "erase images" in $WISH, and in $TAKEN the version of the system that
#      took it. Nothing is erased yet.
#   2. $UNERASED is made: from here on the settings on the first partition do not count, see "common.sh". An old
#      key there must never work after step 3. If this file cannot be made, there is no reset.
#   3. The folder of the settings gets the name $OLD, with the wish in it. THIS ONE STEP DECIDES: before it
#      everything is there, after it the reset goes on at each start until it is complete.
#   4. Everything else goes, then what is in $OLD, and the wish last. $UNERASED goes when the settings on the first
#      partition are really gone. If they cannot be erased, for example on a worn card, the device is as new all
#      the same, $UNERASED stays, and each start tries it again.
#
# $UNERASED says "asked" until step 3, and then "erase". So a reset that did not come to step 3, and is not wanted any
# more, does not take the settings from the owner.
#
# The caller sets BASE, VERSION and FIRST, and has these functions:
#   say TEXT
#   on_trial                whether this system is on trial after an update
#   places                  prints the partitions where the file "factory-reset" counts
#   open_place NAME ro|rw   mounts one of them on $AT
#   close_place             writes everything to the card and unmounts it
#   erase_images            the images for the virtual drive
#   forget_drive            what the mark on the card says about the USB drive, and nothing else in it
STATE=${BASE:?}/state
OLD=${BASE:?}/state.old
WISH=$STATE/system/factory-reset
TAKEN=$WISH.version
UNERASED=${BASE:?}/boot-not-erased
RESET_OWNER=${RESET_OWNER:-0} # another user in the test

# The only things in $BASE that stay: what was found out about the board, random numbers for the next start, and
# from the versions of the server the list of update keys that ended. Everything that is not named here goes, so
# a setting of a newer version is never forgotten.
other_things() {
	find "${BASE:?}" -mindepth 1 -maxdepth 1 ! -name state ! -name state.old ! -name versions \
		! -name board ! -name seedrng ! -name boot-not-erased ! -name lost+found "$@"
}
versions() {
	[ ! -d "${BASE:?}/versions" ] || find "${BASE:?}/versions" -mindepth 1 ! -path "$BASE/versions/retired" "$@"
}
old_settings() { find "${OLD:?}" -mindepth 1 ! -path "$OLD/system" ! -path "$OLD/system/factory-reset" "$@"; }

# Settings on the first partition. Not here: the boot loader and its settings, and "no-hw-pins" and "no-wifi",
# which are about the hardware.
BOOT_SETTINGS="authorized_keys sshd_config start_ssh_once hostname hostname.prefix eth.mac ethmac eth.nodhcp resolv.conf usb-drive"

is_there() { [ -e "$1" ] || [ -L "$1" ]; }

# Sets $wish. Fails if the file is not exactly as the server writes it.
read_wish() { # file
	wish=
	[ -f "$1" ] && [ ! -L "$1" ] && [ "$(stat -c '%u %a' "$1")" = "$RESET_OWNER 600" ] || return 1
	size=$(stat -c %s "$1") && [ "$size" -le 20 ] || return 1
	wish=$(cat "$1")
	case "$wish" in erase | "erase images") [ "$size" != $((${#wish} + 1)) ] || return 0 ;; esac
	wish=
	return 1
}

# A power cut leaves the old file or the new one.
store() { # file, text
	(umask 077 && printf '%s\n' "$2" > "$1.new") && sync && mv "$1.new" "$1" && sync
}

drop_wish() { rm -rf "${WISH:?}" && rm -f "${TAKEN:?}" "${TAKEN:?}.new" && sync; }

# Only a folder on the same file system can get another name in one step.
can_rename() {
	[ ! -L "$STATE" ] || return 1
	[ -e "$STATE" ] || return 0
	[ -d "$STATE" ] && ! mountpoint -q "$STATE" && [ "$(stat -c %d "$STATE")" = "$(stat -c %d "$BASE")" ]
}

# While the system runs: the wish of the server counts from here on, for this version only.
take_wish() {
	if ! read_wish "$WISH"; then
		say "nothing is erased: the wish is not valid"
		drop_wish
		return 1
	fi
	store "$TAKEN" "$VERSION"
}

files_in_place() {
	find "${AT:?}/" -mindepth 1 -maxdepth 1 -type f \( -iname factory-reset -o -iname factory-reset.txt \) "$@"
}

# The place is opened again to look: a worn or locked card may say that the file is gone, and still have it.
remove_file() { # place
	open_place "$1" rw || return 1
	files_in_place -delete 2> /dev/null
	close_place
	open_place "$1" ro || return 1
	left=$(files_in_place -print)
	close_place
	[ -z "$left" ]
}

# The file "factory-reset" becomes a wish. Fails if there must be no reset now.
take_file() {
	found=
	for place in $(places); do
		open_place "$place" ro || continue
		[ -z "$(files_in_place -print)" ] || found="$found $place"
		close_place
	done
	[ -n "$found" ] || return 0
	if on_trial; then
		say "the file on the card waits until the update is over"
		return 1
	fi
	say "asked for by a file on the card"
	# First the wish and then the file, so that a power cut in between forgets nothing.
	if ! read_wish "$WISH" || [ "$(cat "$TAKEN" 2> /dev/null)" != "$VERSION" ]; then
		(umask 022 && mkdir -p "$STATE") && (umask 077 && mkdir -p "$STATE/system") &&
			store "$TAKEN" "$VERSION" && store "$WISH" erase || return 1
	fi
	for place in $found; do
		remove_file "$place" && continue
		say "NOTHING IS ERASED: the file cannot be removed from the card, so each start would do it again"
		return 1
	done
}

look_for_boot_settings() {
	open_place "$FIRST" ro || return 1
	found=
	for name in $BOOT_SETTINGS; do ! is_there "$AT/$name" || found="$found $name"; done
	close_place
}

# Fails if they are still there, or if nobody can look. Opened again to look, as in "remove_file".
erase_boot_settings() {
	look_for_boot_settings || return 1
	[ -n "$found" ] || return 0
	# Only now for writing: this partition also has the boot loader.
	open_place "$FIRST" rw || return 1
	for name in $found; do rm -rf "${AT:?}/${name:?}"; done
	close_place
	look_for_boot_settings && [ -z "$found" ]
}

unerased() { cat "$UNERASED" 2> /dev/null; }
# It is read again: without it an old key would work.
ignore_boot_settings() { # asked or erase
	store "$UNERASED" "$1" 2> /dev/null && [ "$(unerased)" = "$1" ]
}
count_boot_settings() { rm -f "${UNERASED:?}" "${UNERASED:?}.new" && sync; }

# After a reset that is decided. Fails while they do not count.
finish_boot_settings() {
	is_there "$UNERASED" || return 0
	if erase_boot_settings; then
		count_boot_settings
		return
	fi
	say "THE OLD SETTINGS ON THE FIRST PARTITION ARE STILL THERE. They do not count, and each start tries to erase them"
	return 1
}

# A reset that did not begin and does not come any more
forget_asked() {
	! is_there "$OLD" || return 0
	rm -f "${UNERASED:?}.new" # a power cut can leave it
	[ "$(unerased)" != asked ] || count_boot_settings
}

# After step 3. Everything here can be done twice.
finish_reset() {
	is_there "$OLD" || return 0
	say "erasing the settings"
	if [ "$(unerased)" != erase ] && ! ignore_boot_settings erase; then
		say "NOT COMPLETE: nothing can be stored. The next start tries it again"
		return 1
	fi
	images=no
	! read_wish "$OLD/system/factory-reset" || [ "$wish" != "erase images" ] || images=yes
	other_things -exec rm -rf {} +
	versions -delete
	if [ -n "$(other_things -print)$(versions -print)" ]; then
		say "NOT COMPLETE: something cannot be erased. The next start tries it again"
		return 1
	fi
	# Without these it goes on: a damaged partition must not keep the device from a new beginning.
	finish_boot_settings || :
	forget_drive || say "the mark still has the time of the USB drive, or the wish for it"
	[ $images = no ] || erase_images || say "NOT ALL IMAGES ARE ERASED"
	sync
	old_settings -delete
	if [ -n "$(old_settings -print)" ]; then
		say "NOT COMPLETE: the old settings cannot be erased. The next start tries it again"
		return 1
	fi
	sync
	rm -rf "${OLD:?}" || return 1
	sync
	say "complete, the device is as new"
}

# At the start of the system, before anything reads a setting.
start_reset() {
	finish_reset || return 1
	[ "$(unerased)" = asked ] || finish_boot_settings || :
	begin_reset
	status=$?
	forget_asked
	return $status
}

begin_reset() {
	if ! take_file; then
		drop_wish
		return 1
	fi
	if ! is_there "$WISH"; then
		rm -f "${TAKEN:?}" "${TAKEN:?}.new"
		return 0
	fi
	if ! read_wish "$WISH"; then
		say "nothing is erased: the wish is not valid"
	elif [ -z "$VERSION" ] || [ "$(cat "$TAKEN" 2> /dev/null)" != "$VERSION" ]; then
		say "nothing is erased: no system of this version took the wish"
	elif on_trial; then
		say "nothing is erased: this system is on trial after an update"
	elif ! can_rename; then
		say "nothing is erased: the folder with the settings cannot get another name"
	elif ! is_there "$UNERASED" && ! ignore_boot_settings asked; then
		say "nothing is erased: it cannot be stored that the settings on the first partition do not count"
		rm -f "${UNERASED:?}.new"
	else
		sync
		if mv "$STATE" "$OLD"; then
			sync
			finish_reset
			return
		fi
		say "nothing is erased: the folder with the settings did not get another name"
	fi
	drop_wish
	return 1
}
