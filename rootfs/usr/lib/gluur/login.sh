# shellcheck shell=sh
# SPDX-License-Identifier: BSD-3-Clause
# How somebody can log in as root over SSH: "system-apply" and "ssh" share this.
LC_ALL=C # so that lengths are in bytes
export LC_ALL
SHADOW=/run/gluur-shadow          # /etc/shadow is a link to it
SYSTEM=/run/gluur-system          # for root only
# shellcheck disable=SC2034 # used by the others
RULES=$SYSTEM/rules ONCE=$SYSTEM/once
# The keys that may log in as root, and nothing else in it. Only "system-apply"
# writes it. In memory, so that no key from before a restart can come back.
# shellcheck disable=SC2034 # used by the others
KEYS=$SYSTEM/authorized_keys
SSHD_PID=$SYSTEM/sshd.pid # sshd writes it when it listens, and removes it at its end
[ -d $SYSTEM ] || mkdir -m 700 $SYSTEM

# Whether sshd listens. Not with pidof: sshd forks twice when it starts. A list of
# the processes made in between has only the one that is gone a moment later.
sshd_runs() {
	read -r pid 2> /dev/null < $SSHD_PID && [ -n "$pid" ] &&
		[ "$(cat "/proc/$pid/comm" 2> /dev/null)" = sshd ]
}

# Which file "ssh" is there now: another one after each change of the server.
wish_now() { stat -c '%i %Y' "$gluur_state/system/ssh" 2> /dev/null || echo none; }

# SHA-512-crypt, with rounds enough to be slow and not so many that a login
# never ends. Only builtins and standard input: other users can read arguments.
is_hash() {
	# shellcheck disable=SC2016 # no variables
	printf '%s\n' "$1" | grep -qE '^\$6\$rounds=[1-9][0-9]{5}\$[./0-9A-Za-z]{16}\$[./0-9A-Za-z]{86}$'
}

root_has_password() {
	[ -f $SHADOW ] || return 1
	while IFS=: read -r name hash _; do
		[ "$name" != root ] || { is_hash "$hash"; return; }
	done < $SHADOW
	return 1
}

# Options that no file changes: the first value counts, and these come first.
sshd_rules() {
	if root_has_password; then
		echo "-oPermitRootLogin=yes -oPasswordAuthentication=yes"
	else
		echo "-oPermitRootLogin=prohibit-password -oPasswordAuthentication=no"
	fi
	# An address that fails has to wait, longer each time. For IPv6 the whole
	# network of a customer counts as one.
	echo "-oKbdInteractiveAuthentication=no -oPermitEmptyPasswords=no -oAllowUsers=root"
	echo "-oMaxAuthTries=3 -oMaxStartups=5:50:10 -oLoginGraceTime=30 -oPerSourcePenalties=yes -oPerSourceNetBlockSize=32:64"
}
