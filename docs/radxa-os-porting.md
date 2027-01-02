# Dragon Q8B porting basis

This project treats Radxa OS as the reference for what the board must do, and
takes the kernel side (patches and the board device tree) from Armbian's
mainline-based `sc8280xp-<major>.<minor>` queue (matching the Fedora kernel
series), which is what applies to a Fedora kernel. Firmware, overlays and ALSA
UCM come from Radxa.

## What is taken from Radxa OS

Radxa documents the Dragon Q8B as a Qualcomm SC8280XP / Snapdragon 8cx Gen 3
board. Its relevant platform contract is:

| Area | Radxa OS basis | Fedora implementation |
| --- | --- | --- |
| Boot | UEFI/systemd-boot flow and board-specific DTB | Fedora kernel DTB plus `dragon-q8b-boot` (append-only `clk_ignore_unused` in BLS entries, `/etc/kernel/cmdline` and `GRUB_CMDLINE_LINUX`; kernel-install `fdtoverlay` merge; BLS `devicetree`; a `96-` kernel-install plugin that keeps a Q8B kernel as the default entry) |
| Base DT | `sc8280xp-radxa-dragon-q8b.dts` from Radxa's kernel | Armbian's mainline-style `sc8280xp-radxa-dragon-q8b.dts` from the same pinned queue as the drivers. Radxa's vendor-kernel DTS describes the TC956x Ethernet ports and the M.2 UART in a shape the mainline-based drivers do not bind to, so it is not used |
| Remote processors | SC8280XP ADSP/CDSP/SLPI/VSS/TrustZone hand-off | Radxa firmware package plus Fedora `qcom-firmware`, with the required files copied into initramfs |
| Audio | WCD9385 SoundWire codec and Radxa UCM profiles | Fedora kernel SoundWire/SC8280XP support, Q8B UCM files under `/usr/share/alsa/ucm2`, found through `conf.d/sc8280xp/<sound card long name>.conf` (packaged aliases plus a runtime link for the actual DMI-derived name). Fedora's SoC `sc8280xp.conf` is not replaced. |
| Display/media | Adreno display pipeline, DP/HDMI bridge, Iris/VPU firmware | DRM/MSM, DP, bridge, Iris/Venus configuration and firmware |
| Storage | UFS, NVMe, and microSD | Fedora UFS, PCIe, MMC, and storage drivers built into or shipped by the kernel |
| Ethernet | QPS615/TC9564 PCIe switch and two 2.5GbE ports | Q8B DT plus TC956X, XPCS, stmmac, and QCA808x changes from the pinned queue |
| Expansion | Q8B GPIO/I²C/SPI/UART muxes and PCIe FPC | Radxa overlays plus local FPC PCIe overlay, a local `no-ufs` overlay for boards without a UFS module, and a local `usb-otg` overlay for USB device mode on the USB-C ports; enable with `dragon-q8b-overlay` |
| Wi-Fi/Bluetooth | Qualcomm radio firmware and M.2 E-key controller setup (no modem/`rmtfs`) | Fedora firmware and `bluez`. The device tree enables the E-key PCIe lane and leaves its UART disabled, so Bluetooth needs a card that attaches it over USB. `dragon-q8b-bt.service` gives a controller without an address a deterministic locally-administered one and leaves factory addresses alone |
| NPU / FastRPC | Hexagon DSP FastRPC runtime | Fedora's `fastrpc` and `fastrpc-services` plus the `dragon-q8b-fastrpc` board entry in `/usr/share/hexagon-dsp/conf.d`, which points programs and the `adsprpcd`/`cdsprpcd` services at the DSP libraries; upstream udev 0640 + group `fastrpc` |
| AI Acceleration | Qualcomm QAIRT/QNN SDK | `dragon-q8b-qnn` (Recommends) downloads the checksum-pinned Software Center Community Edition after explicit license acceptance and validates the SC8280XP HTP v68 backend |
| Thermal & Cooling | `rsetup` thermal governor modes (`step_wise`, `power_allocator`) | Active cooling (Heatsink 6845B fan) managed autonomously by ADSP firmware (`qcadsp8280.mbn`). Fedora's kernel builds `step_wise` (its default), `fair_share` and `user_space` but not `power_allocator`, so the default stays `step_wise`; `dragon-q8b-thermal` selects any governor the running kernel offers, applied by a oneshot service and a udev rule for late thermal zones. |

RadxaOS updates the SPI NOR firmware with the `edk2-radxa-dragon-q8b` package
and `edl-ng`. Here that is the `dragon-q8b-edk2` package: the
firmware images come from the pinned `edk2-qualcomm` release, the write
routine is `write_uboot_platform_mtd()` from Armbian's
`extensions/radxa-edk2-spinor.sh` at the pinned `ARMBIAN_REF`, and `edl-ng` is
built from source in this repository with vendored NuGet dependencies that
`scripts/validate-vendor.sh` checks against edl-ng's own `deps.json`. Unlike
Radxa's `setup.sh`, which erases the whole NOR first, the Armbian routine only
rewrites the partitions that have an image, so UEFI variables survive an
update. Updating in-band requires a booted Q8B kernel with
`CONFIG_MTD_QCOM_SCM_STORAGE`; a board that no longer boots must be flashed
externally with a Firehose programmer.

