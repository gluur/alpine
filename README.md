# Gluur on Alpine Linux

Based on NanoKVM by Sipeed, GPL-3.0.

An Alpine Linux 3.25 userland (OpenRC, musl) for Gluur on Sophgo SG2002
NanoKVM boards (Cube, Lite, PCIe). It takes the place of the vendor's Buildroot
userland and works with the vendor's 5.10.4 kernel or our 5.10.276.

- `kvm_system/`: display, button and status, built without MaixCDK
- `tools/devmem.c`: register access, which Alpine's BusyBox does not have
- `rootfs/`: OpenRC services, their scripts and settings
- `build.sh`, `build-rootfs.sh`: the two programs, then the root file system
- [HARDWARE.md](HARDWARE.md): every register, GPIO and bus address touched

## Build

On x86-64 Linux, without root rights:

    CC="zig cc -target riscv64-linux-musl -mcpu=baseline_rv64" \
    CXX="zig c++ -target riscv64-linux-musl -mcpu=baseline_rv64" ./build.sh
    APK=/path/to/apk.static ./build-rootfs.sh --vendor VENDOR --server SERVER out/rootfs.tar.gz

`VENDOR` and `SERVER` hold files that are never committed here. The head of
`build-rootfs.sh` says where they go. Without the options the places are empty
and can be filled later:

| Files | Place |
|---|---|
| modules of the running kernel | `/lib/modules/RELEASE/` |
| modules of the stock kernel | `/mnt/system/ko/` |
| **all** of the encoder's firmware, `coda980.bin` and `monet.bin` | `/usr/share/fw_vcodec/` |
| Wi-Fi firmware | `/lib/firmware/` |
| `NanoKVM-Server`, `web/`, `nk_srtp.ko` | `/kvmapp/server/` |

`packages.lock` pins each package. Alpine removes old builds, so when a version
is gone, run with `UPDATE_LOCK=1` and commit the new file.

## First login

The archive holds no password, key or Wi-Fi network. Root is locked. Put your
public key in `authorized_keys` on the first partition (`/boot`) before the
start; the key is added to root's. SSH makes its host keys at the first start.
Setting the password on the web page also sets root's, as on the stock system.

## Services

| Runlevel | Service | Script | Replaces |
|---|---|---|---|
| boot | `gluur-fs` | `fs` | S01fs, parts of S02config |
| boot | `gluur-bootlog-early` | `bootlog early`, `bootlog wait` | |
| boot | `gluur-kmod` | `kmod start` | S00kmod |
| boot | `gluur-identity` | `identity` | S10uuid |
| boot | `gluur-usb` | `usb-gadget`, `usbnet` | S03usbdev, S03usbhid, S30rndis |
| boot | `gluur-board` | `board` | S15kvmhwd |
| default | `gluur-eth` | `eth`, `udhcpc.script` | S30eth |
| default | `gluur-ssh` | `ssh` | S50sshd |
| default | `gluur-data` | `data` | S01fs |
| default | `gluur` | `server-prepare` | S95nanokvm |
| default | `gluur-wifi` | `kmod wifi`, `wifi` | S25wifimod, S30wifi |
| default | `gluur-optional` | files below | S50avahi-daemon, S80dnsmasq, S98tailscaled |
| default | `gluur-bootlog` | `bootlog late` | |
| default | `ntpd`, with `swclock` in boot | Alpine's | S49ntp |

The scripts are in `/usr/lib/gluur`. The server and `kvm_system` call
scripts by their old names, so `/kvmapp/system/init.d/S...` and
`/etc/init.d/S...` are still there and call the same scripts. The server's
settings are in `/etc/conf.d/gluur`; its log is in RAM, read it with
`logread`.

A hardware script that fails gives a warning only: network and SSH start
whatever happens to the modules, the USB gadget or the board detection.

## Start log

Each start writes `log/start-NNNN.txt` on the first partition; the last five
stay. The first part (kernel messages) is written as soon as the partition is
mounted, the second (services, addresses, modules, partitions) at the end of the
start, or after 180 seconds if that end does not come. It has network addresses
and the MAC address in it, no settings, keys or passwords. A start that stops
before the root file system is mounted leaves nothing.

## Flag files on the first partition

| File | Effect |
|---|---|
| `no-hw-pins` | `board` leaves GPIO 503, 505 and 451 and the pin selects of 503 and 505 alone, see `HARDWARE.md`; also if `/boot` cannot be mounted |
| `no-wifi` | no Wi-Fi driver is loaded |
| `usb.disk0` | the host sees an empty USB drive, for images of the Go server; a file name in it puts that image in |
| `usb.rndis0`, `usb.ncm` | USB network |

## Data partition

Partition 3 is the rest of the card behind the system, with ext4 and the label
`GLUUR-DATA`. It is mounted on `/data` with `nosuid,nodev,noexec`, for the images
of the virtual drive. Programs cannot run from it, so the server's versions
belong on the system partition, for example in `/var/lib/gluur/versions`.

