#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# The clock: the real ntpd of the root file system with small time servers, in a
# network of their own. ROOT and CC as for tests/login/run.sh. Needs python3.
# shellcheck disable=SC2015 # "a && b || fail": fail does not return
# shellcheck disable=SC2016,SC2059 # the texts are formats for printf, and $(...) in them must stay as it is
set -eu
PATH=$PATH:/usr/sbin:/sbin
fail() { echo "FAIL: $*" >&2; exit 1; }

if [ "${1:-}" != inside ]; then
	here=$(cd "$(dirname "$0")" && pwd)
	: "${ROOT:?}"
	work=$(mktemp -d "${TMPDIR:-/tmp}/time-test.XXXXXX")
	trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
	cp -a "$ROOT" "$work/root"
	cp "$here/server.py" "$work/"
	${CC:-cc} -shared -fPIC -o "$work/root/clock.so" "$here/clock.c"
	unshare -Urnmpf --kill-child "$here/run.sh" inside "$work" < /dev/null
	exit
fi

work=$2
r=$work/root
S=$r/var/lib/gluur/state/system
PAGE=$r/run/gluur-time
in_root() { chroot "$r" /usr/bin/env -i LD_PRELOAD=/clock.so PATH=/stubs:/usr/sbin:/usr/bin:/sbin:/bin "$@"; }
apply() { in_root /usr/lib/gluur/time start >> "$work/said" 2>&1; }
page() { sed -n "s/^$1 //p" "$PAGE" 2> /dev/null; }
args() { tr '\0' ' ' < "/proc/$(cat "$r/run/gluur-ntp/pid")/cmdline"; }
until_page() { # field, value
	for _ in $(seq 150); do
		[ "$(page "$1")" != "$2" ] || return 0
		sleep 0.1
	done
	fail "$step: not $1 $2: $(cat "$PAGE" "$work/said" "$r/log" | tail -n 20)"
}
write() { (umask 077 && printf "$@" > "$S/new") && mv -T "$S/new" "$S/time"; }

mkdir -p "$r/stubs" "$r/dev" "$r/run" "$S" "$r/var/lib/gluur/misc"
for d in null zero random urandom; do : > "$r/dev/$d"; mount --bind "/dev/$d" "$r/dev/$d"; done
mount -t proc proc /proc
mount -t proc proc "$r/proc"
ip link set lo up
sed -i 's/^ntp:x:[0-9]*:[0-9]*:/ntp:x:0:0:/' "$r/etc/passwd"
sed -i 's/^ntp:x:[0-9]*:/ntp:x:0:/' "$r/etc/group"
sed -i "s/chown 0:42/chown 0:0/" "$r/usr/lib/gluur/system-apply" # there is only one group
echo "127.0.0.1 localhost pool.ntp.org" > "$r/run/gluur-hosts"
in_root syslogd -n -O /log -S -s 0 &
for server in "127.0.0.1 0.2" "127.0.0.5 -0.3" "127.0.0.6 5000000"; do
	# shellcheck disable=SC2086 # two words
	"$work/server.py" $server &
done
sleep 0.5

CLOCK=$r/var/lib/gluur/misc/shutdowntime
stored() { stat -c %Y "$CLOCK"; }
is_now() { [ $(($(date +%s) - $(stored))) -le "${1:-3}" ] && [ $(($(date +%s) - $(stored))) -ge 0 ] || fail "$step: stored: $(stored), not $(date +%s)"; }

step="without a file"
apply || fail "$step: $(cat "$work/said")"
sleep 3 # it has said something, and nobody reads that yet
kill -0 "$(cat "$r/run/gluur-ntp/pid")" || fail "$step: ntpd ends if nobody reads what it says"
in_root /usr/lib/gluur/time watch &
watch=$!
case "$(args)" in *" -N -p pool.ntp.org ") ;; *) fail "$step: $(args)" ;; esac
until_page state synced
[ "$(page server)" = 127.0.0.1 ] || fail "$step: $(cat "$PAGE")"
case "$(page offset)" in 0.[12]*) ;; *) fail "$step: $(cat "$PAGE")" ;; esac
[ $(($(date +%s) - $(page checked))) -le 3 ] || fail "$step: $(cat "$PAGE")"
[ "$(stat -c %a "$PAGE")" = 644 ] || fail "$step: mode"
[ ! -e "$r/set" ] || fail "$step: a small difference sets the clock"
sleep 0.3
is_now
echo "ok: without a file: pool.ntp.org, and the page gets state, time of the answer, difference and address"

