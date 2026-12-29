#!/bin/sh
# SPDX-License-Identifier: BSD-3-Clause
# gluur-card on a plain file, and gluur-firewall in a network of its own. CC is
# a compiler for this machine that can link statically.
# shellcheck disable=SC2015 # "a && b || fail": fail does not return
set -eu
PATH=$PATH:/usr/sbin:/sbin
top=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/tools-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
for name in card firewall; do ${CC:-cc} -O2 -Wall -Wextra -Werror -static -o "$work/$name" "$top/tools/$name.c"; done
export GLUUR_CARD="$work/disk"
card() { "$work/card" "$@"; }
is() { [ "$2" = "$3" ] || fail "$1: $2, not $3"; }

# --- the mark
first=98304 second=99328
copy() { dd if="$GLUUR_CARD" bs=512 skip="$1" count=1 2> /dev/null; }
place() { dd of="$GLUUR_CARD" bs=512 seek="$1" conv=notrunc 2> /dev/null; }
truncate -s 640M "$GLUUR_CARD"
is "no mark" "$(card mark || :)" "0 - -"
card mark a no
is "the first one" "$(card mark) $(copy $second | tr -d '\0')" "1 a no "
# As mark.py of gluur/gluur writes it
is "format" "$(copy $first | od -An -v -tx1 | tr -d ' \n' | sed 's/0*$//')" 1dc61267676c7575725f6d61726b3d3100676c7575725f6e3d30783100676c7575725f6b6565703d6100676c7575725f6f6e63653d6e6f
card mark a yes
is "the other place" "$(card mark), $(copy $first | tr '\0' ' ' | cut -c 18-28)" "2 a yes, gluur_n=0x1"
card mark b no
is "the older place" "$(card mark), $(copy $first | tr '\0' ' ' | cut -c 18-28)" "3 b no, gluur_n=0x3"
copy $first > "$work/good"
for at in 0 3 4 20 40 511; do
	printf '\377' | dd of="$GLUUR_CARD" bs=1 seek=$((first * 512 + at)) conv=notrunc 2> /dev/null
	is "damaged at $at" "$(card mark)" "2 a yes"
	place $first < "$work/good"
done
head -c 512 /dev/zero | place $first
card mark b yes
is "in the damaged place" "$(card mark) $(copy $second | tr '\0' ' ' | cut -c 18-28)" "3 b yes gluur_n=0x2"
python3 -I - "$GLUUR_CARD" <<'E'
import struct, sys, zlib
with open(sys.argv[1], "r+b") as f:
    for sector, n in (0x18000, 0xfffeffff), (0x18400, 0xffff0000):
        data = (b"gluur_mark=1\0gluur_n=%#x\0gluur_keep=a\0gluur_once=no" % n).ljust(508, b"\0")
        f.seek(sector * 512)
        f.write(struct.pack("<I", zlib.crc32(data)) + data)
E
card mark b yes
is "the numbers begin again" "$(card mark) $(copy $first | tr '\0' ' ' | cut -c 18-28) $(copy $second | tr '\0' ' ' | cut -c 18-28)" "2 b yes gluur_n=0x1 gluur_n=0x2"
card mark b yes
! card mark c no 2> /dev/null && ! card mark a 2> /dev/null && ! card mark a maybe 2> /dev/null || fail "a wrong mark"
is "nothing else was written" "$(card mark)" "3 b yes"

# --- the USB drive: its time, and the wish for it
text() { copy "$1" | tail -c +5 | tr '\0' ' ' | sed 's/ *$//'; }
rm "$GLUUR_CARD" && truncate -s 640M "$GLUUR_CARD"
! card idle && ! card idle 5 && ! card drive 2> /dev/null || fail "without a mark"
card mark a no
is "no time yet" "$(card idle)" ""
card idle 15
is "a time" "$(card mark) $(card idle)" "2 a no 15"
is "as mark.py writes it" "$(text $second)" "gluur_mark=1 gluur_n=0x2 gluur_keep=a gluur_once=no gluur_page_idle=15"
before=$({ copy $first; copy $second; } | sha256sum)
card idle 15
is "the same again" "$({ copy $first; copy $second; } | sha256sum)" "$before"
for wrong in 2 05 " 5" x -1 ""; do
	! card idle "$wrong" 2> /dev/null || fail "idle: $wrong"
