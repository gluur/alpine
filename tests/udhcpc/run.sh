#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Tests udhcpc.script with a fake "ip" and "resolv". SCRIPT_SH selects the shell.
here=$(cd "$(dirname "$0")" && pwd) || exit 1
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$tmp/bin"
sed -e "s|/usr/lib/gluur|$tmp|g" -e "s|/run/gluur-net|$tmp/net|g" "$here/../../rootfs/usr/lib/gluur/udhcpc.script" > "$tmp/script"

# Keeps the addresses in a file and the number of default routes in another.
# Writes down each call that changes something.
cat > "$tmp/bin/ip" <<'FAKE'
#!/bin/sh
case "$*" in
"-4 addr show dev eth7")
	echo '2: eth7: <BROADCAST,MULTICAST,UP> mtu 1500 qdisc mq state UP qlen 1000'
	while read -r address; do
		echo "    inet $address brd 192.0.2.255 scope global eth7"
		echo '       valid_lft forever preferred_lft forever'
	done < "$T/addresses"
	exit 0 ;;
esac
echo "$*" >> "$T/calls"
case "$*" in
"-4 addr del "*)
	if [ -n "$CASCADE" ]; then : > "$T/left"
	else grep -vxF "$4" "$T/addresses" > "$T/left"; fi
	mv "$T/left" "$T/addresses" ;;
"-4 addr add "*) echo "$4" >> "$T/addresses" ;;
"-4 route del default dev eth7")
	count=$(cat "$T/defaults")
	[ "$count" -gt 0 ] || exit 2
	echo $((count - 1)) > "$T/defaults" ;;
"-4 route add "*) [ -z "$FAIL" ] || [ "$6" != "$FAIL" ] || exit 2 ;;
"link set dev eth7 up") ;;
*) echo "fake ip: not expected: $*" >&2; echo "BAD CALL" >> "$T/calls"; exit 1 ;;
esac
FAKE
cat > "$tmp/resolv" <<'FAKE'
#!/bin/sh
echo resolv >> "$T/calls"
cat > "$T/resolv.conf"
exit "${RESOLV_EXIT:-0}"
FAKE
chmod +x "$tmp/bin/ip" "$tmp/resolv"

passed=0 failed=0

# Name, addresses before, number of default routes before
start() {
	name=$1
	: > "$tmp/calls"
	: > "$tmp/addresses"
	for a in $2; do echo "$a" >> "$tmp/addresses"; done
	echo "$3" > "$tmp/defaults"
	echo 'nameserver 203.0.113.99' > "$tmp/resolv.conf"
}

# VARIABLE=VALUE... -- [ARGUMENT]   with nothing else in the environment
run() {
	n=$#
	while [ "$n" -gt 0 ]; do
		n=$((n - 1)) word=$1
		shift
		if [ "$word" = -- ]; then
			set -- "$@" "${SCRIPT_SH:-sh}" "$tmp/script"
		else
			set -- "$@" "$word"
		fi
	done
	env -i PATH="$tmp/bin:$PATH" T="$tmp" interface=eth7 "$@" 2> "$tmp/stderr"
	status=$?
}

check() { # what, expected, found
	if [ "$2" = "$3" ]; then
		passed=$((passed + 1))
	else
		failed=$((failed + 1))
		printf 'FAIL %s: %s\n--- expected\n%s\n--- found\n%s\n' "$name" "$1" "$2" "$3"
	fi
}

# Calls, addresses after, resolv.conf after
expect() {
	check 'exit status' 0 "$status"
	check 'standard error' '' "$(cat "$tmp/stderr")"
	check calls "$1" "$(cat "$tmp/calls")"
	check addresses "$2" "$(cat "$tmp/addresses")"
	check resolv.conf "$3" "$(cat "$tmp/resolv.conf")"
}

del='-4 route del default dev eth7'
untouched='nameserver 203.0.113.99'

start 'deconfig with addresses' '192.0.2.7/24 198.51.100.1/16' 0
run -- deconfig
expect '-4 addr del 192.0.2.7/24 dev eth7
-4 addr del 198.51.100.1/16 dev eth7
link set dev eth7 up
resolv' '' ''

start 'deconfig without address' '' 0
run -- deconfig
expect 'link set dev eth7 up
resolv' '' ''

for event in bound renew; do
	start "$event, all values" '' 1
	run ip=192.0.2.7 mask=24 broadcast=192.0.2.255 router=192.0.2.1 \
		dns='192.0.2.2 192.0.2.3' search='a.example b.example' domain=c.example -- "$event"
	expect "-4 addr add 192.0.2.7/24 broadcast 192.0.2.255 dev eth7
$del
$del
-4 route add default via 192.0.2.1 dev eth7 metric 200
resolv" 192.0.2.7/24 'search a.example b.example
nameserver 192.0.2.2
nameserver 192.0.2.3'

	start "$event, no optional value" '' 0
	run ip=192.0.2.7 mask=24 -- "$event"
	expect "-4 addr add 192.0.2.7/24 dev eth7