step="nothing changed"
pid=$(cat "$r/run/gluur-ntp/pid")
write 'ntp on\n'
apply
apply
[ "$(cat "$r/run/gluur-ntp/pid")" = "$pid" ] && kill -0 "$pid" && [ "$(page state)" = synced ] || fail "$step: ntpd was started again"

step="own server"
write 'ntp on\nserver 127.0.0.5\n'
begin=$(date +%s)
apply
until_page server 127.0.0.5
[ $(($(date +%s) - begin)) -le 5 ] || fail "$step: slow"
! kill -0 "$pid" 2> /dev/null || fail "$step: the old one runs"
case "$(page offset)" in -0.[23]*) ;; *) fail "$step: $(cat "$PAGE")" ;; esac
write 'ntp on\nserver nowhere.invalid\nserver 127.0.0.9:12345\nserver 2001:db8::1\nserver 127.0.0.1:123\n'
apply
case "$(args)" in *" -N -p nowhere.invalid -p 127.0.0.9:12345 -p 2001:db8::1 -p 127.0.0.1:123 ") ;; *) fail "$step: $(args)" ;; esac
until_page server 127.0.0.1
echo "ok: if nothing changed, ntpd goes on; own servers, one of four answers"

step="no answer"
write 'ntp on\nserver 127.0.0.9\n'
apply
until_page state waiting
sleep 5
[ "$(cat "$PAGE")" = "state waiting" ] || fail "$step: $(cat "$PAGE")"

step="far away"
write 'ntp on\nserver 127.0.0.6\n'
apply
until_page state synced
[ $(($(tail -n 1 "$r/set") - $(date +%s) - 5000000)) -ge -5 ] && [ -n "$(page checked)" ] || fail "$step: $(cat "$r/set" "$PAGE")"
sleep 1
grep -q "setting time to .*offset +\(5000000\|4999999\)[.]" "$r/log" || fail "$step: not in the log: $(tail -n 5 "$r/log")"
touch -d @1000 "$CLOCK"
write 'ntp on\nserver 127.0.0.5\n'
apply
until_page server 127.0.0.5
sleep 0.3
is_now
echo "ok: no server answers: waiting; a clock that is far away is set at once"

step="off"
write 'ntp off\nserver 127.0.0.1\n'
apply
until_page state off
[ "$(cat "$PAGE")" = "state off" ] && ! pgrep -x ntpd > /dev/null || fail "$step: $(cat "$PAGE")"
apply
echo "ok: off: no ntpd"

step="bad files"
bad() {
	: > "$r/log"
	write 'ntp off\n'
	apply
	"$@"
	: > "$work/said"
	apply || fail "$step: $*"
	case "$(args)" in *" -N -p pool.ntp.org ") ;; *) fail "$step: $*: $(args)" ;; esac
	grep -q "time: the file with the time servers is not valid" "$r/log" || fail "$step: $*: not in the log: $(tail -n 5 "$r/log")"
}
long=$(printf 'a%.0s' $(seq 254))
for text in '' '\n' 'ntp on' 'ntp maybe\n' 'ntp on \n' 'ntp on\r\n' 'server a\nntp on\n' 'ntp on\nntp off\n' 'ntp off\nserver -x\n' 'ntp on\nserver\n' \
	'ntp on\nserver \n' 'ntp on\nserver a b\n' 'ntp on\nserver a;reboot\n' 'ntp on\nserver $(reboot)\n' 'ntp on\nserver *\n' 'ntp on\nserver ../a\n' \
	'ntp on\nserver keyno:1:a\n' 'ntp on\nserver a:b\n' 'ntp on\nserver a:0\n' 'ntp on\nserver a:65536\n' 'ntp on\nserver :1\n' \
	'ntp on\nserver a\nserver b\nserver c\nserver d\nserver e\n' "ntp on\nserver $long\n" 'ntp on\nserver a' 'ntp on\nserver a\000b\n' 'ntp off\n\n' \
	'ntp on\nserver \303\251.example\n'; do
	bad write "$text"
done
mode() { write 'ntp on\nserver 127.0.0.5\n' && chmod 644 "$S/time"; }
link() { mv "$S/time" "$S/elsewhere" && ln -s elsewhere "$S/time"; }
folder() { rm -f "$S/time" && mkdir "$S/time"; }
bad mode
bad link
rm "$S/time"
bad folder
rmdir "$S/time"
echo "ok: a file that is wrong, damaged, a link or readable by others means the default, and the log says so"

