#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Runs server-run and net-guard with a stand-in for the server. ROOT and CC
# as in tests/boot/run.sh.
set -eu
PATH=$PATH:/usr/sbin:/sbin
here=$(cd "$(dirname "$0")" && pwd)
: "${ROOT:?}" "${CC:=cc}"
work=$(mktemp -d "${TMPDIR:-/tmp}/server-test.XXXXXX")
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
r=$work/root
cp -a "$ROOT" "$r"
$CC -static -o "$r/usr/bin/gluur" "$here/standin.c"
mkdir -p "$r/var/lib/gluur/board"
sed -i 's/^LEAST=5 /LEAST=1 /; s/^PATIENCE=25/PATIENCE=2/' "$r/usr/lib/gluur/server-run"
sed -i 's/^WAIT=60/WAIT=3/; s/^STEP=5/STEP=1/' "$r/usr/lib/gluur/net-guard"
cat > "$r/usr/lib/gluur/eth" <<'EOF'
#!/bin/sh
echo "eth $1" >> /eth
[ "$1" != start ] || { ip addr flush dev eth0; ip addr add 192.0.2.9/24 dev eth0; echo x > /run/gluur-net/resolv.conf; }
EOF
cat > "$r/test.sh" <<'EOF'
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: $2, not $3"; fi; }
count() { pgrep -f '^[^ ]+ (run|role [a-z]+) --' | wc -l; }
run() { : > /runs; : > /eth; /usr/lib/gluur/server-run > /said 2>&1 & run=$!; }
end() { kill $run; wait $run; is "$1: all processes are gone" "$(count)" 0; }
again() { sleep "$1"; n=$(wc -l < /runs); [ "$n" -ge "$2" ] && [ "$n" -le "$3" ]; is "starts again, later each time ($n)" $? 0; }
ip link set lo up
mkdir -p /run/gluur-net

run; sleep 2
is "no board" "$(count) $(cat /runs)" "0 "
is "says why" "$(grep -c 'type of this board' /said | sed 's/^[1-9]$/yes/')" yes
end "no board"
for type in alpha:cube beta:cube pcie:pcie; do
	echo "${type%:*}" > /etc/kvm/hw
	run; sleep 1
	is "options for $type" "$(cat /runs)" "run --board nanokvm-${type#*:} --state /var/lib/gluur/state --listen 0.0.0.0:443 --network on --name-file /run/gluur-name --hostname-file /run/gluur-hostname-default --system-settings /var/lib/gluur/state/system --system-changed /usr/lib/gluur/system-changed --system-keys /boot/authorized_keys --versions /var/lib/gluur/versions --images /data/images"
	is "runs" "$(count)" 3
	end "$type"
done
for mark in nanokvm-lite "" other "nanokvm-lite x"; do
	for hw in beta pcie; do
		echo $hw > /etc/kvm/hw
		echo "$mark" > /etc/gluur-board
		run; sleep 1
		case "$mark $hw" in "nanokvm-lite $hw") want=nanokvm-lite ;; *beta) want=nanokvm-cube ;; *) want=nanokvm-pcie ;; esac
		is "mark '$mark' on $hw" "$(cut -d ' ' -f 3 /runs)" $want
		end "mark"
	done
done
rm /etc/gluur-board
printf 'gluur_usb_id=1234:abcd\ngluur_board=sim\ngluur_options="--fps 5"\n' > /var/lib/gluur/gluur.conf
run; sleep 1
is "own options" "$(sed 's/.*--versions //' /runs) $(cut -d ' ' -f 3 /runs)" "/var/lib/gluur/versions --usb-id 1234:abcd --images /data/images --fps 5 sim"
cp /var/lib/gluur/gluur.conf /own
for off in gluur_system_keys gluur_system; do
	end "own options"
	{ cat /own; echo "$off="; } > /var/lib/gluur/gluur.conf
	run; sleep 1
	is "$off is empty" "$(grep -oE -e '--system-(settings|changed|keys)' /runs | tr '\n' ' ')" "$([ $off = gluur_system ] || echo '--system-settings --system-changed ')"
done
end "without settings"
cp /own /var/lib/gluur/gluur.conf
echo erase > /var/lib/gluur/boot-not-erased
run; sleep 1
is "no keys of an old owner for the page" "$(grep -oE -e '--system-(settings|changed|keys)' /runs | tr '\n' ' ')" "--system-settings --system-changed "
rm /var/lib/gluur/boot-not-erased
end "a reset that is not finished"
mv /own /var/lib/gluur/gluur.conf
run; sleep 1
/usr/lib/gluur/data stop > /dev/null; is "/data stays while the server uses it" $? 1
kill -9 "$(pgrep -f '^[^ ]+ run --')"
again 3 2 2
is "the guard sees the new one" "$(cat /run/gluur-server)" "$(pgrep -f '^[^ ]+ run --') 0.0.0.0 443"
end "killed"
is "and that there is none" "$(ls /run/gluur-server 2> /dev/null)" ""
echo 'gluur_listen="[::]:8443"' >> /var/lib/gluur/gluur.conf
run; sleep 1
is "another address for the guard" "$(cut -d ' ' -f 2- /run/gluur-server)" ":: 8443"
end "another address"
sed -i '$d' /var/lib/gluur/gluur.conf
echo ends > /mode; run
again 8 3 4
end "ends at once"
echo stubborn > /mode; run; sleep 1; end "stubborn"

echo "== who has the network"
rm /mode
/usr/lib/gluur/net-guard run > /guard 2>&1 & guard=$!
sleep 6
is "no server: Ethernet starts" "$(cat /eth)" "eth start"
run; sleep 6
is "the server takes over" "$(cat /eth) $(ls /run/gluur /run/gluur-net)" "eth stop /run/gluur:

/run/gluur-net:"
end "server"
sleep 6
is "its address stays" "$(cat /eth) $(tail -n 1 /guard)" "eth stop network: the server is gone; its last address stays"
run; sleep 2; ip addr flush dev eth0
end "server"; sleep 6
is "no address left" "$(cat /eth)" "eth start"
echo no-net > /mode; run; sleep 7
is "a server without the network" "$(tr '\n' , < /eth) $(count)" "eth stop,eth start, 2"
end "no net role"
kill $guard; /usr/lib/gluur/net-guard release
is "stop" "$(tail -n 1 /eth) $(ls /run/gluur-net)" "eth stop "
EOF
mkdir -p "$r/dev"
for d in null zero random urandom; do : > "$r/dev/$d"; done
# shellcheck disable=SC2016
unshare -Urnmpf --kill-child sh -c '
	for d in null zero random urandom; do mount --bind /dev/$d "$1/dev/$d" || exit 1; done
	mount -t proc proc "$1/proc" && ip link add eth0 type veth peer name peer0 && ip link set eth0 up || exit 1
	exec chroot "$1" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin sh /test.sh' _ "$r" < /dev/null > "$work/log" 2>&1 || :
[ -z "${VERBOSE:-}" ] || cat "$work/log"
if grep FAIL "$work/log" || [ "$(grep -c '^ok' "$work/log")" != 55 ]; then
	cat "$work/log"
	echo "FAIL: server-run and net-guard" >&2
	exit 1
fi
echo "ok: server-run and net-guard: board, options, restarts, stubborn processes, and who has the network"
