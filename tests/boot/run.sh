#!/bin/sh
# Starts the root file system's OpenRC in containers of its own, as init would:
# sysinit, boot, default, and then shutdown. The scripts that touch hardware are
# replaced by ones that note their name; fs, ssh, the server's service and the
# files under the old names are the real ones. ROOT as in tests/services/run.sh;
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
mkdir -p "$r/kvmapp/server/web" "$r/kvmapp/kvm_system"
cp "$work/standin" "$r/kvmapp/server/NanoKVM-Server"
cp "$work/standin" "$r/kvmapp/kvm_system/kvm_system"
echo x > "$r/usr/share/fw_vcodec/coda980.bin"
ssh-keygen -q -t ed25519 -N '' -f "$work/key"
cp "$work/key.pub" "$r/boot/authorized_keys" # or SSH stays off
for name in kmod board identity usb-gadget usbnet eth wifi data config; do
	printf '#!/bin/sh\necho "%s $*" >> /order\n' "$name" > "$r/usr/lib/gluur/$name"
done
for d in null zero random urandom; do : > "$r/dev/$d"; done
# A container cannot set the clock or change to another user.
for name in swclock ntpd; do
	printf '#!/sbin/openrc-run\ndepend() { %s; }\nstart() { return 0; }\n' \
		"$([ $name = swclock ] && echo provide clock || echo need net)" > "$r/etc/init.d/$name"
done
sed -i '/^command_user\|^start_stop_daemon_args\|^capabilities/d' "$r/etc/init.d/syslog" "$r/etc/init.d/klogd"
sed -i 's/^avahi:x:86:86:/avahi:x:0:0:/; s/^avahi:x:86:/avahi:x:0:/' "$r/etc/passwd" "$r/etc/group"
sed -i 's/^mountpoint -q \/boot/true/' "$r/usr/lib/gluur/bootlog"
sed -i 's/avahi -f/avahi --no-drop-root --no-chroot -f/' "$r/usr/lib/gluur/mdns"

# A module that does not load, an unknown chip number, a board that is not
# recognised: network, SSH and the server still have to start.
for name in kmod identity usb-gadget board data config; do
	[ -z "${BROKEN:-}" ] || echo "exit 1" >> "$r/usr/lib/gluur/$name"
done

cat > "$r/init.sh" <<-'EOF'
	openrc sysinit; openrc boot; openrc default
	sleep 2
	echo "== status"; rc-status -a
	echo "== crashed"; rc-status --crashed
	echo "== log"; logread | grep "hello from"
	logread | grep avahi
	/usr/sbin/avahi-daemon -c && echo "avahi runs as $(cat /run/gluur-mdns-name)"
	echo "== ps"; ps -o pid,args
	echo "== resolv"; echo "nameserver 192.0.2.1" > /etc/resolv.conf; ls -l /etc/resolv.conf; cat /tmp/resolv.conf
	echo "restart" >> /order
	# As the server does it: a child of the server's own shell command.
	sh -c '/etc/init.d/S95nanokvm restart'
	echo "restart status $?"
	sleep 1
	/kvmapp/system/init.d/S95nanokvm stop
	/kvmapp/system/init.d/S95nanokvm start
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
	kmod start
	config start
	identity 
	usb-gadget normal start
	usbnet start
	board start
	eth start
	data start
	start kvm_system cwd=/ hw= qp=
	start NanoKVM-Server cwd=/kvmapp/server hw=1 qp=20
EOF
sed '/^restart$/,$d' "$work/order" | grep -v '^kmod wifi' > "$work/first"
grep -v kvm_system "$work/want" > "$work/a"
grep -v kvm_system "$work/first" | diff "$work/a" - || fail "order of the start"
grep -q '^start kvm_system' "$work/first" || fail "kvm_system did not start"
sed '1,/^restart$/d; /^shutdown$/,$d' "$work/order" | cut -d ' ' -f 1,2 | tr '\n' ',' > "$work/second"
once="stop NanoKVM-Server,stop kvm_system,start kvm_system,start NanoKVM-Server,"
twice="stop NanoKVM-Server,stop kvm_system,start NanoKVM-Server,start kvm_system,"
rest=$(sed "s/$twice/$once/g" "$work/second")
[ "$rest" = "$once$once" ] || fail "restart: $rest"
sed '1,/^shutdown$/d' "$work/order" | grep -E '^(stop NanoKVM|data)' | cut -d ' ' -f 1,2 | tr '\n' ',' | grep -q '^stop NanoKVM-Server,data stop,$' || fail "/data goes before the server"
sed '1,/^shutdown$/d' "$work/order" | grep -q '^stop NanoKVM-Server signal=2' || fail "server not stopped by SIGINT at shutdown"
grep -q 'hello from NanoKVM-Server' "$work/log" || fail "the server's output is not in the log"
grep -q '^avahi runs as gluur$' "$work/log" || fail "no avahi"
! sed -n '/^== status/,/^== crashed/p' "$work/log" | sed -n '/boot$/,$p' | grep stopped || fail "services did not start"
grep -q '^restart status 0' "$work/log" || fail "restart fails"
grep -q 'resolv.conf -> ../tmp/resolv.conf' "$work/log" && grep -qx 'nameserver 192.0.2.1' "$work/log" || fail "resolv.conf"
grep -q '^######## end of the start' "$r/boot/log/start-0001.txt" && grep -q '^ gluur .*started' "$r/boot/log/start-0001.txt" ||
	fail "start log: $(cat "$r"/boot/log/*)"
[ -s "$r/etc/ssh/ssh_host_ed25519_key" ] && grep -q '[/]usr/sbin/sshd' "$work/log" || fail "no sshd"
echo "ok: OpenRC starts the services in order, restarts and stops the server first and with SIGINT${BROKEN:+, also when the hardware scripts fail}"
[ -n "${BROKEN:-}" ] || BROKEN=1 "$0"
