# Fedora on the Radxa Dragon Q8B

Fedora packages for the [Radxa Dragon Q8B](https://docs.radxa.com/en/dragon/q8b)
(Qualcomm SC8280XP / Snapdragon 8cx Gen 3): a Fedora kernel with the board's
patch queue and device tree, the firmware and configuration that Fedora does
not ship for this board, and tools for device tree overlays, the NPU and
firmware updates.

The packages are built for **Fedora 45 on aarch64** and published in the COPR
project [`gjpin/dragon-q8b`](https://copr.fedorainfracloud.org/coprs/gjpin/dragon-q8b/).

The kernel is built from Fedora's own kernel source. Its patches and the Q8B
device tree come from Armbian's `sc8280xp-<major>.<minor>` queue; the firmware,
the expansion-header overlays, the ALSA UCM profiles and the EDK2 images come
from Radxa.

> **UFS is not supported.** No UFS module has been tested with these
> packages. On a board without a UFS module, run
> `sudo dragon-q8b-overlay enable no-ufs` once and reboot; otherwise the
> UFS probe fails on every boot. Kernels before the USB-C PHY fix also lost
> the second USB-C port on some boots, more often without the overlay.
> Details are in
> [docs/hardware.md](docs/hardware.md#ufs-slot-and-the-second-usb-c-port).

## Packages

Install `dragon-q8b-support`; it pulls in the rest.

| Package | What it gives you |
| --- | --- |
| `dragon-q8b-support` | The package to install. A meta-package that pulls in everything below (the two marked recommended as weak dependencies), together with the Fedora packages the board needs: `qcom-firmware`, `qrtr`, `pd-mapper`, `tqftpserv`, `bluez`, `alsa-ucm`. It recommends diagnostic tools such as `pciutils`, `ethtool`, `i2c-tools` and `alsa-utils`. |
| `kernel` (`kernel-core`, `kernel-modules`, ...) | Fedora's kernel, rebuilt from Fedora's source and configuration with the Q8B patch queue. Over the stock Fedora kernel it adds the board device tree, both onboard Ethernet ports (QPS615/TC956x), the HDMI bridge (CH7218A) and DisplayPort hot-plug fixes, the Iris video codec on SC8280XP, USB-C orientation fixes, SoundWire and FastRPC fixes, more thermal zones, UEFI variable access (QSEECOM), a QSEE TPM driver, access to the SPI NOR for firmware updates, and device tree overlay support. Its release carries `q8b`, so dnf prefers it over the stock kernel of the same version. |
| `dragon-q8b-kernel` | Ties the bundle to the exact kernel build it was published with, and protects that kernel from being removed by dnf's kernel retention limit. |
| `dragon-q8b-firmware` | The firmware Fedora's `qcom-firmware` lacks for this board: Radxa's ADSP image (audio DSP, and the fan control of the optional heatsink), the CDSP image (NPU), the QUPv3 firmware, and the Hexagon DSP libraries. Also the link that lets the sound card find its AudioReach topology. |
| `dragon-q8b-boot` | Makes Fedora boot the Q8B kernel with the Q8B device tree: kernel-install hooks that write the `devicetree` line of each boot entry, merge enabled overlays and keep a Q8B kernel as the default when Fedora installs a stock one. Adds the needed drivers and firmware to the initramfs and `clk_ignore_unused` to the kernel command line. Also gives a Bluetooth controller without an address a stable one, and installs `dragon-q8b-thermal` to choose the thermal governor. |
| `dragon-q8b-overlays` | 22 device tree overlays for the expansion header (I²C, SPI with `spidev` or an ENC28J60, UART), PCIe on the FPC connector, `no-ufs`, and `usb-otg` for USB device mode on the USB-C ports. Switch them with `dragon-q8b-overlay enable\|disable\|list`. |
| `dragon-q8b-alsa-ucm` | Radxa's ALSA UCM profile for the board, so the sound server finds the playback and capture devices of the WCD9385 codec. Fedora's own UCM files are not replaced. |
| `dragon-q8b-fastrpc` | The board entry that tells Fedora's FastRPC runtime and its `adsprpcd`/`cdsprpcd` services where the Q8B DSP libraries are. Needed for anything that offloads to the DSPs or the NPU. |
| `dragon-q8b-qnn` (recommended) | `dragon-q8b-qnn`: downloads Qualcomm's AI Runtime (QAIRT/QNN) from Qualcomm after you accept its licence, verifies and installs it, validates NPU access (HTP v68) and keeps the SDK up to date. The RPM does not contain the SDK. |
| `dragon-q8b-edk2` (recommended) | Radxa's EDK2 (UEFI) firmware images and `dragon-q8b-edk2-update`, which updates the boot firmware in the SPI NOR from the running system, with backup, read-back verification and restore. No EDL mode or second computer is needed. Installing it writes nothing. |
| `edl-ng` (dependency of `dragon-q8b-edk2`) | The Qualcomm EDL/Firehose tool, built from source. The firmware updater uses it; it also works by hand. |

What the packages take from Radxa OS and how each part was ported is in
[docs/radxa-os-porting.md](docs/radxa-os-porting.md).

## Install

### Before you start

- Fedora 45 (aarch64) is already installed and running on the board. These
  packages add board support to an installed system; they are not an
  installer image.
- Secure Boot is off, or you sign kernels with a key of your own. The COPR
  kernel is not signed.
- UEFI Device Tree Loading and Device Tree Auto Fixup are enabled in the
  firmware setup. Both are the defaults.

### From COPR

```shell
sudo dnf copr enable gjpin/dragon-q8b
sudo dnf install dragon-q8b-support
sudo reboot
```

If dnf does not know the `copr` command, install it first with
`sudo dnf install dnf5-plugins`.

The Q8B kernel becomes the default boot entry, as any newly installed Fedora
kernel does, and the kernels you had stay in the boot menu. Add
`--setopt=install_weak_deps=False` to the install command to leave out the
recommended packages (QNN, the firmware updater, diagnostic tools).

### From a checkout of this repository

**With the bootstrap script.** It installs the same packages from the COPR,
after checking that it runs on a Dragon Q8B with the right Fedora release and
that Secure Boot is off:

```shell
git clone https://github.com/gjpin/fedora-dragon-q8b.git
cd fedora-dragon-q8b
sudo ./scripts/bootstrap-fedora-dragon-q8b.sh --copr gjpin/dragon-q8b --trial-boot
```

With `--trial-boot` only the next boot uses the Q8B kernel. If the board does
not come up, a power cycle returns to the kernel that works today; when it
does, make the Q8B kernel the default with the `grubby --set-default` command
the script prints. Without the option the Q8B kernel becomes the default
right away.

The script installs without weak dependencies, so `dragon-q8b-qnn` and
`dragon-q8b-edk2` are left out; add them with `dnf install`. It enables the
board's services and regenerates the initramfs of the Q8B kernels. It does
not flash SPI/UEFI firmware, remove old kernels, perform a full system
upgrade, or reboot. Use `--force` only for packaging tests.

**By building the packages yourself.** Everything except the kernel builds in
a few minutes on Fedora 45, the board itself included. The large source
archives are in Git LFS:

```shell
sudo dnf install git git-lfs rpm-build rpmdevtools systemd-rpm-macros \
  dtc gcc kernel-devel patch dotnet-sdk-10.0
git lfs install && git lfs pull
./scripts/build-srpms.sh \
  --output build/srpms \
  --binary-output build/rpms \
  --packages "dragon-q8b-firmware dragon-q8b-boot dragon-q8b-overlays dragon-q8b-alsa-ucm dragon-q8b-fastrpc edl-ng dragon-q8b-edk2 dragon-q8b-qnn dragon-q8b-support"
sudo dnf install build/rpms/*.rpm
```

The kernel and `dragon-q8b-kernel` still come from the COPR in that case, so
keep it enabled. Locally built packages get a higher release than the COPR
builds, and dnf keeps them until you run `sudo dnf distro-sync` for them. To
build the kernel as well and publish everything in a COPR project of your
own, follow [docs/fresh-start.md](docs/fresh-start.md).

### After the first boot

```shell
uname -r                                  # the release contains ".q8b."
sudo dragon-q8b-overlay enable no-ufs     # boards without a UFS module; then reboot
sudo ./scripts/validate-runtime.sh        # from a checkout: checks the running board
```

## Updates

```shell
sudo dnf upgrade
```

A normal upgrade is all it takes. New Q8B kernels arrive through the COPR,
and stock Fedora kernels stay installed as fallback entries without becoming
the default. If dnf stops with an error about the protected package
`dragon-q8b-kernel`, the board is running a stock kernel: boot the Q8B kernel
and upgrade again. [docs/kernel-and-boot.md](docs/kernel-and-boot.md) explains
the mechanisms and how to remove the bundle.

Upstream changes do not reach the COPR by themselves. A nightly job proposes
them as a pull request, and they are published when a maintainer merges it
([docs/maintenance.md](docs/maintenance.md)).

<a id="spi-nor--edk2-firmware-updates"></a>

## Firmware updates

`dnf upgrade` updates the firmware that Linux loads. The boot firmware in the
SPI NOR (Radxa's EDK2) is never written automatically; you update it yourself
with `dragon-q8b-edk2-update`. Both procedures, including backup, restore and
recovery, are in [docs/firmware-updates.md](docs/firmware-updates.md).

## Board tools

| Command | Purpose | More |
| --- | --- | --- |
| `dragon-q8b-overlay enable\|disable\|list` | Device tree overlays for the expansion header, FPC PCIe, `no-ufs` and USB-C device mode (`usb-otg`) | [docs/hardware.md](docs/hardware.md#device-tree-overlays) |
| `dragon-q8b-thermal` | Show thermal zones, choose the thermal governor | [docs/hardware.md](docs/hardware.md#fan-and-thermal-governor) |
| `dragon-q8b-qnn license\|install\|verify\|exec\|status` | Qualcomm QAIRT/QNN SDK for the NPU | [docs/qnn.md](docs/qnn.md) |
| `dragon-q8b-edk2-update status\|update_spinor\|backup_spinor\|restore_spinor` | SPI NOR / EDK2 firmware | [docs/firmware-updates.md](docs/firmware-updates.md) |
| `scripts/validate-runtime.sh` | Check a running board after an install or update | [docs/hardware.md](docs/hardware.md#validating-a-board) |

## Documentation

| Document | Contents |
| --- | --- |
| [docs/hardware.md](docs/hardware.md) | UFS and USB-C, overlays, Ethernet, Wi-Fi and Bluetooth, audio, fan and thermal governor, validating a board |
| [docs/kernel-and-boot.md](docs/kernel-and-boot.md) | The Q8B kernel, trial boot, stock kernels and `dnf upgrade`, how the device tree is loaded, kernel command line |
| [docs/firmware-updates.md](docs/firmware-updates.md) | Firmware packages, the SPI NOR / EDK2 updater, backup, restore and recovery |
| [docs/qnn.md](docs/qnn.md) | Installing and using the Qualcomm QAIRT/QNN SDK |
| [docs/qnn-soc-id.md](docs/qnn-soc-id.md) | Why QNN is shown the SA8295P's soc_id and 4 MB of VTCM: measurements, trade-offs, fallback |
| [docs/fresh-start.md](docs/fresh-start.md) | Building the packages from source and publishing them in a COPR project of your own |
| [docs/maintenance.md](docs/maintenance.md) | Nightly refresh, the kernel gate, the Armbian patch queue, CI, publishing, the QEMU end-to-end test |
| [docs/radxa-os-porting.md](docs/radxa-os-porting.md) | What is taken from Radxa OS and how it maps to Fedora packages |
| [vendor/README.md](vendor/README.md) | The vendored inputs and where each comes from |

## Licensing of the firmware

`dragon-q8b-firmware` and `dragon-q8b-edk2` contain Qualcomm binaries copied
from Radxa's repositories. Those repositories declare GPL-3.0-or-later for all
of their files and carry no separate licence from Qualcomm for the binaries.
The packages ship Radxa's statements unchanged, together with a notice
explaining this, under `/usr/share/licenses/`. Whether that is a sufficient
basis for redistributing the binaries is for Radxa and Qualcomm to say.

The QAIRT SDK is not redistributed at all: `dragon-q8b-qnn` downloads it from
Qualcomm on your board after you accept Qualcomm's licence.