step="gluur.conf"
echo 'NTPD_OPTS="-p 127.0.0.5"' > "$r/var/lib/gluur/gluur.conf"
write 'ntp on\nserver 127.0.0.1\n'
apply
case "$(args)" in *" -S /bin/echo -p 127.0.0.5 ") ;; *) fail "$step: $(args)" ;; esac
until_page server 127.0.0.5
write 'ntp off\n'
apply
until_page state off
rm "$r/var/lib/gluur/gluur.conf"
echo "ok: NTPD_OPTS in gluur.conf goes before the servers of the page, and off before both"

step="the pipe"
write 'ntp on\nserver 127.0.0.1\n'
apply
until_page state synced
kill "$(cat "$r/run/gluur-ntp/pid")"
before=$(cat "$PAGE")
tell() { printf "$@" > "$r/run/gluur-ntp/says"; }
tell 'ntpd: reply from $(reboot): offset:+0.1 x\nntpd: reply from 1.2.3.4: offset:+0.1;x y\nntpd: reply from 1.2.3.4: offset:nan x\nreply\n\n'
tell 'ntpd: reply from 1.2.3.4: offset:-7.5 x\n'
tell '%s\n' "$(head -c 20000 /dev/zero | tr '\0' x)"
sleep 1
[ "$(cat "$PAGE")" = "$before" ] || fail "$step: $(cat "$PAGE")"
# The next one goes on with what the page has.
kill $watch
pkill -f "time watch" || :
in_root /usr/lib/gluur/time watch &
sleep 0.5
tell 'unsync\n'
until_page state waiting
[ "$(page checked)" = "$(echo "$before" | sed -n 's/^checked //p')" ] || fail "$step: the time of the last answer is gone"
grep -q "time: no time server answers" "$r/log" || fail "$step: not in the log: $(tail -n 5 "$r/log")"
apply # it had ended
until_page state synced
echo "ok: nothing wrong gets from ntpd to the page; without answers: waiting, with the time of the last one"

step="off before watch runs"
pkill -f "time watch"
write 'ntp off\n'
apply
[ "$(cat "$PAGE")" = "state off" ] || fail "$step: $(cat "$PAGE")"
in_root /usr/lib/gluur/time watch &
sleep 1
[ "$(cat "$PAGE")" = "state off" ] || fail "$step: later: $(cat "$PAGE")"

step="system-changed"
in_root /usr/lib/gluur/system-apply serve &
write 'ntp on\nserver 127.0.0.5\n'
begin=$(date +%s)
in_root /usr/lib/gluur/system-changed || fail "$step: $(tail -n 20 "$r/log")"
[ $(($(date +%s) - begin)) -le 5 ] || fail "$step: slow"
until_page server 127.0.0.5
[ "$(awk '/^PPid/ {print $2}' "/proc/$(cat "$r/run/gluur-ntp/pid")/status")" = 1 ] || fail "$step: ntpd is a child"
printf '#!/bin/sh\nexit 1\n' > "$r/stubs/start-stop-daemon"
chmod 755 "$r/stubs/start-stop-daemon"
write 'ntp on\nserver 127.0.0.1\n'
in_root /usr/lib/gluur/system-changed || fail "$step: an ntpd that does not start is an error for root's password"
grep -q "time: ntpd does not start" "$r/log" || fail "$step: not in the log: $(tail -n 5 "$r/log")"
rm "$r/stubs/start-stop-daemon"
in_root /usr/lib/gluur/system-changed
until_page server 127.0.0.1
in_root /usr/lib/gluur/time stop
! pgrep -x ntpd > /dev/null || fail "$step: stop"
echo "ok: system-changed applies it in time; if ntpd does not start, the log says so, and the next change tries again"

