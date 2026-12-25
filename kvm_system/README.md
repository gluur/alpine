# kvm_system without MaixCDK

Sipeed's helper for the display, the user button, the status and the software
watchdog of a NanoKVM. Taken from `support/sg2002/kvm_system` of
sipeed/NanoKVM at d8553cf (GPL-3.0; `lib/libqr` is MIT). The first commit of
this repository holds the files as they were, so `git diff` shows every change.

`compat/` replaces the parts of MaixCDK that the program uses: bus writes
through `/dev/i2c-N`, the clock, sleeping, the interface addresses and the log
lines. Upstream includes MaixCDK's GPIO and pinmap headers but calls nothing
from them.

## Hardware it touches

`/etc/kvm/hw` selects the display. It is read once at the start.

| `/etc/kvm/hw` | Bus | Address | Use |
|---|---|---|---|
| missing, `alpha` | `/dev/i2c-1` | 0x3D | display 128x64, writes only |
| `beta` | `/dev/i2c-5` | 0x3D | display 128x64, writes only |
| `pcie` | `/dev/i2c-5` | 0x3C | display 64x32, writes only |

- Both buses are opened at the start; only the one in the table is written to.
- The first transfer is `00 AE` (display off). If it is not acknowledged there
  is no display and nothing else is sent.
- `/dev/input/event0` is read for the button (the kernel's `gpio-keys`).
- **It touches no GPIO and no SoC register.** So it does not touch GPIO 503,
  505 or 451, I2C 0x50 or 0x56, or the registers 0x0300116C to 0x03001190.
- One exception, through another program: if `/tmp/S49kvmtest` exists (factory
  test) it runs `S15kvmhwd get_hdmi_version`, which does read-only probes on
  bus 4 at 0x2C, 0x2B and 0x44.

`reboot` is called when `/etc/kvm/watchdog` or `/tmp/watchdog` exists and
`/tmp/nanokvm_wd` was not recreated for more than 10 seconds. The video server
recreates it. `/dev/watchdog` is not used.

## Left out

- The migration after an update (`/kvmapp/kvm_new_app`): copying init scripts
  and a kernel module, deleting `/etc/init.d/S99*` and others, restarting.
  `--migrate` returns 0 and does nothing.
- The first start of a new image (`/kvmapp/kvm_new_img`), which wrote fixed
  public name servers into `/boot/resolv.conf`.
- `lib/hdmi`: LT6911 access on bus 4 at 0x2B that nothing called. Its global
  object still opened `/dev/i2c-4` at every start.
- Functions that nothing called, and deleting `S50ssdpd` in the factory test.

There was no download function in this program.

## Changed

- The logos and the name of the setup Wi-Fi are "Gluur". `/boot/logo.bin` still
  replaces the small logo.
- **Holding the button for 9 seconds no longer sets the root password to
  `root`.** It only removes `/etc/kvm/pwd`, so the web login is as on first use.
- Button presses are timed with a clock that does not jump. Upstream used the
  wall clock, so setting the time during a press could count as 9 seconds.
- Files are read with a limit. Upstream read `/sys/class/udc/.../state` with a
  length of 4096 into ten bytes, and crashed if a file was absent.
- Without a display, SIGINT stops the program. Upstream waited forever.
- "Connected, no address yet" shows `--` instead of what was on the stack.