`/usr/lib/gluur/data` makes it at the first start, after network and SSH:

1. a note with the place, `/var/lib/gluur/new-data`
2. the entry in the partition table
3. the file system
4. the note goes away
5. the first mount

After a power cut the next start sees the note and begins again. Without a note
nothing formats the partition. A partition of ours that was mounted before is
kept even with a note, so the data also survives a new image on the same card.

Without `/data` everything else works. `logread` and the start log say why, in a
line with `/data:`. The folder is then locked, so that images do not fill the
system. If the line says `NOT USED`:

    e2fsck -f /dev/mmcblk0p3         # repair it and look at what it says, or
    /usr/lib/gluur/data erase        # make it anew: EVERYTHING ON IT IS LOST

The host never sees the partition as a disk. The Go server could do that, by the
name `/dev/mmcblk0p3`, so the name goes away while `/data` is mounted; its web
page then shows an error. `/usr/lib/gluur/data stop` unmounts and brings it back.

## Who defines the USB device

Only one USB device can be connected, so either the script or the server defines
it. `usb_by_server` in `/etc/conf.d/gluur`:

| Value | For | Effect |
|---|---|---|
| `no` | the Go server | `usb-gadget` defines it, also when called by the old names |
| `yes` | the Rust server | `usb-gadget` does nothing, and there is no USB network |

The Rust server's roles have users and groups without shell and password:
`gluur-web` 8101, `gluur-video` 8102, `gluur-input` 8103, `gluur-drive` 8104.

## For an SD card image

The `image` repository makes one. What it relies on:

| Partition (MBR) | File system | Stock label | Contents |
|---|---|---|---|
| 1, active, type 0x0C | FAT16 | `boot` | see below; 16 MB on the stock image |
| 2, type 0x83 | ext4 | `rootfs` | this archive, unpacked as root |
| 3 | ext4 | | do not make it: the first start does |

- The numbers matter, the labels do not: the services use `/dev/mmcblk0p1` to
  `p3`. The ramdisk in `boot.sd` mounts `/dev/mmcblk0p2`
  by name, does not read `root=`, and grows nothing.
- `/etc/fstab` is in the archive and needs no change. It has `/dev/root` for `/`
  and a tmpfs for `/tmp`. `gluur-fs` mounts `/boot`, `gluur-data` mounts `/data`.
- Make the ext4 file system with `-O ^orphan_file`: that feature is newer than
  the 5.10 kernel.
- Partition 1: `fip.bin` and `boot.sd` (required; 13 MB together with our
  kernel). Optional: `authorized_keys`, without which nobody can log in over
  SSH; the flag files above; `ver` (name of the image, shown on the web page).
- Files to add to partition 2: those in the table under "Build". Encoder
  firmware and video modules are required for a picture. The modules have to
  match the kernel in `boot.sd`.
- Give partition 2 its final size, 2 GB, in the partition table. Its file system
  may be smaller: `gluur-fs` grows it at the first start. With modules, firmware
  and server it holds about 70 MB, so 256 MB in the image is enough.
- Do not start the image before copying it: the first start makes the SSH host
  keys, which must differ between devices.

## Names that stay

| Name | Why |
|---|---|
| `NanoKVM-Server`, `/kvmapp`, `kvm_system`, `/etc/kvm` | the server's build and its paths |
| `S95nanokvm` and the other `S...` files | the server and `kvm_system` call them |
| `/tmp/nanokvm_wd`, `/dev/shm/nanokvm_vi_state` | shared between the server and `kvm_system` |
| `web/sipeed.ico` | the file that `/boot/logo.ico` replaces, if the web page has it |
| USB configuration text `NanoKVM`, disk name `NanoKVM USB Mass Storage` | only maker and product were renamed; the rest of the gadget is as before |
| `tests/services/upstream/` | Sipeed's scripts, unchanged, to compare with |

## Different from the stock system

- The data partition is ext4 and not exFAT, and is never shown to the host.
- Holding the button for 9 seconds clears the web login only, and does not make
  the root password `root`.
- The display, the setup Wi-Fi and the USB maker and product say Gluur.
- The server runs from `/kvmapp/server`, not from a copy in `/tmp`.
- `/boot/eth.mac` works (upstream reads another name).
- Wi-Fi settings can be read by root only.
- No SSDP: Alpine has no `ssdpd`. No PicoClaw. dnsmasq, Tailscale and Python
  are not installed.

## Tests

    tests/lint.sh                       # shellcheck
    tests/make-root.sh DIR              # x86-64 root for the next two
    ROOT=DIR tests/services/run.sh      # scripts, beside upstream's own
    ROOT=DIR tests/boot/run.sh          # OpenRC: start, restart, stop
    ALPINE_ROOT=DIR tests/kvm_system/run.sh
    tests/rootfs.sh                     # contents of the archive

They run on x86-64 with stand-ins for the hardware. The riscv64 system is
started in QEMU by `tests/qemu.py` of the `image` repository.

License: GPL-3.0, see `LICENSE`. `kvm_system/lib/libqr` is MIT.
