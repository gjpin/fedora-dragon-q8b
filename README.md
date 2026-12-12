# Fedora Dragon Q8B

Fedora support and bootstrap tooling for the Radxa Dragon Q8B (Qualcomm
SC8280XP / Snapdragon 8cx Gen 3).

This project builds a Fedora kernel from Fedora's kernel source, carries the
Q8B/SC8280XP board patch series, packages Radxa's supplemental firmware, and
publishes every custom RPM through COPR. The kernel patches and the Q8B board
device tree both come from Armbian's pinned `sc8280xp-edge` queue, because the
drivers in that queue (for example the TC956x Ethernet stack) are written
against that device tree. Radxa supplies the firmware, the expansion-header
overlays, and the ALSA UCM profiles.

> **UFS is not supported.** No UFS module has been tested with these
> packages. The device tree still enables the UFS slot, and with the slot
> empty the second USB-C port fails on most boots. On a board without a UFS
> module, run `sudo dragon-q8b-overlay enable no-ufs` once and reboot. The
> paragraph on the UFS slot further down has the details.

## Install on a Dragon Q8B

Create the COPR project, enable an aarch64 Fedora chroot, and put
the owner name in the `COPR_OWNER` environment variable. Then run:

```shell
sudo COPR_OWNER=your-copr-user \
  ./scripts/bootstrap-fedora-dragon-q8b.sh
```

The script installs these Fedora packages:

```text
qrtr tqftpserv bluez alsa-ucm qcom-firmware
```

It also installs `dragon-q8b-support` from COPR, which pulls in the custom
kernel, firmware, boot/initramfs integration, overlays, and Q8B ALSA UCM
overlay. It does not flash SPI/UEFI firmware, remove old kernels, perform a
full system upgrade, or reboot automatically.

Like any newly installed Fedora kernel, the Dragon Q8B kernel becomes the
default boot entry. To try it once without changing the default, add
`--trial-boot`: only the next boot uses the Q8B kernel, and if the board does
not come up, a power cycle returns to the kernel that works today. When it
does come up, make it the default with the `grubby --set-default` command the
script prints.

Use `--force` only for packaging tests. A real board should identify itself as
`radxa,dragon-q8b` in the device tree and run aarch64 Fedora.

### Kernels and `dnf upgrade`

Stock Fedora kernels stay installed as fallback boot entries, but they do not
ship the Q8B device tree. Three mechanisms keep a routine `dnf upgrade` from
moving the board onto one:

- The Q8B kernel's release carries the build id `q8b` (for example
  `7.3.8-300.q8b.98.1.fc45`), which rpm ranks above the stock kernel of the
  same version (`7.3.8-300.fc45`). dnf therefore takes the Q8B build and does
  not install the stock kernel of that version next to it. A stock kernel is
  still installed when Fedora releases a newer version before its Q8B rebuild
  is in COPR, which normally takes a day.
- `96-dragon-q8b.install` runs after Fedora has made a newly installed kernel
  the default. If that kernel has no Q8B device tree and the previous default
  was a Q8B kernel, the previous default is restored. A default that was
  already a stock kernel is left alone.
- `dragon-q8b-kernel` is listed in `/etc/dnf/protected.d`. dnf keeps three
  kernels and never removes the running one. If the board runs a stock kernel
  while newer kernels arrive, the Q8B kernel can fall out of that limit, and
  removing it would also remove `dragon-q8b-kernel` and `dragon-q8b-support`.
  With the protection dnf stops with an error naming the protected package
  instead. Boot the Q8B kernel and upgrade again, or skip kernels for that
  run with `sudo dnf upgrade --exclude='kernel*'`. To uninstall the support
  bundle, empty `/etc/dnf/protected.d/dragon-q8b-kernel.conf` first
  (`sudo truncate -s 0 /etc/dnf/protected.d/dragon-q8b-kernel.conf`).

Kernels published before December 2026 used the build id `dragonq8b`, which
ranks below `fc`; they are replaced by the first `q8b` build.

