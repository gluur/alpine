# Hardware that this repository touches

Nothing here is new: every access below is one that the stock system makes too.

> **Sensitive.** `board` drives **GPIO A23** (power button), **A25** (reset
> button; an input on alpha boards) and **B3** (reset of the HDMI receiver, set to 1 on beta *and* pcie), at
> every start, as `S15kvmhwd` does. Nothing touches I2C 0x50 or 0x56, or the
> registers 0x0300116C to 0x03001190.

The server also uses the display (I2C bus 5, address 0x3D on the Cube, 0x3C on
the PCIe card) and the button of the device. Both need what `board` does: GPIO A22
lets the display out of reset, and the module `i2c-gpio` makes bus 5. The button is
key 431 of `gpio-keys` in our device tree. On an alpha board the display is on bus
1, where the server does not look, so it stays dark.

## `/usr/lib/gluur/board`

The board type is in `/etc/kvm/hw`. "beta" is the Cube and the Lite.

| Register | Value | alpha | beta, pcie | detection |
|---|---|---|---|---|
| 0x0300103C, 0x03001050, 0x0300105C, 0x03001060, 0x03001054, 0x03001058 | 3 (GPIO) | yes | yes | yes |
| 0x03001068, 0x03001064 | 6 (UART1) | yes | yes | |
| 0x03001070, 0x03001074 | 2 (UART2) | yes | yes | |
| 0x030010D0, 0x030010DC | 2 (I2C1) | yes | | yes |
| 0x030010D4 | 3 (GPIO) | yes | | yes |
| 0x030010D0, D4, D8, DC, E0, E4 | 0 (SDIO) | | yes | |
| 0x0300104C | 3 (GPIO) | | | yes |

GPIO A23 is line 23 of block A. `board` finds the block by its label in `/sys/class/gpio/chip*`: A is
`3020000.gpio`, B is `3021000.gpio` and E is `5021000.gpio`. Linux 7.3 gives no global numbers any more; the stock system
knows these lines as 371 (E19), 451 (B3), and 502 to 507 (A22 to A27).

| GPIO | Use | alpha | beta, pcie | detection |
|---|---|---|---|---|
| E19 | display reset | out, 1 | | out, 1, then released if not alpha |
| A22 | display reset | | out, 1 | out, 1 if not alpha |
| | with `gluur.screen=` on the command line | | high at once | high at once |
| A24 | power LED | in | in | |
| **A23** | power button | out | out | |
| **A25** | alpha: disk LED; others: reset button | in | out | |
| A27 | reset button | out | | |
| **B3** | HDMI receiver reset | | out, 1 | |
| A26 | Wi-Fi enable | | | out, 0; then 1 and released if not alpha |

Detection runs only if `/etc/kvm/hw` or `/etc/kvm/hdmi_version` is missing. On
an alpha board that is every start, because `hdmi_version` is never written
there. It reads (`i2cdetect -r`, one byte) bus 1 at 0x3D, bus 5 at 0x3C, and
bus 4 at 0x2C, 0x2B and 0x44. When it finds a PCIe card it restarts the
board once, as upstream does.

## Others

- `kmod`: loads the modules, with one list for Linux 5.10 and one for Linux 7. `soph_mipi_rx` gets `lt_int=1` if it has that
  parameter; without it our 5.10.276 module uses GPIO 353 as a sensor reset.
  `aic8800_bsp` gets `aic_fw_path` for two chips, by the numbers of the SDIO card in
  `/sys/bus/sdio/devices`.
  Before that, `kmod wifi` lets the bus of the Wi-Fi look for a chip once more. With Linux 5.10 it writes to `rescan` of its host in
  `/sys/class/mmc_host`, as the driver does. With Linux 7 it takes the driver off that slot and puts it back; it knows
  the slot by the property `no-sd` in the device tree, which that of the SD card does not have. If no card is there after
  5 seconds, no Wi-Fi driver is loaded. **Wi-Fi was not tried on a device yet.**
- `state`, `data`: make partitions 8 and 9 of `/dev/mmcblk0`, their file systems and their entries behind the
  extended partition (305 MiB). Nothing writes to sector 0, to partitions 1 to 7, and to the place of the mark, but an update and `start_ssh_once`.
- `config`: mounts partition 3, and removes imported files from it.
- `gluur-card guard`: feeds `/dev/watchdog`, with 60 seconds. With Linux 5.10 it comes from `soph_wdt`; Linux 7.3 has the driver inside, and the watchdog runs already. It runs until the device restarts.

## Left out on purpose

The stock image's `S02config` writes 3 to 0x0300116C and 5 to 0x0300118C (the
other way round with `/boot/alpha`). These are pin selects of the video input.
The server sets all ten itself. `S00pmu` and `S04fb` of the image are for other
boards with the same chip.

## Why this is safe for the attached computer

Power and reset are never pressed at the start:

- `board` writes only `out` to the direction of A23 and A25, never a 1 to their
  value. `out` means low, and low lets go of the button. The driver in both
  kernels (`gpio-dwapb`) writes the low level first and only then makes the line an
  output.
- The pin selects 0x0300105C and 0x03001054 are 3 already: U-Boot writes that,
  see `soc/sg200x/boot/board/cvi_board_init.c` in `gluur/gluur`.
- The stock system makes the same writes in the same order at every start, on
  the Cube and on the PCIe card, and `tests/services` compares the two. The device tree of
  Linux 5.10 is the stock one, and that of Linux 7.3 is ours. Neither names any of these three pins.
- B3 gets the level that the stock system gives it.

Not measured: the levels at the connector, with our image or with the stock one.

## NanoKVM Lite

The Lite has the base hardware of the Cube, but no power control and no display.
The detection says `beta` for both, so the image for the Lite says it: the builder
writes `/etc/gluur-board` with the line `nanokvm-lite`. Any other text counts as no
file. Then `board` leaves out:

- GPIO A23 and A25 and their pin selects, and GPIO A27, the reset button of alpha boards;
- the display: GPIO A22 or E19, and `i2c-gpio` with bus 5, which is GPIOA15 and GPIOA27;
- the search for a display at the first start. It writes `beta`, and looks only for the HDMI chip.

So `board` makes none of GPIOA22, GPIOA23, GPIOA25 and GPIOA27 of a Lite an output. It switches GPIOA22 and GPIOA27 to
GPIO, where they are inputs.

B3 and the rest are as on the Cube. `server-run` starts the server with `--board nanokvm-lite`.

## Without the sensitive pins

For tests only. The images do not have this file.

With `no-hw-pins` on the first partition, or if that partition cannot be
mounted, `board` leaves out GPIO A23, A25 and B3 and the pin selects 0x0300105C
(A23) and 0x03001054 (A25). The rest is as above. Then:

- the power and reset buttons on the web page do nothing: `board` did not export
  their lines, so the server does not find them;
- B3 stays as the boot loader left it. If that holds the HDMI receiver in
  reset, there is no picture;
- on alpha boards the disk light is not read (A25 is its input there).