# The time for the next start
step="stored each time"
again() { # kills "watch" and starts it with a short interval
	pkill -f "time watch" || :
	in_root /usr/lib/gluur/time watch &
	sleep 0.5
}
echo 'gluur_clock_every=2' > "$r/var/lib/gluur/gluur.conf"
FAR=$(($(date +%s) + 9000000))
write 'ntp on\nserver 127.0.0.5\n'
apply
again
until_page state synced
touch -d @$FAR "$CLOCK"; sleep 3.5; is_now
touch -d @1000 "$CLOCK"; sleep 3.5; is_now
touch -d @1000 "$CLOCK"; sleep 3.5; is_now
write 'ntp off\n'
apply
until_page state off
touch -d @$FAR "$CLOCK"; sleep 3.5
[ "$(stored)" = $FAR ] || fail "$step: off, and an earlier time was stored"
touch -d @1000 "$CLOCK"; sleep 3.5; is_now
write 'ntp on\nserver 127.0.0.9\n'
apply
until_page state waiting
touch -d @$FAR "$CLOCK"; sleep 3.5
[ "$(stored)" = $FAR ] || fail "$step: no answer, and an earlier time was stored"
for how in missing link folder; do
	rm -rf "$CLOCK"
	case $how in link) echo x > "$r/elsewhere"; touch -d @1000 "$r/elsewhere"; ln -s /elsewhere "$CLOCK" ;; folder) mkdir "$CLOCK"; touch -d @1000 "$CLOCK" ;; esac
	sleep 3.5
	is_now
	[ -f "$CLOCK" ] && [ ! -L "$CLOCK" ] || fail "$step: $how"
done
[ "$(stat -c %Y "$r/elsewhere")" = 1000 ] || fail "$step: through the link"
echo "ok: the time is stored each time; an earlier one only while a server confirms the clock"

step="cannot be stored"
touch -d @1000 "$CLOCK"
mount --bind "$r/var/lib/gluur/misc" "$r/var/lib/gluur/misc"
mount -o remount,bind,ro "$r/var/lib/gluur/misc"
: > "$r/log"
sleep 7
[ "$(grep -c "the time cannot be stored" "$r/log")" = 1 ] && [ "$(stored)" = 1000 ] || fail "$step: $(cat "$r/log")"
write 'ntp on\nserver 127.0.0.5\n'
apply
until_page state synced
umount "$r/var/lib/gluur/misc"
sleep 3.5
is_now
echo "ok: if it cannot be stored, the log says so once, everything goes on, and later it is stored again"

step="at the end"
pkill -f "time watch"
touch -d @$FAR "$CLOCK"
in_root /usr/lib/gluur/time keep
is_now
write 'ntp off\n'
apply
touch -d @$FAR "$CLOCK"
in_root /usr/lib/gluur/time keep
[ "$(stored)" = $FAR ] || fail "$step: off, and an earlier time was stored"
rm "$PAGE"
touch -d @1000 "$CLOCK"
in_root /usr/lib/gluur/time keep
is_now

step="the start of the clock"
begins() { # seconds
	rm -f "$r/set"
	in_root /usr/lib/gluur/time begin > "$work/said" 2>&1 || fail "$step: $(cat "$work/said")"
	[ "$(cat "$r/set")" = "$1" ] || fail "$step: $(cat "$r/set") and not $1"
}
D=$r/usr/share/gluur/date
grep -qxE '[0-9]{10}' "$D" || fail "$step: no date of the version"
echo 1700000000 > "$D"
touch -d @1700000005 "$CLOCK"; begins 1700000005
: > "$CLOCK"; touch -d @1700000005 "$CLOCK"; begins 1700000005
head -c 5000 /dev/urandom > "$CLOCK"; touch -d @1700000005 "$CLOCK"; begins 1700000005
touch -d @1699999999 "$CLOCK"; begins 1700000000
grep -q "date of this version" "$work/said" || fail "$step: not in the log"
touch -d @0 "$CLOCK"; begins 1700000000
touch -d @-5000 "$CLOCK"; begins 1700000000
touch -d @4000000000 "$CLOCK"; begins 4000000000
rm "$CLOCK"; begins 1700000000
mkdir "$CLOCK"; begins 1700000000; rmdir "$CLOCK"
ln -s nowhere "$CLOCK"; begins 1700000000; rm "$CLOCK"
touch -d @1650000000 "$CLOCK"
for text in "" "x" "-5" "1700000000000000"; do echo "$text" > "$D"; begins 1650000000; done
rm "$D"; begins 1650000000
echo "ok: the clock starts with the later of the stored time and the date of the version, whatever is wrong with one of them"

