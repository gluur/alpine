# Gluur on Alpine Linux

The system around the server on a [Gluur](https://gluur.github.io) device. Gluur is open source
software to see and control a computer from a browser. This page is for developers. To use a device,
follow the [documentation](https://gluur.github.io/docs/).

> [!WARNING]
> This is a test version.

This is an Alpine Linux 3.25 userland (OpenRC, musl) for the NanoKVM Cube, Lite and PCIe, which have the
chip SG2002 of Sophgo. It takes the place of the vendor's Buildroot
userland and needs our Linux 7.3: older kernels, such as 5.10, do not show the
GPIO lines under the names that `board` looks for.

It also builds for 32-bit ARM, for the JetKVM and the Luckfox PicoKVM (Rockchip
RV1106), see [Boards with the RV1106](#boards-with-the-rv1106).

- `tools/devmem.c`: register access, which Alpine's BusyBox does not have
- `tools/card.c`: the mark for the boot loader, new partitions, the guard and the watchdog
- `tools/firewall.c`: limits where one user connects to
- `rootfs/`: OpenRC services, their scripts and settings
- `build.sh`, `build-rootfs.sh`: these programs, then the root file system
- [HARDWARE.md](HARDWARE.md): every register, GPIO and bus address touched

## Build

On x86-64 Linux, without root rights:

    CC="zig cc -target riscv64-linux-musl -mcpu=baseline_rv64" ./build.sh
    APK=/path/to/apk.static ./build-rootfs.sh out/rootfs.tar.gz

For the RV1106:

    ARCH=armv7 CC="zig cc -target arm-linux-musleabihf -mcpu=cortex_a7" ./build.sh
    ARCH=armv7 APK=/path/to/apk.static ./build-rootfs.sh out/rootfs-armv7.tar.gz

These files are not in the archive. `gluur/gluur` adds them.
`--vendor VENDOR` does it here, for all but the server; the head of
`build-rootfs.sh` says how:

| Files | Place |
|---|---|
| modules of the running kernel, with our `nk_srtp.ko` | `/lib/modules/RELEASE/` |
| modules of the stock kernel | `/mnt/system/ko/` |
| **all** of the encoder's firmware, `coda980.bin` and `monet.bin` | `/usr/share/fw_vcodec/` |
| Wi-Fi firmware | `/lib/firmware/` |
| the server | `/usr/bin/gluur` |

`packages.lock`, or `packages.armv7.lock`, pins each package. Alpine removes old builds, so when a version
is gone, run with `UPDATE_LOCK=1` and commit the new file.

## Login

The archive holds no password, key or Wi-Fi network. Root is locked, also on the
serial port. Normal use needs no file on the card: the owner opens the web page.

SSH is off in a new device. The owner switches it on in the web page or on the
configuration partition. Only root can log in, in one of these ways:

- **With the password of the first administrator.** The server keeps the two the
  same. If that user is removed, disabled or not an administrator, root
  has no password. SSH does not ask for the login code.
- **With a key** from `authorized_keys` on the configuration partition or on the
  first partition (`/boot`).

With neither of them SSH stays off, and the log says why. Two files in
`/var/lib/gluur/state/system` say what is wanted. The server and the import from
the configuration partition write them:

| File | Contents |
|---|---|
| `ssh` | `on` or `off`. Without this file SSH is on if there is a key, in `/boot/authorized_keys` or in the `authorized_keys` next to it. With `off` it stays off, also if there are keys |
| `root-password` | One line: a SHA-512-crypt hash with 100000 to 999999 rounds and 16 characters of salt, or `!` for no password. Owner root, mode 0600 |

Anything else in `root-password`, a link, another mode or no file means: no
password. The hash is checked here again, whoever wrote it.

`/usr/lib/gluur/system-changed` applies these files, `authorized_keys`, `time`, `time-dhcp` and `clock`, see [Clock](#clock), and the two of [the USB drive](#the-usb-drive), and returns 0 if that worked.
The server runs it after a change, and once when it starts. It hands the work to
`system-apply serve`, which `gluur-ssh` and init start, because programs that the
server starts become children of the server, and `sshd` must outlive it.
`system-apply start` does the same at each start of the system, before SSH.

- `/etc/shadow` is a link to `/run/gluur-shadow`. `system-apply` makes it from
  `/usr/share/gluur/shadow`, in which all accounts are locked. If that fails, no
  password works and the start goes on.
- When the password changes or goes, and when SSH is switched off, open SSH
  sessions end. A new or removed key does not end them.
- `system-apply` makes the list of keys that `sshd` reads, in
  `/run/gluur-system/authorized_keys`, at each start and after each change: the
  keys of the page, `/var/lib/gluur/state/system/authorized_keys`, and those in
  `/boot/authorized_keys`. The one of the page must belong to root with mode 0600
  and have no options before a key. If a line in one of the two files is wrong,
  none of its keys works. So a key that somebody adds in any other place does not
  work. After a change of `/boot/authorized_keys` by hand, run
  `/usr/lib/gluur/system-changed`.
- `sshd` allows 3 tries for each connection, 5 connections without a login
  before it starts to refuse some, and 10 at most. An address with wrong
  passwords has to wait, longer each time. The rules are in
  `/usr/lib/gluur/login.sh`. `/boot/sshd_config` takes the place of
  `/etc/ssh/sshd_config`, but not of these rules, except for its `Match` blocks.
- The host keys are made when SSH starts for the first time, in
  `/var/lib/gluur/ssh`: Ed25519, and ECDSA with P-384. An ECDSA key with another
  curve is replaced once. OpenSSH shows and keeps the Ed25519 key, so it does not
  notice that. A program that knows only the older ECDSA key asks, or refuses, until
  the entry of the device is taken out of its list.
- `/boot/start_ssh_once` starts SSH for one start of the device, or until somebody
  switches it on or off.

### Serial port

UART1 of the boards, `/dev/ttyS1` with 115200 baud, asks for a login. init starts `/usr/lib/gluur/console`, and that starts `getty`.

- Only root can log in, with the password of the first administrator. As long as root has no password, nobody gets in. A key does not help here.
- It does not depend on the switch for SSH. When the password changes or goes, an open login ends; when SSH is switched off, it stays.
- After a wrong password `login` waits 3 seconds, and after the third one it starts again. There is no longer wait and no lock: whoever has the
  wires has the device, and can take the card out as well.
- The port must be free for this. If it is not there, `console` waits and does nothing.

Which port Linux writes its own messages to is not decided here, but by the boot files of the card. The login is on UART1 in both cases.

`gluur_system` in `/etc/conf.d/gluur` is the folder of these files. If it is
empty, the server gets neither `--system-settings` nor `--system-changed`.
`gluur_system_keys` is the file with the keys in the image, `/boot/authorized_keys`;
it may be missing. The server gets it with `--system-keys`, so that the page says
whether SSH is on while nobody has chosen. It is left out if one of the two is
empty. A server that does not know an option needs an empty setting.

## Clock

The boards have no clock with a battery, so the clock goes on from the last time that is known. BusyBox's `ntpd` then sets the right one, however
far away it is.

- `gluur-clock` starts it with the later of two times: the one stored last, and the date of the installed version in `/usr/share/gluur/date`. So
  after a power cut and without a network it is at most an hour behind, plus the time without power.
- The time is stored when a time server has set or confirmed the clock, once an hour (`gluur_clock_every`), and at the end. It is the date
  of the file `/var/lib/gluur/misc/shutdowntime`; what is in the file does not matter.
- While a time server confirms the clock, its time is stored as it is, also if it is earlier than the one before. Otherwise only a later one is.
- If it cannot be stored, the log says so once.

The server writes `/var/lib/gluur/state/system/time` (owner root, mode 0600) and runs
`system-changed`:

    ntp on
    server time.example.org
    server 192.0.2.1:123

- The first line is `ntp on` or `ntp off`. Up to four lines `server NAME` can follow:
  a name, an IPv4 or an IPv6 address. A name and an IPv4 address can have a port.
- Without the file, or without a `server` line, it is `pool.ntp.org`. The same goes for a
  file that is not exactly like this, and then the log says so.
- `ntpd` starts again only if something changed.
- The time servers that the router gives (DHCP option 42) are used too, unless the file
  `time-dhcp` in the same folder says `off`. Without that file they are used only if `time`
  names no server: who chose servers before there was `time-dhcp` keeps exactly those. It is a file of
  its own, so that an older version still reads `time`. They come after those in
  `time` and before `pool.ntp.org`, at most four in all. Only numbers of IPv4 addresses
  are taken, from `/run/gluur-net/ntp`, which `udhcpc.script` writes, or the server when it
  manages the network. A change there counts within a few seconds.
- `NTPD_OPTS` in `/var/lib/gluur/gluur.conf`, such as `NTPD_OPTS="-p 192.0.2.1"`, goes
  before the servers in the file. `ntp off` goes before both.

`/run/gluur-time` says how it is, for the page. Every user can read it, and it is always
replaced as a whole:

| Line | |
|---|---|
| `state` | `synced`: a server agrees with the clock to a second. `waiting`: no such answer yet, or no server answers any more. `off` |
| `checked` | when the last such answer came, in seconds since 1970 |
| `offset` | the difference at that time, in seconds |
| `server` | the address that answered, or `browser` |

Lines are left out when there is nothing to say. `ntpd` runs as the user `ntp`, which may
only set the clock. An `ntpd` that does not start is in the log, but `system-changed` does
not fail: after an error the server would take root's password away.

The server can also give the time of the browser: a number of seconds since 1970 in
`/var/lib/gluur/state/system/clock`. The file is deleted, and the clock is set only if no
time server has set it since the start, and the number is later than the date of this
version and before 2100. `ntp off` does not matter here.

## The USB drive

With our boot loader the whole card can be a USB drive for the computer on the cable, see the
[page of the image](https://github.com/gluur/gluur/blob/main/images/nanokvm/README.md#the-sd-card-as-a-usb-drive).
The page asks for it with two files in `/var/lib/gluur/state/system`:

| File | Contents |
|---|---|
| `usb-drive-minutes` | `0`, `1`, `5`, `15` or `60`: after so long without use the drive closes, `0` for never. It goes into the mark on the card, as `gluur_page_idle` |
| `usb-drive-now` | `open`: the boot loader is asked for the drive, and the device restarts. Not while an update is written, waits for the next start, or is on trial. A file left over at a start does nothing |

`/run/gluur-usb-drive` says `minutes N`. It is there only if the boot loader and the card can
open the drive. Opening it erases nothing, but the computer can read and change everything
on the card, and so take over the device.

## Services

| Runlevel | Service | Script | Replaces |
|---|---|---|---|
| sysinit | `gluur-state` | `state` | |
| boot | `gluur-seed` | `seed later`; `state` runs `seed load` | |
| boot | `gluur-firewall` | `/sbin/gluur-firewall` | |
| boot | `gluur-fs` | `fs` | S01fs, parts of S02config |
| boot | `gluur-bootlog-early` | `bootlog early`, `bootlog wait` | |
| boot | `gluur-kmod` | `kmod start` | S00kmod |
| boot | `gluur-config` | `config start` | |
| boot | `gluur-identity` | `identity` | S10uuid |
| boot | `gluur-board` | `board` | S15kvmhwd |
| default | `gluur-eth` | `net-guard`, `eth`, `udhcpc.script` | S30eth |
| default | `gluur-ssh` | `ssh` | S50sshd |
| default | `gluur-data` | `data` | S01fs |
| default | `gluur` | `server-prepare`, `server-run` | S95nanokvm |
| default | `gluur-wifi` | `kmod wifi` | S25wifimod |
| default | `gluur-mdns` | `mdns` | S50avahi-daemon |
| default | `gluur-bootlog` | `bootlog late` | |
| default | `gluur-time` | `time` | S49ntp |
| boot | `gluur-clock` | `time begin`, `time keep` | |

The scripts are in `/usr/lib/gluur`. The server's settings are in
`/etc/conf.d/gluur`; its log is in RAM, read it with `logread`.

A hardware script that fails gives a warning only: network and SSH start
whatever happens to the modules or the board detection.

## What changes, and what does not

The system is a read-only squashfs file system. An update of the whole system
writes a second one beside it, and the boot loader chooses, see
[`gluur/gluur`](https://github.com/gluur/gluur). So nothing that somebody installs or edits in the system could stay.
There is no layer over `/` or `/etc` that hides this: each file that changes has
its place.

| What | Where |
|---|---|
| settings, users, certificate, own network | `/var/lib/gluur/state`, from the server |
| installed servers | `/var/lib/gluur/versions` |
| SSH host keys | `/var/lib/gluur/ssh` |
| keys for SSH, from the page | `/var/lib/gluur/state/system/authorized_keys`; `sshd` reads the list in `/run/gluur-system` |
| SSH on or off, the hash of root's password | `/var/lib/gluur/state/system`; `/etc/shadow` is a link to `/run/gluur-shadow` |
| time servers | `/var/lib/gluur/state/system/time` |
| the time after which the USB drive closes | `/var/lib/gluur/state/system/usb-drive-minutes`, and the mark on the card |
| the time for the next start | the date of `/var/lib/gluur/misc/shutdowntime` |
| hostname | `/var/lib/gluur/hostname`; `/etc/hosts` is a link to `/run/gluur-hosts` |
| MAC address of `eth0` | `/var/lib/gluur/mac`, for a start in which the number of the chip cannot be read |
| name in the network | `/var/lib/gluur/mdns-name` |
| type of the board, version of the HDMI chip | `/var/lib/gluur/board`, with the link `/etc/kvm` |
| start logs | `/var/lib/gluur/log` |
| time of the last shutdown, random numbers for the next start | `/var/lib/gluur/misc`, `/var/lib/gluur/seedrng` |
| own values for `/etc/conf.d/gluur` | `/var/lib/gluur/gluur.conf`, if you make it |
| images for the virtual drive | `/data` |
| `/run`, `/tmp`, `/var/tmp`, `/var/log` | in RAM |

`/var/lib/gluur` is partition 8 (ext4, 1 GB, `GLUUR-STATE`). The script `state`
makes it at the first start and mounts it before everything else. Both systems
use it, so **a new version must leave the files there so that the version before
can still read them.** A damaged one is repaired. If that does not work, the
device starts all the same, with an empty folder in RAM: network and SSH with the
keys on `/boot` work, but **the page closes the setup, so that no stranger
becomes administrator.** A new image makes the partition anew.

Only root may look into `/var/lib/gluur/state`; each part of the server gets its own folder in it.

`/boot` is mounted read-only. Only `start_ssh_once` is removed there, and what a [factory reset](#factory-reset) erases.

**Whoever has the card has the device.** The card is not encrypted. Another computer
can read the users, the hashes, the key of the certificate, the Wi-Fi password and
the SSH host keys on it, and change the system. Before you give a card or a device
away, erase the whole card: writing the image again leaves old data behind it.

## Factory reset

It erases all settings and users of the device. There are two ways to ask for it:

- in the web page, as an administrator with the password
- with an empty file `factory-reset` on the first partition of the card or on the volume `GLUUR`, where `gluur.toml` goes. Capitals do
  not matter, and `factory-reset.txt` works too, because Windows hides the end of a name. A device with an eMMC also takes it from a
  card with the name `GLUUR`.

> [!WARNING]
> After a reset **the first person who opens the page becomes the administrator**. To be sure that this is you, put a
> `gluur.toml` with `[admin]` next to the file: the reset comes first, then the import, and only then the network.

**If only the password is lost, do not reset the device.** `gluur.toml` with `[admin]` alone gives a new password and keeps everything else.

| Erased | Stays |
|---|---|
| Users, passwords, login codes, passkeys, tokens | Both systems, and which of them starts |
| SSH: the switch, all keys, the host keys, root's password | The boot loader and its settings |
| Network, Wi-Fi, name of the device, time servers, the stored time, the time after which the USB drive closes | Images and all other files in `/data`. Only the page can erase the images too |
| All certificates and their keys | The list of update keys that ended, `versions/retired` |
| Installed updates of the server: the one in the system runs again | What was found out about the board, and random numbers for the next start |
| Start logs, `gluur.conf`, and anything else in `/var/lib/gluur` | `no-hw-pins` and `no-wifi` on the first partition |
| On the first partition: `authorized_keys`, `sshd_config`, `start_ssh_once`, `hostname`, `hostname.prefix`, `eth.mac`, `ethmac`, `eth.nodhcp`, `resolv.conf`, `usb-drive` | |

A reset wins over a wish for the USB drive that waits: the drive does not open. But if both files, `usb-drive` and `factory-reset`, are on the
first partition when the device starts, the boot loader opens the drive first, and the reset comes at the start after that.

A key that was built into the image is gone too: otherwise its owner could still log in to the device of somebody else.

Files are deleted and not overwritten, so somebody with the right tools may still find old data. To give a device away, erase the whole card before you write a new image to it, or keep the card.
Whoever has the card in the hand, or the computer at the USB port while the card is open as a USB drive, can ask for a reset with the file.
They could already read all settings and make themselves administrator before.

How it works: `factory-reset` and `reset.sh`.

1. The server writes `erase` or `erase images` to `/var/lib/gluur/state/system/factory-reset` (owner root, mode 0600) and runs
   `system-changed`. The system notes its version beside it and restarts the device 2 seconds later. While an update is written, waits for
   its start or is on trial, it deletes the wish and returns an error, because another system might start next. A file on the card
   becomes the same wish at the start. It is removed first, and the partition is mounted again to look. If the file is still there, nothing is
   erased, because each start would do it again.
2. At the next start `state` runs `factory-reset start`, right after it mounted the partition and before anything reads a setting. **One step
   decides: the whole folder `state` gets the name `state.old`.** Before it everything is there, after it nothing of it is used any more.
   Just before that step the file `/var/lib/gluur/boot-not-erased` is made. Without it there is no reset.
3. The rest is erased, then `state.old`, and the wish in it last. If the power goes, the next start sees `state.old` and goes on.
4. `boot-not-erased` goes when the settings on the first partition are really gone. If they cannot be erased, for example because that
   partition is damaged, the device is as new all the same and the file stays. While it is there, **no setting on the first partition
   counts**, no key either, except `no-hw-pins` and `no-wifi`. Each start tries to erase them again. A new owner's own files in the list above go too then.

A wish counts only for the version that took it. Another one is deleted. `/run/gluur-factory-reset` has the line `possible` if the page can offer
the reset: not without the partition for settings, and not if `gluur.conf` puts the settings or versions in another folder. A second line `unfinished` is there as long as `boot-not-erased`. The start log and
the serial port have lines with `factory reset:`.

## Two systems, the guard and the watchdog

The boot loader says in `/proc/cmdline` which system runs (`gluur.system=a` or
`b`), and why: `gluur.start=kept`, `trial` or `other`.

`gluur-card guard` runs from the first moment, started by init and not as a
service. It is the only program that has the hardware watchdog, and it starts before
any module is loaded:

- A system on trial stays as soon as its server has started without a fault; nobody has to
  log in. The server then writes the mark that keeps this system, or makes
  `/run/gluur-system-stays` if it cannot store that. It gives up earlier than the guard.
- The guard is there for a server that does not run or hangs. On a trial it waits 15 minutes
  for one of the two. Without them it restarts the
  device, in order, and by force after three more minutes. The boot loader then starts the
  system before.
- In the system that is kept, it restarts the device once, in order, if the server runs but
  does not answer for 10 minutes. It makes a note of that, `/var/lib/gluur/server-hung`,
  and there is no second restart until the server has answered for half an hour. An answer is
  the beginning of a TLS connection to the address in `/run/gluur-server`. The time does
  not count while an update is installed or many programs are connected, and in any doubt
  the device goes on. `gluur-card answers ADDRESS PORT` asks once.
- It feeds the watchdog every 5 seconds, with 60 seconds of room. If the kernel
  or this program hangs, the device restarts by itself.

| What happens | What the guard does |
|---|---|
| Somebody stops or restarts the server, or it crashes and starts again | Nothing |
| No administrator yet, the card is full, or somebody works over SSH | Nothing: the server answers |
| The first start is slow | It feeds from the first seconds on, whatever the services do |
| The modules cannot be loaded | It feeds all the same |

Linux 7.3 starts the watchdog of the chip with its first instructions, and feeds it for 180
seconds until a program does. So a system without the guard restarts again and
again. With Linux 5.10 the watchdog starts with the module `soph_wdt`.

Two processes `gluur-card guard` are there from the start, and a third in a system that
is kept. The first has the watchdog. The second waits, and takes over within 5
seconds if the first one ends. The third asks the server, and may hang without harm.

A restart by `reboot` also comes to an end when a service hangs: init waits 90
seconds, then stops all programs. The guard feeds on until then. If it takes longer than
three minutes the guard restarts the device by force, and if that hangs the watchdog does.
The file systems keep a journal, so they are whole after that.

`gluur-card mark` prints the mark: a number, the kept system, and whether the
other one starts once.

When a system on trial did not stay, the boot loader notes that in the mark and shows it on the small display. Right before the server starts,
`gluur-card seen` writes the mark again without the note, with the same system. So the boot loader shows it once, until the server
draws. A power cut before that only means that it shows it again. As always, only the copy of the mark that does not count is written.

## Where the server may connect to

The role `look` of the server (user 8107) looks for updates, if the owner turned
that on. `gluur-firewall 8107` lets this user send only to UDP port 53 and TCP
port 443, with IPv4 and IPv6. All other users are not limited. It makes one
nftables table, `inet gluur`; the kernel needs `NF_TABLES_INET` for that, and no
package is needed.

## Login text

`/etc/motd` is shown after a login over SSH, `/etc/issue` before one on the serial port. Both are
plain ASCII. `/usr/lib/gluur/hello` makes a line such as `Gluur 0.1.0 for NanoKVM Cube and NanoKVM PCIe`, from
`/etc/gluur-system-version` and the manifest of the image. It is the first line of the system on the port of the start messages,
before OpenRC says its own, and it is above `/etc/issue` on the serial port. `/etc/profile.d/gluur-prompt.sh` makes the prompt: the name of the device in black on yellow, or plain in a terminal without colour.

## Finding the device

Two ways, without the display or SSH:

- **`gluur.local`**, through mDNS (`mdns`, avahi). If another device on the network has
  that name, avahi takes `gluur-2.local`, then `gluur-3.local`. The device stores its
  first name in `/var/lib/gluur/mdns-name`, so that two devices do not change places.
  Delete that file to begin again.
  `/run/gluur-name` has the complete name as long as it is announced, such as
  `gluur-2.local`; the server shows it on the display.
- **`gluur-1a2b`** in the router's list of devices. The four digits come from the chip's number.

A `hostname` that the owner chose takes the place of both, from the page or from `gluur.toml`. The server writes it to
`STATE/system/hostname` and runs `system-changed`; without the file, or with an empty one, the device has its own two names again. This needs no
restart and does not touch `eth0` or its MAC address:

| File | What it says then |
|---|---|
| `/run/gluur-hostname` | The name that the owner chose. Without one, or with one that is not valid, the file is not there |
| `/run/gluur-hostname-default` | `default NAME`: what is announced without a chosen name. It is `gluur`, or what `hostname` or `hostname.prefix` in the first partition give. The server offers the setting only if this file is there |
| `/run/gluur-name` | The complete name that is announced. It is gone for some seconds and comes with the new name, or with `NAME-2.local` if another device has that |

The router gets the new name when the device asks for an address the next time from the beginning, at the latest after a restart. A name can have letters,
digits and `-` inside, 63 at most.

mDNS does not go
through routers, and some guest networks and older phones do not have it. The IPv6
address is announced too, also if the server listens only on IPv4: programs that ask for both
addresses would wait 5 seconds for the missing answer. A connection to it is then refused at once.

## Start log

Each start writes `/var/lib/gluur/log/start-NNNN.txt`; the last ten
stay, of both systems. The first part (kernel messages) is written as soon as the partition is
mounted, the second (services, addresses, modules, partitions) at the end of the
start, or after 180 seconds if that end does not come. It has network addresses
and the MAC address in it, no settings, keys or passwords. A start that stops
before the system is mounted leaves nothing. Windows and macOS cannot read this
partition; with Linux: `debugfs -R 'cat /log/start-0001.txt' /dev/sdX8`.

## Images for one board

`board` finds out whether it runs on a Cube or a PCIe card. A NanoKVM Lite looks
like a Cube, so its image has the file `/etc/gluur-board` with the line
`nanokvm-lite`, from the builder in `gluur/gluur`. The archive is the same. With this
mark the server gets `--board nanokvm-lite`, and nothing touches the buttons of the
host or the display, see `HARDWARE.md`.

## Boards with the RV1106

The mark is `jetkvm` or `picokvm`. It says only that the image is for these boards. One
image can be for both: the device tree that Linux started with says which one it is, and
the mark counts only if that names neither. These boards have storage of their own (eMMC,
`mmcblk0`) and a place for a card (`mmcblk1`). `root=` in the command line of Linux
says which of them has the system; everything below that names `mmcblk0` means that
one. The partitions are the same.

- `rv1106 kmod` loads the drivers. A PicoKVM has a TC358743 or an RK628F for HDMI;
  the kernel finds out which one, and only its driver is loaded.
- The device tree sets up the pins. `board` only connects the green light of the
  network socket to Ethernet: on with a link, blinking with traffic. The yellow
  light blinks when the eMMC or the card is used.
- The board has no MAC address of its own. `identity` makes one from the number of
  the chip, so it is always the same.
- The login on the serial port is on `ttyS2`.

**With the system on the eMMC, a card is optional.** At the start, `data` looks at
the card in the device:

| Card | `/data` |
|---|---|
| none | partition 9 of the eMMC |
| with one partition only, ours, `GLUUR-DATA` | on the card. The images in the eMMC stay there, and are counted for the page |
| anything else | partition 9 of the eMMC. The card is not mounted and not changed |

`/run/gluur-data` tells the server what is in the slot, and `data watch` looks at it
every 5 seconds. When an administrator says so in the page, the server writes the
file `card` for `system-apply`, with `erase` and the number of that card, or
`restart`. `data erase-card` compares the number again, erases that card and
restarts the device. A card that was taken out while it was in use needs a restart,
also when it is back. The server's `notes/card.md` describes both files.

A computer cannot reach partition 3 of an eMMC. So `gluur-config` also looks at a
card with a FAT volume `GLUUR`, in the same way.

With the system on a card, nothing touches the eMMC: it has the original system,
and our boot loader switches it off for Linux.

## Flag files on the first partition

None is needed for normal use.

| File | Effect |
|---|---|
| `no-hw-pins` | `board` leaves GPIO A23, A25 and B3 and the pin selects of the first two alone, see `HARDWARE.md`; also if `/boot` cannot be mounted |
| `no-wifi` | no Wi-Fi driver is loaded |
| `usb-drive` | the boot loader opens the card as a USB drive, once, and removes the file. See the [page of the image](https://github.com/gluur/gluur/blob/main/images/nanokvm/README.md#the-sd-card-as-a-usb-drive) |
| `factory-reset` | erases all settings, once, see [Factory reset](#factory-reset) |
| `eth.nodhcp`, `resolv.conf` | fixed address and name servers, for the time that the server does not manage the network |

## Configuration partition

Partition 3 (FAT16, 16 MB, `GLUUR`) is optional. There the owner can put `gluur.toml`,
`authorized_keys`, `tls.crt` and `tls.key`. `gluur-config` looks there at each
start, before network, SSH and server:

1. It mounts the partition on `/run/gluur-config`, read-only if there is no such
   file, so that nothing is written then. If it cannot be mounted, it runs `gluur
   import-config --unreadable --state STATE` in place of step 2.
2. It runs `gluur import-config --from /run/gluur-config --state STATE
   --system-out STATE/system`, for at most 60 seconds and not while the server
   runs. This happens without files too, to clean up after a power cut. Files
   that were imported are removed. `gluur_program` and `gluur_state` in
   `/etc/conf.d/gluur` say where program and `STATE` are. If there is no such
   program, the files stay as they are and `result.txt` says so. If it hangs or
   crashes and there are files, `--unreadable` follows.
3. It unmounts the partition and removes the name `/dev/mmcblk0p3`, so that
   nothing can show it to the host.
4. It checks and applies what is in `STATE/system`. This happens at every start,
   with or without the partition, so it does not matter where a power cut comes:
   `hostname` goes before `/boot/hostname`. `gluur-ssh` reads `ssh`,
   `authorized_keys` and `root-password`, see [Login](#login), and `gluur-time` reads `time`.

A missing, damaged, full or read-only partition does not stop the start. The
start log has lines with `settings:`, never with a value.

**A mistake never leaves the device to the first visitor.** The owner may have wanted
`[admin]`. So as long as there is no user, the page refuses the setup after a
mistake in `gluur.toml`, with a wrong name such as `gluur.toml.txt`, or if the
partition is there but cannot be mounted. It opens again at the next start with a
correct file, or without one. The mark is in `STATE/web/setup-closed`, so it also
stays after a power cut. If partition 3 is missing, everything stays as it was.

## Data partition

Partition 9 is the rest of the card behind partition 8, with ext4 and the label
`GLUUR-DATA`. It is mounted on `/data` with `nosuid,nodev,noexec`, for the images
of the virtual drive. Programs cannot run from it, so the server's versions
are in `/var/lib/gluur/versions`.

`/usr/lib/gluur/data` makes it at the first start, after network and SSH: first
the file system, in the place where the partition will be, and then the entry in
the partition table. That is one sector. So a power cut leaves either no
partition, and the next start begins again, or a complete one, which nothing
formats. `state` does the same for partition 8. The first sector of the card is never written.

A new image on the same card takes both entries away. The data is still there: a
file system of ours in that place that was mounted before is used again.

If the power goes while the superblock is written, its checksum can be wrong. If it still has our
label, the next start repairs the file system from a copy of the superblock.

Without `/data` everything else works. `logread` and the start log say why, in a
line with `/data:`. The folder is then locked, so that images do not fill the
system. If the line says `NOT USED`:

    e2fsck -f /dev/mmcblk0p9         # repair it and look at what it says, or
    /usr/lib/gluur/data erase        # make it anew: EVERYTHING ON IT IS LOST

First `rc-service gluur stop`, and `start` afterwards.

The host never sees the partition as a disk: its name in `/dev` goes away while
`/data` is mounted. `/usr/lib/gluur/data stop` unmounts and brings it back.

## The server

The server is one program, `/usr/bin/gluur`, which `gluur/gluur` adds.

- `server-run` starts `gluur run` with HTTPS on port 443, `--network on`, the
  images in `/data/images` and the updates in `/var/lib/gluur/versions`. The board
  comes from `/etc/kvm/hw`. When the server ends, it starts again after 5
  seconds, and later each time, up to 5 minutes.
- `/etc/conf.d/gluur` has its settings. Other values go into `/var/lib/gluur/gluur.conf`, one line each, such as
  `gluur_listen=[::]:443`; then `rc-service gluur restart`.
- It listens on IPv4 only (`gluur_listen=0.0.0.0:443`). `[::]:443` takes IPv6 too, but
  with IPv6 there is often no NAT, so the page can then be reached from the internet
  unless the router blocks that, also before there is an administrator.
- It defines the USB device for the host. Its settings are in `/etc/conf.d/gluur`.
- The server manages the network. `gluur-eth` only runs `net-guard`: if the server's
  network process is not there for a minute, Ethernet starts with `eth`, that is
  with DHCP or `/boot/eth.nodhcp`. So SSH works also when the server does not
  start. An address that the server left behind stays, but nobody renews it.
  `/etc/resolv.conf` is a link to `/run/gluur-net/resolv.conf`.
- It connects Wi-Fi; `gluur-wifi` only loads the drivers. `aic8800_bsp` gets the
  folder of its firmware for the chips AIC8800DC and AIC8800D80X2.
- **The first person who opens the page becomes the administrator**, unless
  `gluur.toml` on the configuration partition has `[admin]`. The owner has to do that
  at once, on a trusted network. With a mistake in that file nobody can, see
  [Configuration partition](#configuration-partition).
- The small display shows the address and the state. A press on the button of the
  device wakes it and goes to the next page. `board` lets the display out of reset
  and loads its I2C bus, `/dev/i2c-5`.
- Its roles have users and groups without shell and password: `gluur-web` 8101,
  `gluur-video` 8102, `gluur-input` 8103, `gluur-drive` 8104, `gluur-net` 8105,
  `gluur-screen` 8106, `gluur-look` 8107, `gluur-acme` 8108.

## For an SD card image

`gluur/gluur` makes one. What it relies on:

| Partition (MBR) | File system | Contents |
|---|---|---|
| 1, active, type 0x0C | FAT16 | `fip.bin`, `uEnv.txt`, `ver`, `manifest.txt`, optional `authorized_keys` and the flag files above |
| 2 and 7 | squashfs | system a and b: this archive with the files under [Build](#build) |
| 3 | FAT16 `GLUUR` | settings, 16 MB |
| 4 | | extended partition, from 305 MiB. The tables of partitions 5 to 9 are in its first 20 KB, 4 KB for each |
| 5 and 6 | | kernel a and b |
| 8 | ext4 `GLUUR-STATE` | at 594 MiB, 1 GB. Do not make it: the first start does |
| 9 | ext4 `GLUUR-DATA` | from 1618 MiB. Do not make it: the first start does |

- The numbers matter: the services use `/dev/mmcblk0p1`, `p3`, `p8` and `p9`. The mark is in the sectors
  0x18000 and 0x18400, outside of all partitions.
- The kernel mounts `root=` itself, read-only.
- Encoder firmware and video modules are required for a picture. The modules have to match the kernel.

## Different from the stock system

- The server is ours. Nothing of Sipeed's application is in the archive.
- The data partition is ext4 and not exFAT. The host sees it only when the whole card is
  open as a [USB drive](#the-usb-drive), while this system does not run.
- Holding the button does not reset any password.
- SSH is off unless it was switched on. Root has no fixed password: it is the
  one of the first administrator, or there is none.
- The system is read-only: no `apk add`, no `passwd`. The password of root changes
  in the web page.
- There is no USB network and no access point for the setup.
- `/boot/eth.mac` works (upstream reads another name).
- No SSDP: Alpine has no `ssdpd`. No PicoClaw. dnsmasq, Tailscale and Python
  are not installed.

## Tests

    tests/lint.sh                       # shellcheck
    tests/reset/run.sh                  # the factory reset, with the power cut before each step; needs only BusyBox
    tests/make-root.sh DIR              # x86-64 root for the next five
    ROOT=DIR tests/services/run.sh      # scripts, beside upstream's own
    ROOT=DIR tests/login/run.sh         # root's password and SSH, with the real sshd and ssh
    ROOT=DIR tests/time/run.sh          # the clock, with the real ntpd and small time servers
    ROOT=DIR tests/boot/run.sh          # OpenRC: start, restart, stop
    ROOT=DIR tests/server/run.sh        # starting the server again, and who has the network
    tests/udhcpc/run.sh                 # what udhcpc's answers do to address, routes and names
    tests/tools/run.sh                  # the mark, new partitions, the firewall
    tests/rootfs.sh                     # contents of the archive

They run on x86-64 with stand-ins for the hardware. The complete systems are
started in QEMU by the tests in `images/nanokvm/tests` and `images/luckfox-picokvm/tests` of
`gluur/gluur`. Those for the PicoKVM also test the card.

## License

BSD-3-Clause, see `LICENSE`. These files are GPL-3.0-only, see
`LICENSE-GPL-3.0`:

| File | What it follows |
| --- | --- |
| `rootfs/usr/lib/gluur/board` | `S15kvmhwd` of [NanoKVM by Sipeed](https://github.com/sipeed/NanoKVM) |
| `rootfs/usr/lib/gluur/kmod` | `S00kmod` |
| `rootfs/usr/lib/gluur/eth` | `S30eth` |
| `rootfs/usr/lib/gluur/identity` | The way to make a MAC address in `S03usbdev` |
| `rootfs/usr/lib/gluur/ssh` | `S50sshd` |
| `rootfs/usr/lib/gluur/fs` | `S01fs` |
| `rootfs/usr/lib/gluur/mdns` | `S50avahi-daemon` |
| `tests/services/upstream/` | The originals of `S00kmod` and `S15kvmhwd` |

The packages of Alpine Linux in the archive have licenses of their own.
