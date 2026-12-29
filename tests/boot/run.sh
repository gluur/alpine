#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# Starts the root file system's OpenRC in containers of its own, as init would:
# sysinit, boot, default, and then shutdown. The scripts that touch hardware are
# replaced by ones that note their name; fs, ssh, mdns and the services of
# the server and the network are the real ones. ROOT as in tests/services/run.sh;
# CC is a compiler for this machine that can link statically.
# shellcheck disable=SC2015 # "a && b || fail": fail does not return
set -eu
PATH=$PATH:/usr/sbin:/sbin
here=$(cd "$(dirname "$0")" && pwd)
: "${ROOT:?}" "${CC:=cc}"
work=$(mktemp -d "${TMPDIR:-/tmp}/boot-test.XXXXXX")
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; cat "$work/log" >&2; exit 1; }
r=$work/root
cp -a "$ROOT" "$r"

$CC -static -o "$work/standin" "$here/standin.c"
cp "$work/standin" "$r/usr/bin/gluur"
mkdir -p "$r/var/lib/gluur/board" "$r/var/lib/gluur/log" "$r/var/lib/gluur/state"; mkdir -m 700 "$r/var/lib/gluur/ssh"
echo beta > "$r/etc/kvm/hw"
echo x > "$r/usr/share/fw_vcodec/coda980.bin"
ssh-keygen -q -t ed25519 -N '' -f "$work/key"
cp "$work/key.pub" "$r/boot/authorized_keys" # or SSH stays off
for name in kmod board identity eth data config state; do
	printf '#!/bin/sh\necho "%s $*" >> /order\n' "$name" > "$r/usr/lib/gluur/$name"
done
for d in null zero random urandom; do : > "$r/dev/$d"; done
# A container cannot set the clock or change to another user.
for name in gluur-clock gluur-time; do
	printf '#!/sbin/openrc-run\ndepend() { %s; }\nstart() { return 0; }\n' \
		"$([ $name = gluur-clock ] && echo provide clock || echo need net)" > "$r/etc/init.d/$name"
done
sed -i '/^command_user\|^start_stop_daemon_args\|^capabilities/d' "$r/etc/init.d/syslog" "$r/etc/init.d/klogd"
sed -i 's/^avahi:x:86:86:/avahi:x:0:0:/; s/^avahi:x:86:/avahi:x:0:/' "$r/etc/passwd" "$r/etc/group"
sed -i 's/chown 0:42/chown 0:0/' "$r/usr/lib/gluur/system-apply" # there is only one group
sed -i 's/avahi -f/avahi --no-drop-root --no-chroot -f/' "$r/usr/lib/gluur/mdns"

# A module that does not load, an unknown chip number, a board that is not
# recognised: network, SSH and the server still have to start.
for name in kmod identity board data config; do
	[ -z "${BROKEN:-}" ] || echo "exit 1" >> "$r/usr/lib/gluur/$name"
done

cat > "$r/init.sh" <<-'EOF'
	openrc sysinit; openrc boot; openrc default
	sleep 2
	echo "== status"; rc-status -a
	pkill -f 'bootlog wait'; sleep 1 # it ends by itself after three minutes
	echo "== crashed"; rc-status --crashed
	echo "== log"; logread | grep "hello from"
	logread | grep avahi
	/usr/sbin/avahi-daemon -c && echo "avahi runs, name: $(cat /run/gluur-name 2>&1)"
	echo "== ps"; ps -o pid,args
	echo "== resolv"; mkdir -p /run/gluur-net; echo "nameserver 192.0.2.1" > /etc/resolv.conf; ls -l /etc/resolv.conf; cat /run/gluur-net/resolv.conf
	echo "restart" >> /order
	rc-service gluur restart
	echo "restart status $?"
	sleep 1
	rc-service gluur stop
	rc-service gluur start
	sleep 1
	echo "shutdown" >> /order
	openrc shutdown
	sleep 1
EOF
# shellcheck disable=SC2016
unshare -Urnmupf --kill-child sh -c '
	root=$1
	mount --bind "$root" "$root"
	mount -t proc proc "$root/proc"
	mount -t tmpfs tmpfs "$root/sys"
	mkdir -p "$root/sys/kernel/config" "$root/sys/kernel/debug" "$root/sys/class/net"
	mount -t tmpfs configfs "$root/sys/kernel/config"
	mount -t tmpfs debugfs "$root/sys/kernel/debug"
	for d in null zero random urandom; do mount --bind /dev/$d "$root/dev/$d"; done
	exec chroot "$root" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin sh /init.sh' _ "$r" \
	< /dev/null > "$work/log" 2>&1 || :

cp "$r/order" "$work/order" 2> /dev/null || fail "nothing ran"
[ -z "${VERBOSE:-}" ] || cat "$work/log" "$work/order"
cat > "$work/want" <<-'EOF'
	state start
	kmod start
	config start
	identity 
	board start
	data start
	start gluur
EOF
sed '/^restart$/,$d' "$work/order" | grep -v '^kmod wifi' > "$work/first"
diff "$work/want" "$work/first" || fail "order of the start"
grep -q '[/]usr/lib/gluur/net-guard run' "$work/log" || fail "nobody watches the network"
sed '1,/^restart$/d; /^shutdown$/,$d' "$work/order" | cut -d ' ' -f 1,2 | tr '\n' ',' > "$work/second"
once="stop gluur,start gluur,"
[ "$(cat "$work/second")" = "$once$once" ] || fail "restart: $(cat "$work/second")"
sed '1,/^shutdown$/d' "$work/order" | grep -E '^(stop gluur|data)' | cut -d ' ' -f 1,2 | tr '\n' ',' | grep -q '^stop gluur,data stop,$' || fail "/data goes before the server"
sed '1,/^shutdown$/d' "$work/order" | grep -q '^stop gluur signal=15' || fail "server not stopped by SIGTERM at shutdown"
grep -q 'hello from gluur' "$work/log" || fail "the server's output is not in the log"
grep -q '^avahi runs, name: .*No such file' "$work/log" || fail "no avahi, or a name without a network: $(grep '^avahi runs' "$work/log")"
! sed -n '/^== status/,/^== crashed/p' "$work/log" | sed -n '/boot$/,$p' | grep stopped || fail "services did not start"
crashed=$(sed -n '/^== crashed/,/^== log/p' "$work/log" | grep -v '^==\|^ *klogd *$' | grep . || :) # no kernel messages in here
[ -z "$crashed" ] || fail "OpenRC calls these crashed: $crashed"
grep -q '^restart status 0' "$work/log" || fail "restart fails"
grep -q 'resolv.conf -> /run/gluur-net/resolv.conf' "$work/log" && grep -qx 'nameserver 192.0.2.1' "$work/log" || fail "resolv.conf"
grep -q '^######## end of the start' "$r/var/lib/gluur/log/start-0001.txt" && grep -q '^ gluur .*started' "$r/var/lib/gluur/log/start-0001.txt" ||
	fail "start log: $(cat "$r"/var/lib/gluur/log/*)"
[ -s "$r/var/lib/gluur/ssh/ssh_host_ed25519_key" ] && grep -q '[/]usr/sbin/sshd' "$work/log" || fail "no sshd"
echo "ok: OpenRC starts the services in order, restarts the server, and stops it first and with SIGTERM${BROKEN:+, also when the hardware scripts fail}"
[ -n "${BROKEN:-}" ] || BROKEN=1 "$0"