step="from the router"
D=$r/run/gluur-net/ntp
mkdir -p "$r/run/gluur-net"
rm -rf "$r/run/gluur-ntp/synced"
expect() { case "$(args)" in *" -N $1 ") ;; *) fail "$step: $2: $(args)" ;; esac; }
echo 127.0.0.5 > "$D"
write 'ntp on\n'
apply
expect "-p 127.0.0.5 -p pool.ntp.org" "before the default"
printf '10.0.0.1 10.0.0.2\n10.0.0.3\n10.0.0.4\n10.0.0.5\n' > "$D"
apply
expect "-p 10.0.0.1 -p 10.0.0.2 -p 10.0.0.3 -p pool.ntp.org" "four in all"
write 'ntp on\nserver a.example\nserver 10.0.0.1\n'
apply
expect "-p a.example -p 10.0.0.1" "chosen before there was time-dhcp"
use() { (umask 077 && printf "$1" > "$S/time-dhcp"); }
use 'on\n'
apply
expect "-p a.example -p 10.0.0.1 -p 10.0.0.2 -p 10.0.0.3" "behind those of the file"
write 'ntp on\nserver a.example\n'
use 'off\n'
apply
expect "-p a.example" "off"
for text in 'on\n' 'off' 'no\n' ''; do
	use "$text"
	apply
	expect "-p a.example -p 10.0.0.1 -p 10.0.0.2 -p 10.0.0.3" "not off: $text"
done
rm "$S/time-dhcp"
printf '%s\n' 'a.example' '1.2.3' '1.2.3.4.5' '256.1.1.1' '1.2.3.4;reboot' '$(reboot)' '*' '-p' '0.0.0.0' '224.0.0.1' '::1' '10.0.0.9' > "$D"
write 'ntp on\n'
apply
expect "-p 10.0.0.9 -p pool.ntp.org" "only addresses of hosts"
mv "$D" "$r/elsewhere-ntp" && ln -s /elsewhere-ntp "$D"
apply
expect "-p pool.ntp.org" "a link"
rm "$D"
write 'ntp on\n'
apply
pkill -f "time watch" || :
in_root /usr/lib/gluur/time watch &
sleep 1
echo 127.0.0.5 > "$D"
until_page server 127.0.0.5
sleep 6
expect "-p 127.0.0.5 -p pool.ntp.org" "a change while it runs"
rm "$D"
echo "ok: the time servers of the router: not without time-dhcp if somebody chose servers; after those of the file, before the default, four in all, only addresses, also when they change"

step="from the browser"
B=$S/clock
echo 1700000000 > "$r/usr/share/gluur/date"
write 'ntp off\n'
apply
until_page state off
rm -f "$r/run/gluur-ntp/synced"
give() { (umask 077 && printf -- "$1" > "$B"); }
clock() { rm -f "$r/set"; in_root /usr/lib/gluur/time clock > "$work/said" 2>&1 || :; [ ! -e "$B" ] && [ ! -L "$B" ] || fail "$step: the file stays"; }
for wrong in '' 'x\n' '-5\n' '1700000000\n' '1600000000\n' '4102444800\n' '1800000000.5\n' '1800000000 1\n' '999999999999999999999\n'; do
	give "$wrong"
	clock
	[ ! -e "$r/set" ] || fail "$step: taken: $wrong"
done
give '1800000000\n'
chmod 644 "$B"
clock
[ ! -e "$r/set" ] || fail "$step: readable by others"
touch -d @1900000000 "$CLOCK"
give '1800000000\n'
clock
[ "$(cat "$r/set")" = 1800000000 ] || fail "$step: $(cat "$r/set" "$work/said")"
until_page server browser
[ "$(page state)" = off ] && [ -n "$(page checked)" ] && [ "$(stat -c %a "$PAGE")" = 644 ] || fail "$step: $(cat "$PAGE")"
[ "$(stored)" != 1900000000 ] || fail "$step: the wrong time of before stays stored"
write 'ntp on\nserver 127.0.0.9\n'
apply
until_page state waiting
sleep 1
[ "$(page server)" = browser ] || fail "$step: gone with the next change: $(cat "$PAGE")"
write 'ntp on\nserver 127.0.0.5\n'
apply
until_page server 127.0.0.5
sleep 0.5
[ -e "$r/run/gluur-ntp/synced" ] || fail "$step: no note of the time server"
write 'ntp off\n'
apply
until_page state off
give '1800000000\n'
clock
[ ! -e "$r/set" ] || fail "$step: after a time server"
in_root /usr/lib/gluur/time stop
echo "ok: the time of the browser: once, only if sensible and no time server has set the clock; the page says so"