### SPI NOR / EDK2 firmware updates

The `dragon-q8b-edk2` package ships Radxa's prebuilt EDK II images for
SC8280XP in `/usr/lib/edk2/radxa/sc8280xp` (also reachable through the
`radxa-dragon-q8b` symlink) and the `dragon-q8b-edk2-update` command, which
writes them to the board's SPI NOR from the running system. `dragon-q8b-support`
recommends it, so DNF installs it with the support package unless weak
dependencies are turned off, as the bootstrap script does; it can be removed
again. Installing or upgrading it never writes firmware: that only happens
when you run `update_spinor` or `restore_spinor`.

```shell
sudo dnf install dragon-q8b-edk2        # also installs edl-ng and the .NET runtime
sudo dragon-q8b-edk2-update status      # read-only: packaged images vs. the NOR
sudo dragon-q8b-edk2-update update_spinor
sudo dragon-q8b-edk2-update backup_spinor /root/spinor-my-backup.bin
sudo dragon-q8b-edk2-update restore_spinor /root/spinor-my-backup.bin
```

There is no firmware file to download and no device name to pass. The NOR
belongs to TrustZone and is reached through the `qcom_scm_storage` MTD device,
which the Q8B kernel provides (`CONFIG_MTD_QCOM_SCM_STORAGE`); it is found by
that name, not by a fixed `/dev/mtdN`.

`update_spinor` uses the routine from Armbian's `radxa-edk2-spinor` extension
unchanged. It

- only runs on a Radxa Dragon Q8B (other Qualcomm boards can have a
  `qcom_scm_storage` device too, and these images would leave them unbootable),
