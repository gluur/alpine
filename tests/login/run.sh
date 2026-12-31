#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Root's password and SSH: the real sshd of the root file system, and the ssh of
# this computer as the client, in a network of their own.
#
#   ROOT  as for tests/services/run.sh
#   CC    a compiler for x86-64 with musl
#
# Needs unshare with user namespaces, ssh and openssl. No root rights.
# shellcheck disable=SC2015 # "a && b || fail": fail does not return
set -eu
PATH=$PATH:/usr/sbin:/sbin
fail() { echo "FAIL: $*" >&2; exit 1; }

if [ "${1:-}" != inside ]; then
	here=$(cd "$(dirname "$0")" && pwd)
	: "${ROOT:?}"
	work=$(mktemp -d "${TMPDIR:-/tmp}/login-test.XXXXXX")
	trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
	cp -a "$ROOT" "$work/root"
	${CC:-cc} -shared -fPIC -o "$work/root/alone.so" "$here/alone.c"
	unshare -Urnmpf --kill-child "$here/run.sh" inside "$work" < /dev/null
	exit
fi

work=$2
r=$work/root
S=$r/var/lib/gluur/state/system
in_root() { chroot "$r" /usr/bin/env -i LD_PRELOAD=/alone.so PATH=/stubs:/usr/sbin:/usr/bin:/sbin:/bin "$@"; }
apply() { in_root /usr/lib/gluur/system-apply start >> "$work/said" 2>&1; }
changed() { in_root /usr/lib/gluur/system-changed >> "$work/said" 2>&1; }
logs() { cat "$r/log" "$work/said"; }

