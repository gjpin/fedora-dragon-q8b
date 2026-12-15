# Hardware notes

What to know about the board's peripherals under Fedora, the tools the
packages install for them, and how to check a board after an install or an
update.

## UFS slot and the second USB-C port

**UFS is not supported.** No UFS module has been tested with these packages.

Before the fix described below, the second USB-C port's host controller did
not start on some boots and stayed down until the next boot (`phy
initialization timed-out` or `xhci-hcd ... can't setup: -110`; reloading the
driver did not bring it back). On one board with kernel 7.3.8:

| Configuration | Boots with the port down |
| --- | --- |
| UFS slot enabled, no module fitted | 6 of 9 |
| `no-ufs` overlay | 3 of 12 |
| Stock Fedora kernel on the firmware's device tree | 0 of 8 |

The likely cause is a race in the USB-C PHY driver. Each port's PHY is
also its Type-C mode switch, and the kernel started it in the combined USB 3
and DisplayPort mode. The first port state the ADSP's USB-C firmware reports
(over `pmic_glink`) asks for USB 3 only, even with nothing plugged in, and
the driver then powers the PHY down and back up. On the failing boots where
the kernel logs it, the port's USB controller started 0.35–0.8 s after the
ADSP's USB-C service came up, so the PHY restart could land while the
controller was starting. The Q8B kernel
starts those PHYs in USB 3 only mode
(`config/kernel-patches/0005-*`), so the first report changes nothing;
DisplayPort Alt Mode still switches the PHY when a display is connected.
How many boots that fix holds up over still has to be counted here.

The device tree enables the UFS slot so that a fitted module works. On a
board without one the UFS probe fails on every boot
(`ufshcd-qcom 1d84000.ufshc: link startup failed`), and before the fix
that made the port failure more likely (it shifts when the USB controllers
start). Boards without a UFS module should turn the slot off:

```shell
sudo dragon-q8b-overlay enable no-ufs
sudo reboot
```

Disable the overlay again before fitting a UFS module, and never enable it
on a board that boots from UFS.

The board device tree keeps the PHY supplies in high-power mode, as the
upstream X13s and CRD device trees do. That was tried first and is kept, but
it did not stop the failures. `scripts/validate-runtime.sh` reports the port
down.

## Device tree overlays

`dragon-q8b-overlays` installs the overlays in `/usr/share/dragon-q8b/overlays`
and the `dragon-q8b-overlay` command:

```shell
dragon-q8b-overlay list                 # available and enabled overlays
sudo dragon-q8b-overlay enable uart4    # then reboot
sudo dragon-q8b-overlay disable uart4   # then reboot
```

A name is the overlay's full name or a unique ending of it, such as `uart4`
for `sc8280xp-uart4`. An ending that fits several overlays (`spidev`) is
refused with the candidates.