Radxa's OS build is product/SoC oriented: it combines a board kernel, a
firmware package, overlays, ALSA UCM, FastRPC runtime, and a UEFI boot configuration. Fedora
therefore keeps those concerns in separate RPMs and uses a meta-package to
install the tested set together. Ubuntu `.deb` packages are not installed on
Fedora; Radxa ALSA UCM is vendored from the git tag tarball (with submodule)
and only the Q8B profiles plus the conf.d lookup files are packaged.

## Kernel refresh flow

1. `refresh-vendor.sh` resolves the latest Radxa firmware, overlay and ALSA
   UCM refs, the newest kernel Fedora has released as a stable update for
   Fedora 45 (from Bodhi, with the dist-git commit Koji built it from; never
   an older build than the current pin), and the last Armbian commit that
   touched `patch/kernel/archive/sc8280xp-<major>.<minor>` for that kernel
   series. The Armbian queue is every patch in that directory
   except `config/armbian-sc8280xp-edge-patches.exclude`, and it includes
   Armbian's Q8B board DTS series. Every value taken from upstream is checked
   against a strict pattern before it is written to a file that scripts
   source. The workflow never commits to `main`: a refresh goes to the
   branch `bot/vendor-refresh` with a pull request, and merging it publishes.
   Before that it runs `scripts/ci-checks.sh`, which builds every support
   package from the refreshed tree; if that fails, no pull request is opened.
2. If any kernel input changed, the vendor workflow runs
   `verify-kernel-build.sh --compile` (steps 3-5 below, a Q8B DTB compile with
   content checks, an apply test of every packaged overlay, and a compile of
   the patched sources with Fedora's aarch64 config). Only a passing candidate
   is part of the `bot/vendor-refresh` pull request; a failing one goes to
   the `bot/kernel-refresh` pull request and the rest is refreshed with
   `--hold-kernel`, so firmware/overlay/ALSA/QAIRT updates are not blocked.
   Fixes pushed to either branch are not overwritten by later nightly runs,
   and a failure to reach Fedora's sources only postpones the kernel refresh.
3. `prepare-kernel-source.sh` checks out the pinned Fedora kernel dist-git
   commit, verifies the local Armbian SC8280XP queue (substituting reviewed
   rebases from `config/armbian-sc8280xp-edge-overrides/` when the upstream
   checksum matches), and declares the result as Fedora `Patch3003`.
   `check-armbian-queue.sh --require-q8b-dts` requires the queue to create the
   Q8B DTS; `check-patch-redundancy.sh` adds the Makefile line that builds the
   DTB with overlay symbols.
4. `check-patch-redundancy.sh` prepares an unmodified Fedora source tree,
   applies Fedora's own kernel patch, and checks each Armbian patch in both
   directions. It stops on patches that are partially upstream or otherwise
   require semantic review. The repository's own patches in
   `config/kernel-patches/` (device-tree fixes Armbian does not carry yet)
   are checked the same way after the queue.
5. The Fedora kernel config fragment enables the board's Qualcomm remoteproc,
   PCIe/UFS/MMC, SoundWire/audio, DRM/display, Iris/VPU, networking, GPIO,
   serial, I²C, and SPI paths.
6. Pull-request CI builds source RPMs in Fedora 45 from the pinned Fedora
   kernel source plus the vendored Radxa/Armbian inputs. Path-filtered
   pushes to `main` (including merged pull requests, which is how a
   vendor refresh lands) and a manual `workflow_dispatch` also run QEMU E2E and
   then publish the affected packages to COPR. The kernel build ID and support-package release include the
   workflow run and attempt numbers, so rebuilt content cannot collide with an
   older COPR NVR.
7. A maintainer must still validate the physical board. Board-owned kernel
   arguments such as `clk_ignore_unused` are appended to Fedora's existing
   command line.

The queue is deliberately applied after Fedora's own kernel patch. A Fedora
kernel refresh that conflicts with the Q8B queue is held back for review; it
is not silently rebased or partially applied.

## QAIRT/QNN licensing

QAIRT Community Edition is the original Qualcomm distribution containing QNN,
SNPE, and Genie. Its AI Stack license permits application-incorporated object
code but prohibits standalone SDK redistribution. Consequently COPR ships only
the MIT-licensed `dragon-q8b-qnn` integration. The user reviews the license once
and downloads the checksum-pinned SDK from Qualcomm Software Center with
`dragon-q8b-qnn install --accept-license`. Vendor refresh follows the Software
Center catalog (not Yocto or Radxa docs, which can lag). After that first
accept, RPM pin updates install silently while `LICENSE.pdf` is unchanged.

## References

- [Radxa Dragon Q8B documentation](https://docs.radxa.com/en/dragon/q8b)
- [Radxa OS build system](https://docs.radxa.com/en/dragon/q6a/low-level-dev/build-system/radxa-os)
- [Radxa kernel package](https://github.com/radxa-pkg/linux-qcom)
- [Radxa firmware package](https://github.com/radxa-pkg/radxa-firmware)
- [Radxa overlays package](https://github.com/radxa-pkg/radxa-overlays)
- [Radxa QAIRT installation](https://docs.radxa.com/en/dragon/q8b/app-dev/npu-dev/qairt-install)
- [Radxa FastRPC setup](https://docs.radxa.com/en/dragon/q8b/app-dev/npu-dev/fastrpc-setup)
- [Qualcomm AI Engine Direct SDK](https://www.qualcomm.com/developer/software/qualcomm-ai-engine-direct-sdk)
- [Armbian Dragon Q8B board configuration](https://github.com/armbian/build/blob/main/config/boards/radxa-dragon-q8b.conf)