mkdir -p "$r/stubs" "$r/dev/pts" "$r/run" "$r/var/empty" "$S"
(umask 077 && mkdir -p "$r/var/lib/gluur/ssh")
for d in null zero random urandom tty; do : > "$r/dev/$d"; mount --bind "/dev/$d" "$r/dev/$d"; done
mount -t proc proc /proc
mount -t proc proc "$r/proc"
mount -t devpts -o newinstance,ptmxmode=0666,mode=620 devpts "$r/dev/pts"
ln -s pts/ptmx "$r/dev/ptmx"
ip link set lo up
# There is only one user and one group.
sed -i 's/^sshd:x:[0-9]*:[0-9]*:/sshd:x:0:0:/' "$r/etc/passwd"
sed -i 's/^tty:x:[0-9]*:/tty:x:0:/' "$r/etc/group"
printf '#!/bin/sh\necho "$*" >> /chown\n' > "$r/stubs/chown"
printf '#!/bin/sh\nexit 0\n' > "$r/stubs/mount"
chmod 755 "$r"/stubs/*
in_root syslogd -n -O /log -S -s 0 & # everything goes there

n=0
hash_of() { # password, rounds
	n=$((n + 1))
	openssl passwd -6 -salt "rounds=${2:-100000}\$$(printf 'SaltForTest%05d' $n)" "$1"
}
password_file() { # contents
	(umask 077 && printf '%s\n' "$1" > "$S/new") && mv -T "$S/new" "$S/root-password"
}
# The list as the server writes it. Without a file: it is removed.
keys() {
	[ $# -gt 0 ] || { rm -f "$S/authorized_keys"; return; }
	(umask 077 && cat "$@" > "$S/new") && mv -T "$S/new" "$S/authorized_keys"
}
wish() { echo "$1" > "$S/new" && mv -T "$S/new" "$S/ssh"; }

printf '#!/bin/sh\necho x >> "%s/asked"\ncat "%s/password"\n' "$work" "$work" > "$work/askpass"
chmod 755 "$work/askpass"
for k in key key2 key3; do ssh-keygen -q -t ed25519 -N '' -C "my $k" -f "$work/$k"; done
echo 1 > "$work/from"
login() { # user, more options for ssh; each time from another address
	who=$1
	shift
	from=$(($(cat "$work/from") + 1))
	echo $from > "$work/from"
	SSH_ASKPASS=$work/askpass SSH_ASKPASS_REQUIRE=force DISPLAY=x timeout 30 ssh -F /dev/null -b "127.1.$((from / 200)).$((from % 200 + 1))" \
		-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10 "$@" "$who@127.0.0.1" "${command-echo in}" 2> "$work/ssh-said"
}
with_password() { # password, user
	printf '%s\n' "$1" > "$work/password"
	: > "$work/asked"
	login "${2:-root}" -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=5
}
with_key() { login root -i "$work/${1:-key}" -o IdentitiesOnly=yes -o PasswordAuthentication=no; }
yes_() { [ "$("$@")" = in ] || fail "$step: cannot log in: $*: $(cat "$work/ssh-said"; logs | tail -n 20)"; }
# Refused because of the login, and for no other reason
no_() {
	[ -z "$("$@" || :)" ] || fail "$step: can log in: $*"
	! sshd_of_root || grep -qE "Permission denied|Too many authentication failures" "$work/ssh-said" || fail "$step: $*: $(cat "$work/ssh-said")"
}
sshd_of_root() { pgrep -x sshd > /dev/null; }
shadow() { awk -F: '$1 == "root" {print $2}' "$r/run/gluur-shadow"; }
gives() { # status, command
	want=$1
	shift
	"$@" && got=0 || got=$?
	[ "$got" = "$want" ] || fail "$step: $* gives $got, not $want: $(logs | tail -n 20)"
}
# A session that stays open; $session ends with it.
open_session() {
	command='echo in; exec sleep 600' with_key "${1:-key}" > "$work/session" &
	session=$!
	for _ in $(seq 100); do [ ! -s "$work/session" ] || return 0; sleep 0.1; done
	fail "$step: no session"
}
stays() { sleep 0.5; kill -0 "$session" 2> /dev/null || fail "$step: an open session ends"; }
ends() { for _ in $(seq 100); do kill -0 "$session" 2> /dev/null || return 0; sleep 0.1; done; fail "$step: an open session stays"; }

# shellcheck disable=SC2016
P1='correct horse 1: $x\ "y"' P2='another-Password-2' P3='third_Password_3'
H1=$(hash_of "$P1") H2=$(hash_of "$P2") H3=$(hash_of "$P3" 999999)

step="a new device"
gives 0 apply
[ "$(shadow)" = '*' ] && ! sshd_of_root || fail "$step"
[ "$(stat -c %a "$r/run/gluur-shadow")" = 640 ] && [ "$(cat "$r/chown")" = "0:42 /run/gluur-shadow.new" ] || fail "$step: mode or owner"
[ "$(cut -d : -f 2 "$r/run/gluur-shadow" | sort -u | tr '\n' ' ')" = '! * ' ] || fail "$step: an account is open"
[ "$(wc -l < "$r/run/gluur-shadow")" = "$(wc -l < "$r/usr/share/gluur/shadow")" ] || fail "$step: accounts are missing"

# As init does it
serve() { while :; do in_root /usr/lib/gluur/system-apply serve || :; sleep 0.2; done; }
(sleep 1; serve) &
step="on, with nothing to log in"
wish on
gives 1 changed # it waited for the helper too
! sshd_of_root || fail "$step"

step="password"
password_file "$H1"
gives 0 changed
[ "$(shadow)" = "$H1" ] || fail "$step: shadow"
yes_ with_password "$P1"
no_ with_password "$P1 "
[ "$(wc -l < "$work/asked")" = 3 ] || fail "$step: $(wc -l < "$work/asked") tries in one connection"
no_ with_password ""
no_ with_key
for user in gluur-web nobody sshd none; do no_ with_password "$P1" $user; done
no_ with_password "$H1"
echo "ok: root can log in with the password, 3 tries for each connection; no other user can"

step="key and password"
keys "$work/key.pub"
gives 0 changed
yes_ with_key
yes_ with_password "$P1"

step="welcome and prompt"
key_only="-i $work/key -o IdentitiesOnly=yes -o PasswordAuthentication=no"
session() { # TERM
	# shellcheck disable=SC2086
	printf 'exit\n' | TERM=$1 command='' login root -tt $key_only | tr -d '\r' > "$work/seen"
}
for t in xterm-256color:'38;5;16;48;5;220m' xterm:'30;43m' vt100: dumb: '':; do
	session "${t%%:*}" || fail "$step: TERM=${t%%:*}: $(cat "$work/ssh-said")"
	grep -qF "$(sed -n '/@/p' "$r/etc/motd" | head -n 1)" "$work/seen" || fail "$step: no welcome with TERM=${t%%:*}: $(cat -v "$work/seen" "$work/ssh-said")"
	if [ -n "${t#*:}" ]; then
		grep -qF "${t#*:}" "$work/seen" || fail "$step: no colour with TERM=${t%%:*}: $(cat -v "$work/seen")"
	else
		! grep -q "$(printf '\033')\[[0-9;]*m" "$work/seen" && grep -qF ':~# ' "$work/seen" || fail "$step: TERM=${t%%:*}: $(cat -v "$work/seen")"
	fi
done
[ "$(TERM=xterm-256color command='echo in' with_key 2>&1)" = in ] && [ ! -s "$work/ssh-said" ] || fail "$step: a command says more"
echo content > "$work/file"
for how in scp sftp; do
	name=/tmp/$how
	# shellcheck disable=SC2086
	case $how in
	sftp) echo "put $work/file $name" | TERM=xterm-256color sftp -q -b - -F /dev/null $key_only -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR root@127.0.0.1 ;;
	*) TERM=xterm-256color scp -q -F /dev/null $key_only -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$work/file" "root@127.0.0.1:$name" ;;
	esac > "$work/seen" 2>&1 || fail "$step: $how: $(cat "$work/seen")"
	! grep -qv '^sftp> put' "$work/seen" && cmp -s "$work/file" "$r$name" || fail "$step: $how: $(cat "$work/seen")"
done
echo "ok: a login shows the welcome text, and the prompt has colour where the terminal has it; a command, scp and sftp get nothing extra"

step="another password"
open_session
password_file "$H2"
gives 0 changed
ends
no_ with_password "$P1"
yes_ with_password "$P2"
yes_ with_key

step="no change"
open_session
gives 0 changed
sleep 0.5
kill -0 "$session" || fail "$step: the session ended"

step="locked"
password_file '!'
gives 0 changed
ends
[ "$(shadow)" = '*' ] || fail "$step: shadow"
no_ with_password "$P2"
no_ with_password '!'
no_ with_password '*'
yes_ with_key
echo "ok: after a change only the new password works; locked, only the key; open sessions end"

# What is not exactly a hash in a plain file of root's counts as locked.
step="wrong file"
refused() {
	[ "$(shadow)" = "$H2" ] || fail "$step: not set before"
	gives 1 changed
	[ "$(shadow)" = '*' ] || fail "$step: $(shadow)"
}
good() { rm -rf "$S/root-password"; password_file "$H2"; gives 0 changed; }
tail_=${H2#??????????????????}
for text in "" " $H2" "$H2 " "$H2:0:0" "$H2$(printf '\r')" "x$H2" "\$6\$$tail_" "\$5\$rounds=100000$tail_" "$(echo "$H2" | sed 's/100000/99999/')" \
	"$(echo "$H2" | sed 's/100000/1000000/')" "$(echo "$H2" | sed 's/100000/010000/')" "${H2%?}" "${H2}a" "$P2" '*' '!!' 'x' "$H2
$H2" "$H2
root::0:::::" "$(echo "$H2" | sed 's/SaltFor/Salt:or/')" "$(head -c 5000 /dev/zero | tr '\0' a)"; do
	step="wrong file: $(echo "$text" | head -c 60)"
	good
	password_file "$text"
	refused
done
step="without an end of the line"; good; printf '%s' "$H2" > "$S/root-password"; refused
step="a zero byte"; good; printf '%s\000\n' "$H2" > "$S/root-password"; refused
step="mode 644"; good; chmod 644 "$S/root-password"; refused
step="a link"; good; mv "$S/root-password" "$S/other"; ln -s other "$S/root-password"; refused
step="a link to nothing"; good; ln -sf nothing "$S/root-password"; refused
step="a folder"; good; rm "$S/root-password"; mkdir "$S/root-password"; refused
no_ with_password "$P2"
yes_ with_key
step="missing"
good
rm "$S/root-password"
gives 0 changed
[ "$(shadow)" = '*' ] || fail "$step"
echo "ok: a file that is wrong, damaged, missing, a link or readable by others locks root's password; the key stays"

step="no shadow file"
good
mv "$r/usr/share/gluur/shadow" "$work/shadow"
password_file "$H3"
gives 1 changed
[ ! -e "$r/run/gluur-shadow" ] || fail "$step: the old one stays"
no_ with_password "$P2"
no_ with_password "$P3"
yes_ with_key
mv "$work/shadow" "$r/usr/share/gluur/shadow"
gives 0 changed
yes_ with_password "$P3" # with the most rounds

step="two at once"
for round in 1 2 3 4 5; do
	for i in 1 2 3; do
		password_file "$(eval "echo \$H$i")"
		changed & eval "p$i=$!"
	done
	# shellcheck disable=SC2154
	wait "$p1" && wait "$p2" && wait "$p3" || fail "$step: $round"
	[ "$(shadow)" = "$H3" ] || fail "$step: not the last one"
done
wish off; changed & p1=$!
wish on; changed & p2=$!
wait "$p1" && wait "$p2" && sshd_of_root || fail "$step: on and off"
[ "$(pgrep -x sshd | wc -l)" = 1 ] || fail "$step: $(pgrep -x sshd | wc -l) times sshd"
echo "ok: without a shadow file no password works; several changes at once end with the last one"

step="busy"
# Somebody connects all the time, each time from another address.
(
	i=0
	while [ ! -e "$work/quiet" ]; do
		i=$((i + 1))
		ssh -F /dev/null -b "127.2.$((i / 200)).$((i % 200 + 1))" -o BatchMode=yes -o PubkeyAuthentication=no -o StrictHostKeyChecking=no \
			-o UserKnownHostsFile=/dev/null root@127.0.0.1 true > /dev/null 2>&1 || :
	done
	echo $i > "$work/connected"
) &
busy=$!
round=0
while [ $round -lt "${ROUNDS:-100}" ]; do
	round=$((round + 1))
	# From none to one, as for the first administrator, from one to another, and back to none.
	case $((round % 3)) in 1) new=$H1 ;; 2) new=$H2 ;; *) new='!' ;; esac
	password_file "$new"
	gives 0 changed
	sshd_of_root || fail "$step: $round: no sshd"
	[ "$new" != '!' ] || new='*'
	[ "$(shadow)" = "$new" ] || fail "$step: $round: another password"
done
: > "$work/quiet"
wait $busy
echo "ok: $round changes of the password while somebody else connected $(cat "$work/connected") times"

step="sshd that does not start"
password_file "$H1"
gives 0 changed
printf '#!/bin/sh\nexit 1\n' > "$work/no-sshd"
chmod 755 "$work/no-sshd"
mount --bind "$work/no-sshd" "$r/usr/sbin/sshd"
password_file "!"
gives 1 changed
[ "$(shadow)" = "*" ] || fail "$step: the old password stays"
logs | grep -q "SSH: sshd does not start again" || fail "$step: not in the log"
umount "$r/usr/sbin/sshd"
password_file "$H3"
gives 0 changed
yes_ with_password "$P3"
echo "ok: when sshd does not start, that is an error and in the log, and the old password is gone"

step="off"
open_session
wish off
gives 0 changed
ends
! sshd_of_root || fail "$step: sshd runs"
no_ with_key
step="the next start, off"
again() { # the device starts again
	pkill -x sshd || :
	pkill -x sshd-session || :
	sleep 0.5
	rm -rf "$r"/run/gluur*
	pkill -f 'system-apply serve' || : # with a new /run; "serve" starts it again
	gives 0 apply
}
again
! sshd_of_root && [ "$(shadow)" = "$H3" ] || fail "$step"
step="the next start, on"
wish on
again
yes_ with_password "$P3"
yes_ with_key
in_root /usr/lib/gluur/ssh restart
yes_ with_password "$P3"
echo "ok: off ends open sessions; the choice and the password stay after a restart"

step="for one time"
rm "$S/ssh"
keys
rm -f "$r/run/gluur-system/once"
gives 0 changed
! sshd_of_root || fail "$step: on without a wish"
: > "$r/boot/start_ssh_once"
in_root /usr/lib/gluur/ssh start
[ ! -e "$r/boot/start_ssh_once" ] && sshd_of_root || fail "$step: not on"
password_file "$H1"
gives 0 changed
sshd_of_root || fail "$step: a new password turns it off"
yes_ with_password "$P1"
wish off
gives 0 changed
! sshd_of_root || fail "$step: off"
# The same when the file says "off" from before: the server runs the program at each start.
: > "$r/boot/start_ssh_once"
in_root /usr/lib/gluur/ssh start
gives 0 changed
gives 0 changed
sshd_of_root || fail "$step: the file from before turns it off"
wish on; gives 0 changed; sshd_of_root || fail "$step: on"
wish off; gives 0 changed; ! sshd_of_root || fail "$step: off after on"

# Nobody has chosen: a key means on, wherever it is from. A choice counts, also after a start.
for from in "$S/authorized_keys" "$r/boot/authorized_keys"; do
	step="no choice, no key"
	rm -f "$S/ssh" "$S/authorized_keys" "$r/boot/authorized_keys"
	again
	! sshd_of_root || fail "$step"
	step="no choice, a key in ${from#"$r"}"
	: > "$from"
	again
	! sshd_of_root || fail "$step: the file is empty"
	rm "$from"
	(umask 077 && cat "$work/key.pub" > "$from")
	again
	sshd_of_root && [ ! -e "$S/ssh" ] || fail "$step"
	yes_ with_key
	gives 0 changed
	sshd_of_root || fail "$step: off after the start of the server"
	wish off
	gives 0 changed
	! sshd_of_root || fail "$step: off"
	again
	gives 0 changed
	! sshd_of_root || fail "$step: off, and on after a start"
	wish on
	again
	yes_ with_key
done
rm -f "$S/ssh" "$S/authorized_keys" "$r/boot/authorized_keys"
echo "ok: without a choice SSH is on if there is a key, in the image or from the owner; off stays off, with a key too"

step="a new key"
password_file '!'
wish off
gives 0 changed
wish on
gives 1 changed
! sshd_of_root || fail "$step: on with nothing to log in"
keys "$work/key.pub"
gives 0 changed
yes_ with_key
no_ with_key key2
open_session
keys "$work/key.pub" "$work/key2.pub"
gives 0 changed
stays
yes_ with_key key2
step="a removed key"
keys "$work/key2.pub"
gives 0 changed
no_ with_key
yes_ with_key key2
stays
kill "$session"
step="another name"
open_session key2
sed 's/my key2/new name/' "$work/key2.pub" > "$work/renamed"
keys "$work/renamed"
gives 0 changed
stays
step="the last key"
# Without a password the server switches SSH off first, and then removes the file.
wish off
gives 0 changed
ends
keys
gives 0 changed
! sshd_of_root || fail "$step: sshd runs"
again
! sshd_of_root || fail "$step: sshd runs after a start"
password_file "$H1"
wish on
gives 0 changed
yes_ with_password "$P1"
for k in key key2; do no_ with_key $k; done
wish off; gives 0 changed; wish on; gives 0 changed
for k in key key2; do no_ with_key $k; done
yes_ with_password "$P1"
echo "ok: a new key works at once, a removed one does not, and its open session goes on; after the last one without a password SSH is off"

step="a key in the image"
printf '# mine\r\n\r\n%s' "$(cat "$work/key3.pub")" > "$r/boot/authorized_keys"
keys "$work/key.pub" "$work/key3.pub"
gives 0 changed
yes_ with_key; yes_ with_key key3
open_session key3
keys "$work/key.pub"
gives 0 changed
keys
gives 0 changed
stays
kill "$session"
yes_ with_key key3
no_ with_key
again
yes_ with_key key3
no_ with_key
echo "ok: a key in /boot stays, whatever happens to the list of the page"

step="a reset could not erase /boot"
printf 'Port 2222\n' > "$r/boot/sshd_config"
: > "$r/boot/start_ssh_once"
printf 'erase\n' > "$r/var/lib/gluur/boot-not-erased"
again
no_ with_key key3
yes_ with_password "$P1"
wish off; again
! sshd_of_root || fail "$step: start_ssh_once"
[ -e "$r/boot/start_ssh_once" ] || fail "$step: start_ssh_once is gone"
rm "$S/ssh"; again
! sshd_of_root || fail "$step: the old key turns SSH on"
rm "$r/var/lib/gluur/boot-not-erased" "$r/boot/sshd_config" "$r/boot/start_ssh_once"
wish on; again
yes_ with_key key3
echo "ok: after a reset that could not erase /boot the key, sshd_config and start_ssh_once there do nothing"

step="left over"
# As a system before this one stored it: a key that is removed, and one added by hand
old=$r/var/lib/gluur/ssh/authorized_keys
cat "$work/key.pub" "$work/key2.pub" > "$old"
cp "$old" "$old.tmp"
again
[ ! -e "$old" ] && [ ! -e "$old.tmp" ] || fail "$step: still there"
for k in key key2; do no_ with_key $k; done
yes_ with_key key3
rm "$r/boot/authorized_keys"
echo "ok: keys that an older system left over are gone at the start"

damaged() {
	gives 0 changed # the server must not turn SSH off for this
	no_ with_key
	yes_ with_password "$P1"
	keys "$work/key.pub"
	gives 0 changed
	yes_ with_key
}
keys "$work/key.pub"
gives 0 changed
printf 'nonsense\n' > "$work/line"
printf 'command="/bin/sh" %s\n' "$(cat "$work/key2.pub")" > "$work/options"
cut -c 1-60 "$work/key2.pub" > "$work/cut"
head -c 70000 /dev/zero | tr '\0' '#' > "$work/big"
for with in line options cut key big; do
	step="damaged: $with"
	keys "$work/key.pub" "$work/$with"
	damaged
done
step="damaged: empty"; keys /dev/null; damaged
step="damaged: mode"; chmod 644 "$S/authorized_keys"; damaged
step="damaged: a link"; mv "$S/authorized_keys" "$S/other"; ln -s other "$S/authorized_keys"; damaged
step="damaged: a folder"; rm "$S/authorized_keys"; mkdir "$S/authorized_keys"
gives 0 changed; no_ with_key; rmdir "$S/authorized_keys"
step="damaged, and a start"; keys "$work/key.pub" "$work/line"; again; no_ with_key
step="damaged list in the image"
cat "$work/key3.pub" "$work/line" > "$r/boot/authorized_keys"
keys "$work/key.pub"
gives 0 changed
yes_ with_key
no_ with_key key3
rm "$r/boot/authorized_keys"
step="no place for the list"
gives 0 changed
open_session
mkdir "$r/run/gluur-system/authorized_keys.new"
gives 1 changed
stays
kill "$session"
no_ with_key
yes_ with_password "$P1"
rmdir "$r/run/gluur-system/authorized_keys.new"
gives 0 changed
yes_ with_key
keys
rm -f "$S/ssh"
gives 0 changed
echo "ok: of a damaged list no key works, and SSH with the password stays; the old list never counts"

step="the server has other mounts"
wish on
unshare -m chroot "$r" /usr/bin/env -i LD_PRELOAD=/alone.so /usr/lib/gluur/system-changed || fail "$step"
[ "$(readlink "/proc/$(pgrep -x sshd)/ns/mnt")" = "$(readlink /proc/self/ns/mnt)" ] || fail "$step: sshd has them too"
echo "ok: start_ssh_once; sshd does not get the mounts of the server"

# The login on the serial port. Only what init does is left out: it starts "console" again when it ends.
step="serial port"
mkfifo "$work/type"
echo 1.2.3-test > "$r/etc/gluur-system-version"
mkdir -p "$r/usr/share/gluur"
printf 'Gluur image\nfor: Board A, Board B\n' > "$r/usr/share/gluur/manifest.txt"
python3 "$(dirname "$0")/serial.py" "$work/line-is" "$work/type" "$work/line-seen" &
for _ in $(seq 100); do [ ! -s "$work/line-is" ] || break; sleep 0.1; done
: > "$r/dev/ttyS1"
mount --bind "$(cat "$work/line-is")" "$r/dev/ttyS1"
mkdir -p "$r/sys/class/tty/ttyS1"
port() { echo "$1" > "$r/sys/class/tty/ttyS1/type"; }
console() { while :; do echo x >> "$work/consoles"; in_root /usr/lib/gluur/console || :; sleep 0.5 || :; done; }
types() { printf '%s\r' "$1" > "$work/type"; }
fresh() { cp "$work/line-seen" "$work/before"; }
sees() { # text that comes after the last "fresh", and seconds
	for _ in $(seq $((${2:-10} * 10))); do
		tail -c +$(($(stat -c %s "$work/before") + 1)) "$work/line-seen" > "$work/now-seen"
		! grep -qF -- "$1" "$work/now-seen" || return 0
		sleep 0.1
	done
	return 1
}
tries() { # user, password
	fresh
	types "$1"
	sees "assword:" || fail "$step: no question for the password of $1: $(tail -n 5 "$work/line-seen" | cat -v)"
	types "$2"
}
gets_in() { # A shell on this line, as root
	tries root "$1"
	sees "~#" || fail "$step: cannot log in: $(cat -v "$work/now-seen")"
	fresh
	# shellcheck disable=SC2016 # for the other shell
	types 'echo "uid is $(id -u) on $(tty)"'
	sees "uid is 0 on /dev/ttyS1" || fail "$step: no shell: $(cat -v "$work/now-seen")"
}
stays_out() {
	tries "$1" "$2"
	sees "Login incorrect" || fail "$step: $1 with the password $2: $(cat -v "$work/now-seen")"
	! grep -qF '#' "$work/now-seen" || fail "$step: $1 is in with the password $2"
	sees "login:" 15 || fail "$step: no question after a wrong password"
}

port 0 # a port that is not there
console &
sleep 1
[ "$(wc -l < "$work/consoles")" = 1 ] && [ ! -s "$work/line-seen" ] || fail "$step: writes to a port that is not there"
port 4
pkill -f 'gluur/console$' && pkill -x sleep || :
: > "$work/before"
sees "login:" || fail "$step: no question: $(cat -v "$work/line-seen")"
[ "$(grep -c "based on Alpine" "$work/line-seen")" = 1 ] || fail "$step: no name of the system: $(cat -v "$work/line-seen")"
[ "$(tr -d '\r' < "$work/line-seen" | grep -cx "Gluur 1.2.3-test for Board A and Board B")" = 1 ] || fail "$step: no version: $(cat -v "$work/line-seen")"
password_file '!'
gives 0 changed
for p in "" "*" "!" "x" "$P1"; do stays_out root "$p"; done
for user in sshd gluur-web nobody none; do stays_out $user ""; done
mv "$r/run/gluur-shadow" "$work/no-shadow"
stays_out root ""
mv "$work/no-shadow" "$r/run/gluur-shadow"
echo "ok: the serial port asks for a login, and without a password nobody gets in"

step="serial port, password"
password_file "$H1"
gives 0 changed
stays_out root "$P2"
gets_in "$P1"
fresh; types "exit"
sees "login:" || fail "$step: no question after the end"
gets_in "$P1"
gives 0 changed # the same one
# shellcheck disable=SC2016
{ fresh; types 'echo still $((1 + 1))'; }
sees "still 2" || fail "$step: ends without a change"
fresh; types 'sleep 600'
password_file "$H2"
gives 0 changed
sees "login:" || fail "$step: the login stays after a change of the password"
! pgrep -a -x sleep | grep -q "sleep 600" || fail "$step: a program of the login goes on"
stays_out root "$P1"
gets_in "$P2"
wish off; gives 0 changed
# shellcheck disable=SC2016
{ fresh; types 'echo still $((1 + 2))'; }
sees "still 3" || fail "$step: SSH off ends the login on the serial port"
wish on
password_file '!'
fresh; changed || :
sees "login:" || fail "$step: the login stays without a password"
stays_out root "$P2"
echo "ok: the serial port takes root's password; a new password ends an open login, and SSH off does not"

step="serial port, wrong passwords"
password_file "$H1"; gives 0 changed
begin=$(date +%s) questions=$(wc -l < "$work/consoles")
for i in 1 2 3 4 5 6 7 8 9; do stays_out root "wrong $i"; done
took=$(($(date +%s) - begin))
[ $took -ge 27 ] || fail "$step: 9 in $took s"
gets_in "$P1"
fresh; types exit; sees "login:" || fail "$step: no question"
echo "ok: 9 wrong passwords on the serial port take $took s and $(($(wc -l < "$work/consoles") - questions)) new questions, then the right one works"
keys; wish on; gives 0 changed

# From one address now
step="penalties"
from_one() {
	printf '%s\n' "$1" > "$work/password"
	SSH_ASKPASS=$work/askpass SSH_ASKPASS_REQUIRE=force timeout 30 ssh -F /dev/null -b "$2" -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 \
		-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1 echo in 2> "$work/ssh-said"
}
i=0
while from_one wrong 127.9.0.1 || grep -q 'Permission denied' "$work/ssh-said"; do
	i=$((i + 1))
	[ $i -lt 10 ] || fail "$step: 10 wrong passwords and no penalty"
done
[ -z "$(from_one "$P1" 127.9.0.1)" ] || fail "$step: the right password works at once"
yes_ from_one "$P1" 127.9.0.2
begin=$(date +%s)
until [ "$(from_one "$P1" 127.9.0.1)" = in ]; do
	[ $(($(date +%s) - begin)) -lt 120 ] || fail "$step: for ever"
	sleep 2
done
echo "ok: after $i wrong passwords an address has to wait, here $(($(date +%s) - begin)) s, and others do not"

# Not even as an argument of a program, which every user can read.
step="secrets"
password_file "$H2"
in_root strace -f -qq -s 4096 -e trace=execve -o /trace /usr/lib/gluur/system-apply now > /dev/null 2>&1 || fail "$step: strace"
[ "$(shadow)" = "$H2" ] && grep -q flock "$r/trace" || fail "$step: no trace"
for secret in SaltForTest "horse" "$P2" "$P3"; do
	! grep -qF "$secret" "$r/trace" || fail "$step: as an argument"
	! logs | grep -qF "$secret" || fail "$step: in the log: $(logs | grep -F "$secret" | cut -c 1-80)"
done
for line in "root: no password" "root: has the password" "SSH: on" "SSH: off" "SSH: number of keys: 1" "SSH: the list of keys from the page is not valid" "Accepted password for root" "Failed password for root"; do
	logs | grep -q "$line" || fail "the log does not say: $line"
done
echo "ok: the log says what changed, and has no password and no hash"