| Overlays | Purpose |
| --- | --- |
| `sc8280xp-i2c4`, `-i2c5`, `-i2c8`, `-i2c9`, `-i2c18`, `-i2c20` | I²C buses on the expansion header |
| `sc8280xp-spi4-spidev`, `-spi9-spidev`, `-spi18-spidev`, `-spi20-spidev` | SPI buses with a `spidev` device |
| `sc8280xp-radxa-dragon-q8b-spi4-enc28j60`, `-spi9-`, `-spi18-`, `-spi20-` | ENC28J60 Ethernet module on an SPI bus |
| `sc8280xp-uart4`, `-uart6`, `-uart9`, `-uart18`, `-uart20` | UARTs on the expansion header |
| `sc8280xp-radxa-dragon-q8b-fpc-pcie` | PCIe on the FPC connector |
| `sc8280xp-radxa-dragon-q8b-no-ufs` | Turns the UFS slot off (see above) |
| `sc8280xp-radxa-dragon-q8b-usb-otg` | Lets both USB-C ports act as a USB device as well as a host (see [USB-C device mode](#usb-c-device-mode)) |

All but `no-ufs` and `usb-otg` come from Radxa's overlay package. Do not
enable the `spidev` and the `enc28j60` overlay of the same SPI controller
together.

Enabled overlays are listed in `/etc/dragon-q8b/overlays.conf`. The command
merges them into the Q8B DTB of every installed Q8B kernel with `fdtoverlay`,
and a kernel-install hook does the same for kernels installed later. If a
merge fails, the previous configuration is restored. The kernel refresh gate
checks that every packaged overlay applies to the board device tree.

## USB-C device mode

Both USB-C ports are USB hosts. With the `usb-otg` overlay they can also be
USB devices, for example a network gadget for a laptop:

```shell
sudo dragon-q8b-overlay enable usb-otg
sudo reboot
```

The overlay sets both controllers to `dr_mode = "otg"` with a USB role
switch. The role then follows what is plugged in: the ADSP's USB-C firmware
reports every attach and detach (UCSI over `pmic_glink`), and the kernel
makes the port a device when a host such as a computer is connected, and a
host again when it is unplugged. A port with nothing attached stays a host,
so USB devices on it work as without the overlay.

| Port | Controller and UDC | Role switch | Type-C port |
| --- | --- | --- | --- |
| First USB-C port (Radxa's default EDL port) | `a600000.usb` | `/sys/class/usb_role/a600000.usb-role-switch/role` | `/sys/class/typec/port0` |
| Second USB-C port | `a800000.usb` | `/sys/class/usb_role/a800000.usb-role-switch/role` | `/sys/class/typec/port1` |

In device role the controller registers a UDC under its own name, to bind a
configfs gadget to. Writing `host` or `device` to `role` sets the role by
hand until the next attach or detach on that port, which sets it again.

UCSI registers its Type-C ports only once both controllers have registered
their role switch. If the driver of either controller fails to probe, UCSI
gives up after about 10 seconds: until the next boot neither port changes
role on its own, the working one stays a host, and its `role` can still be
written by hand.

Tested on a contributor's board: the second port kept a USB Ethernet adapter
running as a host while the first port, switched to device role, served a
configfs NCM gadget (`usb_f_ncm`) to an Intel USB-C laptop running Fedora
Silverblue and to an iPhone 11 on a USB-C-to-Lightning cable. Gadget
descriptor choices (for example `MaxPower`/`bmAttributes`) may decide
whether a given host accepts the gadget: the iPhone refused `MaxPower=250`
and accepted 100 with `bmAttributes=0x80`.

The Type-C port's `data_role` can stay stale (`[host] device`) and cannot be
written, and UCSI may log `unknown error 0` during role changes. The role
switch and the UDC show the actual role.

## Ethernet

Both onboard ports sit behind the QPS615 (TC956x) PCIe switch and are driven
by the `dwmac-tc956x` driver from the patch queue. Stock Fedora kernels
cannot drive them.

The PCIe link to the QPS615 keeps ASPM L1 but not its substates L1.1 and
L1.2 (`aspm-no-l1ss` in the device tree, as in Radxa's kernel). Waking the
link from a substate takes longer than the MAC's receive FIFO can hold
frames, so with them enabled the port drops received frames whenever the
switch does not honour PAUSE frames, which most do not. This costs about
0.65 W at idle.

Frames lost that way do not show up in `ip -s link` or in
`/sys/class/net/*/statistics`. The MAC counts them:

```shell
ethtool -S eth1 | grep -E 'mmc_rx_fifo_overflow|rx_buf_unav_irq'
```

`mmc_rx_fifo_overflow` should stay at or near 0. Growth while
`rx_buf_unav_irq` stays 0 means the FIFO overflowed although receive
buffers were free, which points at the PCIe link rather than the CPU.

## Wi-Fi and Bluetooth

There is no modem/`rmtfs` stack. Wi-Fi and Bluetooth use the M.2 E-key slot.
The device tree enables the slot's PCIe lane (Wi-Fi) and leaves its UART
disabled, so Bluetooth works for cards that attach it over USB, not for
UART-only Bluetooth.

`dragon-q8b-bt.service` gives a controller that has no address of its own a
stable one, derived from `/etc/machine-id`, and never changes a factory
address. Set a fixed address with `PUBLIC_ADDR=` in
`/etc/dragon-q8b/bluetooth.conf`.

## Audio

Sound needs three pieces, all installed by the support bundle: the SoundWire
and WCD9385 support in the kernel, the AudioReach topology (shipped by
Fedora's `qcom-firmware`; `dragon-q8b-firmware` adds the link under the name
the sound card asks for), and the board's UCM profile from
`dragon-q8b-alsa-ucm`.

alsa-lib finds the profile through
`/usr/share/alsa/ucm2/conf.d/sc8280xp/<sound card long name>.conf`. That name
comes from the firmware's DMI strings, so the likely names are packaged and
`dragon-q8b-ucm-link` adds a link for the actual one when the sound card
registers. Fedora's SoC `sc8280xp.conf` is not replaced.

## Fan and thermal governor

The optional Heatsink 6845B PWM fan is controlled autonomously by firmware
running on the Qualcomm Hexagon ADSP (`remoteproc_adsp`, `qcadsp8280.mbn`).
When Linux loads the ADSP firmware, fan speed is regulated automatically based
on system load and temperature telemetry. If ADSP firmware is not loaded, the
fan spins at full speed as a hardware fail-safe. No device tree overlay or
Linux `pwm-fan` driver is required.

The thermal governor, which controls throttling of the SoC, stays
`step_wise`, the default of Fedora's kernel. Fedora does not build Radxa OS's
`power_allocator`. `dragon-q8b-thermal` can select any governor the running
kernel offers:

```shell
dragon-q8b-thermal --status                  # temperatures, governors, cooling devices
sudo dragon-q8b-thermal -m fair_share -p     # switch and keep across reboots
sudo dragon-q8b-thermal --menu               # interactive menu
```

The persistent choice is `GOVERNOR=` in `/etc/dragon-q8b/thermal.conf`.
`dragon-q8b-thermal.service` applies it at boot, and a udev rule applies it
to thermal zones that appear later.

## Hardware watchdog

The SoC watchdog (`qcom_wdt`, `/dev/watchdog0`) can count at most 32
seconds. The Q8B kernel lets the kernel's watchdog core handle longer
timeouts: it pings the hardware itself until the requested time has
passed, and the board still resets within 32 seconds if the kernel stops
running. systemd's default `RebootWatchdogSec=10min` therefore works: a
reboot that hangs after all services have stopped is reset after 10
minutes. Earlier kernels refused that timeout (`Failed to set watchdog
hardware timeout to 10min: Invalid argument` at every reboot) and left the
reboot unprotected. `RuntimeWatchdogSec=` stays off, as on any Fedora
system.

## DSPs and FastRPC

Fedora's `fastrpc` and `fastrpc-services` provide the runtime and the
`adsprpcd`/`cdsprpcd` services. `dragon-q8b-fastrpc` adds the board entry in
`/usr/share/hexagon-dsp/conf.d` that tells them where the Q8B DSP libraries
from `dragon-q8b-firmware` are, for the services and for programs started
from a shell alike. No `ADSP_LIBRARY_PATH` or `DSP_LIBRARY_PATH` is needed.
The NPU is used through QAIRT/QNN on top of this; see [qnn.md](qnn.md).

## Validating a board

After an install, and after a kernel or firmware update, run this from a
checkout of the repository on the board:

```shell
sudo ./scripts/validate-runtime.sh
```

It checks, among other things, that the Q8B kernel and the installed Q8B
device tree are the ones running, the packages and firmware files are in
place, the ADSP is up, the sound card and its UCM profile are found, the
FastRPC services serve the DSPs, both USB-C ports have a running host
controller (or, with `usb-otg`, are in device role) and both Ethernet ports
have a network interface.

Also test by hand what a script cannot: boot from microSD and NVMe, both
Ethernet ports, USB-C/HDMI/DP, audio playback and capture, Wi-Fi and
Bluetooth, GPIO/I²C/SPI/UART overlays, GPU and video decoding, thermals,
reboot and shutdown. The QEMU and installroot checks in CI cannot prove
physical Q8B peripheral support.