$del
resolv" 192.0.2.7/24 ''

	start "$event, address already there" 192.0.2.7/24 0
	run ip=192.0.2.7 mask=24 broadcast=192.0.2.255 domain=c.example -- "$event"
	expect "$del
resolv" 192.0.2.7/24 'search c.example'
done

start 'address there, with others' '198.51.100.1/24 192.0.2.7/24 192.0.2.70/24' 0
run ip=192.0.2.7 mask=24 -- renew
expect "-4 addr del 198.51.100.1/24 dev eth7
-4 addr del 192.0.2.70/24 dev eth7
$del
resolv" 192.0.2.7/24 ''

start 'other prefix length' 192.0.2.7/25 0
run ip=192.0.2.7 mask=24 -- renew
expect "-4 addr del 192.0.2.7/25 dev eth7
-4 addr add 192.0.2.7/24 dev eth7
$del
resolv" 192.0.2.7/24 ''

start 'address goes away with the old one' '192.0.2.9/24 192.0.2.7/24' 0
run CASCADE=1 ip=192.0.2.7 mask=24 -- renew
expect "-4 addr del 192.0.2.9/24 dev eth7
-4 addr add 192.0.2.7/24 dev eth7
$del
resolv" 192.0.2.7/24 ''

start 'several routers, one fails' 192.0.2.7/24 3
run FAIL=192.0.2.1 ip=192.0.2.7 mask=24 router='192.0.2.1 192.0.2.4 192.0.2.5' dns=192.0.2.2 -- bound
expect "$del
$del
$del
$del
-4 route add default via 192.0.2.1 dev eth7 metric 200
-4 route add default via 192.0.2.4 dev eth7 metric 201
-4 route add default via 192.0.2.5 dev eth7 metric 202
resolv" 192.0.2.7/24 'nameserver 192.0.2.2'

start 'static routes, one fails' 192.0.2.7/24 1
run FAIL=192.0.2.4 ip=192.0.2.7 mask=24 router=192.0.2.1 dns=192.0.2.2 \
	staticroutes='192.0.2.0/24 0.0.0.0 10.0.0.0/8 192.0.2.4 0.0.0.0/0 192.0.2.5' -- bound
expect "$del
$del
-4 route add 10.0.0.0/8 via 192.0.2.4 dev eth7 metric 200
-4 route add 0.0.0.0/0 via 192.0.2.5 dev eth7 metric 200
resolv" 192.0.2.7/24 'nameserver 192.0.2.2'

start 'only a static route on the own network' 192.0.2.7/24 0
run ip=192.0.2.7 mask=24 router=192.0.2.1 staticroutes='192.0.2.0/24 0.0.0.0' -- bound
expect "$del
resolv" 192.0.2.7/24 ''

start 'last route and resolv fail' 192.0.2.7/24 0
run FAIL=192.0.2.1 RESOLV_EXIT=1 ip=192.0.2.7 mask=24 router=192.0.2.1 -- bound
expect "$del
-4 route add default via 192.0.2.1 dev eth7 metric 200
resolv" 192.0.2.7/24 ''

start 'time servers' 192.0.2.7/24 0
run ip=192.0.2.7 mask=24 ntpsrv='192.0.2.2 192.0.2.3' -- bound
check 'time servers' '192.0.2.2
192.0.2.3' "$(cat "$tmp/net/ntp")"
ln -s "$tmp/elsewhere" "$tmp/net/ntp.new"
run ip=192.0.2.7 mask=24 ntpsrv=192.0.2.4 -- renew
check 'not through a link' '192.0.2.4 no' "$(cat "$tmp/net/ntp") $([ -e "$tmp/elsewhere" ] && echo yes || echo no)"
run ip=192.0.2.7 mask=24 -- renew
check 'none any more' no "$([ -e "$tmp/net/ntp" ] && echo yes || echo no)"
run ip=192.0.2.7 mask=24 ntpsrv=192.0.2.4 -- renew
run -- deconfig
check 'gone with the address' no "$([ -e "$tmp/net/ntp" ] && echo yes || echo no)"

for event in leasefail nak other ''; do
	start "nothing for '$event'" 198.51.100.1/24 1
	run ip=192.0.2.7 mask=24 router=192.0.2.1 dns=192.0.2.2 -- "$event"
	expect '' 198.51.100.1/24 "$untouched"
done
start 'nothing without argument' 198.51.100.1/24 1
run ip=192.0.2.7 mask=24 router=192.0.2.1 dns=192.0.2.2 --
expect '' 198.51.100.1/24 "$untouched"

check 'first two lines' '#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause' "$(head -n 2 "$here/../../rootfs/usr/lib/gluur/udhcpc.script")"

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