done
card mark b yes
is "an update keeps it" "$(card mark) $(card idle)" "3 b yes 15"
! card drive || fail "the drive instead of a trial"
card mark b no
card drive
is "the wish" "$(card mark) $(card idle)" "5 b usb 15"
card idle 0
is "a time keeps the wish" "$(card mark) $(card idle)" "6 b usb 0"
card mark a no
is "going back keeps it" "$(card mark) $(card idle)" "7 a no 0"
python3 -I - "$GLUUR_CARD" <<'E'
import struct, sys, zlib
with open(sys.argv[1], "r+b") as f:
    for sector, n in (0x18000, 0xfffeffff), (0x18400, 0xffff0000):
        data = (b"gluur_mark=1\0gluur_n=%#x\0gluur_keep=a\0gluur_once=no\0gluur_tried=yes\0gluur_page_idle=60" % n).ljust(508, b"\0")
        f.seek(sector * 512)
        f.write(struct.pack("<I", zlib.crc32(data)) + data)
E
card idle 5
is "the numbers begin again" "$(card mark) $(card idle)" "2 a no 5"
is "with the note of the boot loader" "$(text $second)" "gluur_mark=1 gluur_n=0x2 gluur_keep=a gluur_once=no gluur_page_idle=5 gluur_tried=yes"
card seen a
is "seen keeps the time" "$(card mark) $(card idle)" "3 a no 5"
card drive
card idle default
is "no time any more" "$(card mark) $(card idle)" "5 a usb "
card idle default
is "no time twice" "$(card mark) $(card idle)" "5 a usb "
echo "ok: gluur-card: the time of the USB drive stays with every write, and the wish for the drive"
rm "$GLUUR_CARD" && truncate -s 640M "$GLUUR_CARD"
card mark a no

# --- an update that did not stay
tried() { # number, kept, once, more: to both copies, the second with a smaller number
	python3 -I - "$GLUUR_CARD" "$@" <<'E'
import struct, sys, zlib
disk, n, kept, once, more = sys.argv[1:]
with open(disk, "r+b") as f:
    for sector, n, once, more in (0x18000, int(n), once, more), (0x18400, int(n) - 1, "yes", ""):
        data = ("gluur_mark=1\0gluur_n=%#x\0gluur_keep=%s\0gluur_once=%s\0%s" % (n, kept, once, more)).encode().ljust(508, b"\0")
        f.seek(sector * 512)
        f.write(struct.pack("<I", zlib.crc32(data)) + data)
E
}
both() { { copy $first; copy $second; } | sha256sum; }
for kept in a b; do
	tried 8 $kept no gluur_tried=yes
	before=$(copy $first | sha256sum)
	card seen $kept
	is "tried, $kept" "$(card mark)" "9 $kept no"
	is "the copy that counted" "$(copy $first | sha256sum)" "$before"
	! copy $second | grep -q tried || fail "the note is still there"
	# A power cut while it was written: any part of the new copy
	head -c 100 /dev/zero | dd of="$GLUUR_CARD" bs=1 seek=$((second * 512 + 20)) conv=notrunc 2> /dev/null
	is "a cut" "$(card mark)" "8 $kept no"
	card seen $kept
	is "after a cut" "$(card mark)" "9 $kept no"
	before=$(both)
	card seen $kept
	is "only once" "$(both)" "$before"
done
for case in "a no gluur_tried=no a" "a no x=yes a" "a no gluur_tried=yes b" "a yes gluur_tried=yes a" "a usb gluur_tried=yes a"; do
	# shellcheck disable=SC2086
	set -- $case
	tried 8 "$1" "$2" "$3"
	before=$(both)
	card seen "$4"
	is "nothing to do: $case" "$(both)" "$before"