- does not replace a newer firmware: the images come from Radxa's
  [`edk2-qualcomm`](https://github.com/radxa-pkg/edk2-qualcomm) package, which
  can be behind the builds on
  [Radxa's download page](https://docs.radxa.com/en/dragon/q8b/download), so a
  board may already be ahead of this package. The build time in the XBL image
  decides; `update_spinor --allow-downgrade` writes the older firmware anyway,
- saves the current NOR to `/var/backups/spinor-<timestamp>.bin` first (32 MiB
  per update, readable by root only),
- writes the boot chain images with `edl-ng` from a scratch copy and reads each
  one back; partitions without an image, among them the UEFI variable store
  and the board's provisioning data, are not touched,
- ignores a lost terminal, Ctrl-C and `SIGTERM` while it writes, so a dropped
  SSH session cannot stop it half way, and appends its output to
  `/var/log/dragon-q8b-edk2-update.log`.

Writing takes about a minute. The new firmware is used from the next boot.
`status` prints when the packaged firmware and the one in the NOR were built
and exits with 0 when the NOR already holds the packaged images, with 2 when
at least one differs, and with 3 when they differ and the NOR holds the newer
firmware.

If the update fails, **do not reboot or power off**. The board keeps running
the firmware it booted with, so run `update_spinor` again; it starts over. If
it keeps failing, or the new firmware boots but misbehaves,
`restore_spinor <backup>` undoes the update from the running system. It takes
only a full dump of this NOR with the same partition layout, writes every
partition an update writes (and both partition tables) back from it with the
same protection against a lost terminal, and reads them back. TrustZone
refuses writes to the partitions it keeps for itself, so those, the UEFI
variables among them, stay as they are; a dump cannot be written back in one
piece from the running system.

A board that no longer boots cannot be repaired from its own system. It has to
be flashed from another computer in EDL mode with the `prog_firehose_*.elf`
programmer from the same firmware directory, as described in
[Radxa's SPI firmware guide](https://docs.radxa.com/en/dragon/q8b/low-level-dev/spi-fw).
Keep a copy of a backup, or of the firmware directory, off the board for that
case. The bootstrap script and a normal `dnf upgrade` never flash firmware.

## COPR and GitHub Actions

The scheduled refresh workflow checks Radxa firmware, overlays, ALSA
UCM, Armbian `sc8280xp-edge`, and the Fedora 45 kernel. When one changes, it
updates the pins on the branch `bot/vendor-refresh` and opens a pull request.
It never commits to `main`, and nothing is published until a maintainer
merges that pull request. The merge is the push to `main` that starts the
build workflow: it builds SRPMs, executes QEMU E2E against locally built
RPMs, and, if the tests pass, submits the SRPMs to COPR (`dragon-q8b`).

Merge when a board that installs from the COPR may reboot into the result:
nothing in the refresh or the build runs on hardware. The pull request lists
the changed pins, the packages a merge rebuilds and what the refresh run
checked. GitHub does not start the pull-request checks for a pull request
that a workflow opened; close and reopen it to run them. While the pull
request is open, later nightly runs replace the branch with the newest
upstream state, unless it has a commit from a maintainer, and skip a state
the branch already holds.

The kernel pin follows the newest kernel that Fedora has released as a stable
update (Bodhi), at the dist-git commit Koji built it from. Builds that are
still in `updates-testing` are not picked up, and the pin never moves back to
an older build.

Before the pull request is opened, the refresh runs `scripts/ci-checks.sh` on
the refreshed tree: ShellCheck, the vendored-input checks, the helper scripts'
tests, and a source and binary build of every support package. If an upstream
change breaks one of them (a renamed Radxa patch, a moved firmware file), the
run fails and no pull request is opened until the packaging is adapted.

New kernel inputs (a Fedora kernel update or a changed Armbian queue) must
first pass `scripts/verify-kernel-build.sh --compile`: every queued patch
applies, Fedora's `%prep` accepts `config/kernel-local`, the Q8B DTB compiles
and has what the packages and drivers rely on, every packaged overlay applies
to it, and the patched sources compile with Fedora's aarch64 config. A
candidate that fails is pushed to the `bot/kernel-refresh` branch with a pull
request of its own, and the `bot/vendor-refresh` pull request then carries
only the non-kernel updates. For these pull requests to be opened, allow
GitHub Actions to create pull requests in the repository settings.

To unblock a candidate, push fixes to `bot/kernel-refresh` and merge the pull
request. The nightly job replaces that branch only while it holds nothing but
its own commits, so pushed fixes are not overwritten. If Fedora's sources
cannot be downloaded, the kernel pins are simply kept for that night and no
pull request is opened.

The Armbian queue is every patch in Armbian's `sc8280xp-edge` directory except
those in `config/armbian-sc8280xp-edge-patches.exclude` (other boards and
build-system tweaks). To drop a patch, add it to that file and run
`scripts/apply-armbian-excludes.sh`, which updates the patch list, the
checksum manifests and the lock without network access. A patch that needs a
reviewed rebase onto Fedora's tree lives in
`config/armbian-sc8280xp-edge-overrides/` and is used only while the upstream
patch still has the checksum recorded in
`config/armbian-sc8280xp-edge-overrides.sha256`.

Large Radxa source archives use Git LFS. After cloning, run `git lfs install`
and `git lfs pull` before building locally. The build uses the vendored
Radxa/Armbian inputs, while Fedora supplies the pinned kernel dist-git source,
toolchain, and base RPM dependencies.

Configure these repository secrets before scheduled publishing:

- `COPR_OWNER`: COPR user or group that owns the project.
- `COPR_CONFIG`: the complete `~/.config/copr` file contents for `copr-cli`.

Path-filtered pushes and pull requests build and validate source RPMs in a
Fedora container. Pushes to `main` also run QEMU E2E and then publish the
affected packages to COPR, so merging a pull request (a vendor refresh or a
reviewed kernel refresh) publishes it. A maintainer running **Build and
publish Fedora Dragon Q8B packages** publishes the same way; pull requests
never do. Only the packages whose inputs changed are rebuilt: a firmware-only
refresh does not ship a new kernel. QEMU is not a substitute for hardware.

There is no modem/`rmtfs` stack. Wi-Fi and Bluetooth use the M.2 E-key slot.
The device tree enables the slot's PCIe lane (Wi-Fi) and leaves its UART
disabled, so Bluetooth works for cards that attach it over USB, not for
UART-only Bluetooth. `dragon-q8b-bt.service` gives a controller that has no
address of its own a stable one and never changes a factory address.
The optional Heatsink 6845B PWM fan is controlled autonomously by firmware
running on the Qualcomm Hexagon ADSP (`remoteproc_adsp`, `qcadsp8280.mbn`). When
Linux loads the ADSP firmware, fan speed is regulated automatically based on
system load and temperature telemetry. If ADSP firmware is not loaded, the fan
spins at full speed as a hardware fail-safe. No Device Tree overlay or Linux
`pwm-fan` driver is required.
The device tree enables the UFS slot so that a fitted module works. On a
board without one the UFS probe fails on every boot
(`ufshcd-qcom 1d84000.ufshc: link startup failed`), and whenever that happens
before the second USB-C port's controller has started, which is most boots,
that port stays dead until the next boot (`phy initialization timed-out` or
`xhci-hcd ... can't setup: -110`). Boards without a UFS module should
therefore turn the slot off: run `sudo dragon-q8b-overlay enable no-ufs` and
reboot. Disable the overlay again before fitting a UFS module.
`scripts/validate-runtime.sh` points this out when it finds the port down.
The thermal governor stays `step_wise`, the default of Fedora's kernel, which
does not build Radxa OS's `power_allocator`; `dragon-q8b-thermal` can select
any governor the running kernel offers.
Board-owned kernel arguments such as `clk_ignore_unused` are appended to
Fedora's existing command line: to every boot entry, to an existing
`/etc/kernel/cmdline`, and to `GRUB_CMDLINE_LINUX` in `/etc/default/grub` so
that `grub2-mkconfig` keeps them.

The Q8B kernel boots with the board DTB from this queue, which
`dragon-q8b-boot` installs as `/boot/dtb-<version>/` and names in the
`devicetree` line of the kernel's boot entry. Two details make that work on
Radxa's UEFI with Fedora's GRUB:

- Fedora's GRUB stops reading a boot entry at its first blank line, and
  kernel-install ends entries with one, so the `devicetree` line goes right
  after the `initrd` line. Below the blank line GRUB ignores it and the kernel
  gets the firmware's built-in DT (`/chosen/radxa,dtb-builtin`).
- With UEFI Device Tree Loading and Device Tree Auto Fixup enabled (the
  defaults, and what Radxa's Fedora guide uses), the firmware rewrites the DTB
  GRUB installs with its Third-party OS Compatibility workarounds: it adds the
  `lenovo,thinkpad-x13s` compatible, shrinks the PCIe windows and deletes the
  QPS615 nodes the onboard Ethernet needs. It skips a DTB whose `/chosen`
  already has `radxa,dtb-fixup-applied`, so the installed Q8B DTB carries that
  marker. Keep both UEFI settings enabled: stock fallback kernels have no
  `devicetree` line and boot on the firmware's DT with its workarounds.

`scripts/validate-runtime.sh` checks that the running device tree is the
installed Q8B DTB, not the firmware's.

## QEMU End-to-End Testing

You can run the full QEMU aarch64 E2E validation test locally against a COPR repository or a local directory of RPM packages:

```shell
# Test against a COPR project
./scripts/test-e2e-qemu.sh --copr your-copr-user/dragon-q8b

# Or test against locally built RPMs
./scripts/test-e2e-qemu.sh --rpm-dir build/rpms
```

To run only the E2E tests against already-published packages in GitHub Actions without rebuilding:
- Go to the **Actions** tab in GitHub, select **Fedora Dragon Q8B QEMU E2E Validation**, and click **Run workflow**.
- Or trigger it from the CLI with GitHub CLI:
  ```shell
  gh workflow run test-e2e.yml -f copr_project=dragon-q8b
  ```

The runner automatically selects native hardware acceleration (`-accel hvf` on macOS Apple Silicon, `-accel kvm` on Linux with KVM, or `-accel tcg` for software emulation). It downloads the Fedora aarch64 Cloud image through Fedora's mirrors and verifies it against the SHA-256 in the `CHECKSUM` file on Fedora's own server, boots it with UEFI firmware, and installs the Dragon Q8B support bundle. Against a COPR the whole bundle has to install, kernel included, as it would on a board. Against local RPMs, which come without a kernel build, every dependency of `dragon-q8b-support` except the kernel pin has to resolve. It then validates:

- **Firmware & DSP runtime**: Radxa supplemental CDSP, ADSP and QUPv3 blobs and DSP runtime libraries; the VPU blob comes from Fedora's `qcom-firmware`.
- **Kernel & DTB**: Dragon Q8B DTB decompilation, compatible matching, SoundWire/WCD9385 codec, remoteproc SoC definitions.
- **Device Tree Overlays**: Validates syntax and fragments for all expansion and PCIe overlays.
- **Boot & Dracut Initramfs Policy**: Validates Qualcomm drivers and firmware inclusion in dracut initramfs and tests `/usr/libexec/dragon-q8b-refresh-boot`.
- **Bluetooth Service**: Validates deterministic locally-administered MAC generation and systemd service.
- **FastRPC Runtime**: Validates `libcdsprpc.so`, `libadsprpc.so`, upstream `60-fastrpc.rules` (0640 + group `fastrpc`), and the board entry in `/usr/share/hexagon-dsp/conf.d` that tells Fedora's FastRPC (programs and the `adsprpcd`/`cdsprpcd` services alike) where the Q8B DSP libraries are. FastRPC comes from Fedora's `fastrpc` and `fastrpc-services`; `dsp_check` is optional (not shipped by Fedora's fastrpc).
- **QNN / QAIRT Integration**: Optional `dragon-q8b-qnn` Recommends. When installed, validates the checksum-pinned Qualcomm Software Center Community Edition metadata, installer CLI, license disclosure, and profile configuration, and that the SDK is not on the system-wide library path. The first install requires `--accept-license`. Later `dnf update` refreshes the SDK silently when the bundled license PDF is unchanged. Hardware validation runs after the SDK is installed on a physical Q8B.
- **ALSA UCM Profiles**: Validates Dragon Q8B UCM2 profiles under `/usr/share/alsa/ucm2` (the only tree alsa-lib reads), the conf.d aliases for the likely sound card long names, and the helper that links the profile to the actual long name. Fedora's SoC `sc8280xp.conf` is not replaced.
- **Thermal Management**: Validates `dragon-q8b-thermal`, the `step_wise` default, the udev rule for late thermal zones, and thermal configuration persistence.

## Local Fedora build

Packaging or spec changes are not complete until this Fedora SRPM sequence
succeeds. CI enforces the same gate; COPR only publishes after it.

The quick checks that CI runs first (ShellCheck, vendored inputs, specs, the
helper scripts' tests, and a build of every support package) are in
`scripts/ci-checks.sh`. Run it directly on Fedora, or on any host with Docker
or Podman through `scripts/ci-smoke.sh`.

Run these commands in Fedora or a Fedora container with `fedpkg`,
`rpm-build`, `rpmdevtools`, `kernel-rpm-macros`, `python3-devel`, `make`,
`gcc`, `flex`, `bison`, `openssl`, `dtc`, and `ShellCheck` installed:

```shell
mkdir -p build/kernel build/srpms
git lfs pull
./scripts/validate-vendor.sh
./scripts/prepare-kernel-source.sh \
  --release 45 \
  --output build/kernel
./scripts/check-patch-redundancy.sh \
  --kernel-dir build/kernel/kernel \
  --patch-dir build/kernel/dragon-q8b-patches \
  --patch-list config/armbian-sc8280xp-edge-patches.list \
  --output build/kernel/patch-status.tsv
./scripts/build-srpms.sh \
  --release 45 \
  --source-dir build/kernel/kernel \
  --output build/srpms
./scripts/validate-srpms.sh build/srpms
```

Patches of this repository itself live in `config/kernel-patches/`. They are
applied after the Armbian queue, classified by the same step (reported as
`local/NAME`), and are for fixes to the board device tree that Armbian does
not carry yet; each should also be offered to Armbian.

The kernel build starts from Fedora's `kernel.spec`; it is not a Debian
kernel repackaging. CI uses `.q8b.<run>.<attempt>` for the kernel and a
matching unique release for every support RPM, so repeated builds cannot reuse
an older COPR NVR. See "Kernels and `dnf upgrade`" above for how stock Fedora
kernels are handled on the board.

To check the kernel inputs without a full kernel build (the same gate the
refresh workflow uses; `--compile` needs an aarch64 host and also
`openssl-devel`, `elfutils-libelf-devel`, `dwarves` and `perl-interpreter`):

```shell
./scripts/verify-kernel-build.sh --release 45 --work build/kernel-verify --compile
```

The gate does not link the kernel or run modpost; the COPR build is the first
full build.

The redundancy report tests each patch against the post-Fedora-patch source.
`FEDORA_PRESENT_EXACT` means Fedora already contains that exact change;
`REQUIRED` means the exact change is not present and still applies;
`COVERED_BY_Q8B_QUEUE` means an earlier Q8B patch already provides it; and
`REVIEW_REQUIRED` stops the build for manual semantic review. `REQUIRED` is a
repeatable patch-level result, not a guarantee that no semantically equivalent
code exists, so semantic reworks should be reviewed before promotion.

## Hardware validation

After a kernel or firmware refresh, validate on hardware:

```shell
sudo ./scripts/validate-runtime.sh
```

Also test boot from microSD/NVMe/UFS, both Ethernet ports, USB-C/HDMI/DP,
audio playback/capture, Wi-Fi/Bluetooth, GPIO/I²C/SPI/UART overlays, GPU/VPU,
thermals, reboot, and shutdown. QEMU and installroot checks in CI cannot
prove physical Q8B peripheral support.

The support bundle includes the `dragon-q8b-qnn` Fedora integration package.
Qualcomm's license prohibits standalone redistribution of the QAIRT SDK, so the
RPM does not contain the proprietary archive. Review the license once, then
install the checksum-pinned Community Edition from Qualcomm Software Center.
Later package updates follow the catalog and refresh the SDK when the license
PDF is unchanged. Radxa's docs and Yocto recipes may lag the catalog.

```shell
dragon-q8b-qnn license
sudo dragon-q8b-qnn install --accept-license
sudo dragon-q8b-qnn verify
```

The SDK's shared libraries are not put on the system-wide library path, where
they could shadow system libraries for every program. Run SDK programs through
the helper, which sets the library and DSP search paths for that program only,
or set `LD_LIBRARY_PATH` yourself for your own applications:

```shell
dragon-q8b-qnn exec qnn-net-run --backend libQnnHtp.so ...
```

When the package is updated and the new SDK cannot be downloaded, the
background refresh retries with a growing delay, up to twice a day.

`dragon-q8b-firmware` contains Qualcomm binaries copied from Radxa's firmware
repository. That repository declares GPL-3.0-or-later for all of its files and
carries no separate licence from Qualcomm for the binaries. The package ships
Radxa's statements unchanged, together with a notice explaining this, under
`/usr/share/licenses/dragon-q8b-firmware`. Whether that is a sufficient basis
for redistributing the binaries is for Radxa and Qualcomm to say.

The source-to-package mapping and Radxa OS compatibility basis are documented
in [docs/radxa-os-porting.md](docs/radxa-os-porting.md).
