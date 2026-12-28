#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# "gluur-card guard" with a stand-in for the server, and a pipe in place of the watchdog. Each case is a machine of its own: the first
# process there stands for init and notes when the guard asks it for a restart. 10 seconds without an answer are too long here, and 30
# seconds with one are good. ROOT and CC as in tests/boot/run.sh.
set -eu
PATH=$PATH:/usr/sbin:/sbin
top=$(cd "$(dirname "$0")/../.." && pwd)
: "${ROOT:?}" "${CC:=cc}"
work=$(mktemp -d "${TMPDIR:-/tmp}/guard-test.XXXXXX")
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
$CC -O2 -Wall -Wextra -Werror -static -o "$work/card" "$top/tools/card.c"
$CC -O2 -static -o "$work/standin" "$top/tests/guard/standin.c"
cat > "$work/test.sh" <<'EOF'
PORT=4433 NOTE=/var/lib/gluur/server-hung
trap 'echo asked >> /asked' TERM
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: $2, not $3"; fi; }
pass() { i=0; while [ $i -lt "$1" ]; do sleep 1; i=$((i + 1)); done; }
asked() { [ -e /asked ] && echo yes || echo no; }
note() { [ -e $NOTE ] && echo note || echo none; }
# Opens the pipe anew: what came before is gone.
fed() { : > /food; pass 7; [ -s /food ] && echo fed || echo hungry; }
runs() { /standin "$@" & pid=$!; echo "$pid 0.0.0.0 $PORT" > /run/gluur-server; }
guard() { gluur-card guard & guard=$!; }
ip link set lo up
mkfifo /dev/watchdog
exec 5<> /dev/watchdog # so that the pipe stays
cat <&5 >> /food &
case $1 in
good)
	: > $NOTE; runs tls $PORT; guard; pass 20
	is "the note stays for a while" "$(note)" note; pass 20
	is "a server that answers" "$(asked) $(note) $(fed)" "no none fed"
	gluur-card answers 0.0.0.0 $PORT; is "answers" $? 0
	kill -STOP $pid; pass 45; is "somebody stopped it with a signal" "$(asked) $(fed)" "no fed" ;;
ends) runs ends $PORT; guard; pass 45; is "a server that ends the connection" "$(asked)" no ;;
hangs)
	runs hangs $PORT; guard; /standin role update & update=$!
	pass 60; is "it hangs during an update" "$(asked) $(note)" "no none"
	kill $update; pass 60; is "it hangs" "$(asked) $(note)" "yes note"
	is "the guard feeds until the device restarts" "$(fed)" fed ;;
again) : > $NOTE; runs hangs $PORT; guard; pass 90; is "it hangs again: only once" "$(asked) $(fed)" "no fed" ;;
lost) : > /run/gluur-state-lost; runs hangs $PORT; guard; pass 60; is "nothing can be stored" "$(asked) $(note)" "no none" ;;
readonly) rm -r /var/lib/gluur; : > /var/lib/gluur; runs hangs $PORT; guard; pass 60; is "no note can be made" "$(asked)" no ;;
deaf) runs deaf; guard; pass 25; is "no port" "$(asked) $(note)" "yes note"; gluur-card answers 127.0.0.1 $PORT; is "answers" $? 1 ;;
other) runs other $PORT; guard; pass 25; is "something else than TLS" "$(asked)" yes ;;
many)
	runs hangs $PORT; sleep 1; /standin open $PORT 45 & guard; pass 60; is "too many connections" "$(asked) $(note)" "no none"
	gluur-card answers 127.0.0.1 $PORT; is "answers" $? 3 ;;
none) guard; pass 30; is "no server" "$(asked) $(fed)" "no fed" ;;
crashes)
	guard; for n in 1 2 3 4 5 6; do runs deaf; pass 6; kill $pid; rm /run/gluur-server; pass 1; done
	is "a server that crashes again and again" "$(asked) $(note)" "no none" ;;
killed)
	runs hangs $PORT; guard; first=$guard; guard; pass 3; kill -9 $first; pass 6
	is "the second guard goes on" "$(pgrep -f 'gluur-card guard' | grep -c .) $(fed)" "2 fed"
	pass 45; is "and restarts" "$(asked)" yes ;;
stopped)
	guard; first=$guard; sleep 1; guard; pass 7; kill -STOP $first
	is "one that hangs: nobody else feeds" "$(fed)" hungry ;;
trial)
	echo gluur.system=b gluur.start=trial gluur.limit=20 > /line; runs hangs $PORT; guard; pass 15; is "a trial, not yet" "$(asked)" no
	pass 15; is "a trial" "$(asked) $(note) $(fed)" "yes none fed" ;;
stays)
	echo gluur.system=b gluur.start=trial gluur.limit=20 gluur.hung=10 > /line; guard; pass 10; : > /run/gluur-system-stays
	pass 20; is "a trial that stays" "$(asked)" no
	runs hangs $PORT; pass 60; is "and hangs later" "$(asked) $(note)" "yes note" ;;
restart) guard; : > /run/gluur-ends; pass 10; is "the end of the system" "$(asked) $(fed)" "no fed" ;;
esac
EOF
cases="good ends hangs again lost readonly deaf other many none crashes killed stopped trial stays restart"
for case in $cases; do
	r=$work/$case
	cp -a "$ROOT" "$r"
	cp "$work/card" "$r/sbin/gluur-card"
	cp "$work/standin" "$work/test.sh" "$r/"
	mkdir -p "$r/dev" "$r/run" "$r/var/lib/gluur"
	: > "$r/dev/null"
	echo gluur.system=a gluur.start=kept gluur.hung=10 > "$r/line"
	truncate -s 60M "$r/card"
	# The time of a trial counts from the start of the machine, and that of this one is long ago.
	# shellcheck disable=SC2016
	unshare -UrnmpfT --boottime "-$(cut -d . -f 1 /proc/uptime)" --kill-child sh -c '
		mount --bind /dev/null "$1/dev/null" && mount -t proc proc "$1/proc" && mount --bind "$1/line" "$1/proc/cmdline" || exit 1
		exec chroot "$1" /usr/bin/env -i GLUUR_CARD=/card PATH=/usr/sbin:/usr/bin:/sbin:/bin sh /test.sh "$2"' _ "$r" "$case" < /dev/null > "$work/$case.log" 2>&1 &
done
wait
for case in $cases; do cat "$work/$case.log"; done > "$work/log"
if grep FAIL "$work/log" || [ "$(grep -c '^ok' "$work/log")" != 26 ]; then
	cat "$work/log"
	echo "FAIL: the guard" >&2
	exit 1
fi
[ -z "${VERBOSE:-}" ] || cat "$work/log"
echo "ok: the guard feeds, restarts the device once for a server that hangs, and not for one that is stopped, new, full or busy with an update"