done
! card seen 2> /dev/null && ! card seen c 2> /dev/null || fail "seen: a wrong name"
echo "ok: gluur-card seen: the note goes once, and the kept system is the same whatever a power cut leaves"

# --- partitions. The image has the tables of 5, 6 and 7.
cat > "$work/start.py" <<'P'
import struct, sys
extended, tables = 624640, [(5, 626688, 32768), (6, 659456, 32768), (7, 692224, 524288)]
def entry(kind, start, count): return struct.pack("<B3sB3sII", 0, b"\xfe\xff\xff", kind, b"\xfe\xff\xff", start, count)
with open(sys.argv[1], "r+b") as f:
    f.seek(446); f.write(bytes(48) + entry(5, extended, 2689024) + b"\x55\xaa")
    for i, (n, start, count) in enumerate(tables):
        at = extended + i * 8
        link = entry(5, at + 8 - extended, tables[i + 1][1] + tables[i + 1][2] - at - 8) if i < 2 else bytes(16)
        f.seek(at * 512); f.write(bytes(446) + entry(0x83, start - at, count) + link + bytes(32) + b"\x55\xaa")
P
truncate -s 4G "$GLUUR_CARD"
! card link 8 1216512 2097152 2> /dev/null || fail "a partition without the ones before"
python3 -I "$work/start.py" "$GLUUR_CARD"
! card link 9 3313664 5074944 2> /dev/null || fail "9 without 8"
card link 8 1216512 2097152
card link 9 3313664 5074944
! card link 8 1216512 2097152 2> /dev/null || fail "the same partition twice"
# What another program reads: the number, start and size of each
sfdisk -d "$GLUUR_CARD" 2> "$work/log" | sed -n 's/.*disk\([0-9]*\) : start= *\([0-9]*\), size= *\([0-9]*\), type=.*/\1 \2 \3/p' | tail -5 > "$work/found" || :
printf '%s\n' "5 626688 32768" "6 659456 32768" "7 692224 524288" "8 1216512 2097152" "9 3313664 5074944" > "$work/want"
diff "$work/want" "$work/found" || fail "partitions: $(cat "$work/log")"
echo "ok: gluur-card: the mark in two places, and partitions 8 and 9"

# --- the firewall. This user is 8107 in the first network and another one in the second.
cat > "$work/net.py" <<'P'
import socket, subprocess, sys
subprocess.run(["ip", "link", "set", "lo", "up"], check=True)
for _ in range(2):  # the second time it replaces the first
    subprocess.run([sys.argv[1], "8107"], check=True)
limited, wrong = sys.argv[2] == "yes", []
def works(kind, port, host):
    s = socket.socket(socket.AF_INET6 if ":" in host else socket.AF_INET, kind)
    s.settimeout(1)
    try:
        s.connect((host, port))
        s.send(b"x")
    except PermissionError:
        return False
    except socket.timeout:
        return False
    except ConnectionRefusedError:
        pass  # it got there
    return True
for host in "127.0.0.1", "::1":
    for kind, name in (socket.SOCK_DGRAM, "udp"), (socket.SOCK_STREAM, "tcp"):
        for port in 53, 80, 443, 5000:
            want = not limited or (name, port) in (("udp", 53), ("tcp", 443))
            if works(kind, port, host) != want:
                wrong.append((host, name, port, want))
sys.exit("FAIL: %s" % wrong if wrong else 0)
P
unshare -U --map-user=8107 -n --keep-caps true 2> /dev/null || { echo "skipped: gluur-firewall, this machine has no user namespaces"; exit 0; }
unshare -U --map-user=8107 -n --keep-caps python3 -I "$work/net.py" "$work/firewall" yes || fail "user 8107"
unshare -U --map-user=8101 -n --keep-caps python3 -I "$work/net.py" "$work/firewall" no || fail "another user"
echo "ok: gluur-firewall: user 8107 reaches only UDP 53 and TCP 443, others everything"
