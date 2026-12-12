# Fresh start

This guide takes a new checkout from source files to tested Fedora packages for
the Radxa Dragon Q8B.

The repository builds a Fedora kernel with the Q8B patch queue, then packages
the board-specific firmware, boot integration, device-tree overlays, ALSA UCM
configuration, and dependency meta-packages.

## 1. Clone and prepare the sources

Clone the repository and materialize the large source archives tracked by Git
LFS:

```shell
git clone https://github.com/gjpin/fedora-dragon-q8b.git
cd fedora-dragon-q8b
git lfs install
git lfs pull
```

The vendored inputs are pinned and checksummed. Validate them before building:

```shell
./scripts/validate-vendor.sh
```

## 2. Build the source RPMs

The build must run in Fedora or a Fedora container/VM. Native macOS does not
provide the Fedora RPM and kernel packaging tools required by this project.

Install the build dependencies in Fedora:

```shell
sudo dnf install \
  fedpkg fedora-packager rpm-build rpmdevtools kernel-rpm-macros \
  python3-devel make gcc flex bison openssl dtc ShellCheck
```

Prepare the build directories and Fedora kernel source:

```shell
mkdir -p build/kernel build/srpms
./scripts/prepare-kernel-source.sh \
  --release 45 \
  --output build/kernel
```

Check the downstream patch queue against Fedora's prepared kernel source:

```shell
./scripts/check-patch-redundancy.sh \
  --kernel-dir build/kernel/kernel \
  --patch-dir build/kernel/dragon-q8b-patches \
  --patch-list config/armbian-sc8280xp-edge-patches.list \
  --output build/kernel/patch-status.tsv
```

Build and validate the SRPMs. Packaging or spec changes are not complete until
this sequence succeeds; CI runs the same gate, and COPR only publishes after
it:

```shell
./scripts/build-srpms.sh \
  --release 45 \
  --source-dir build/kernel/kernel \
  --output build/srpms
./scripts/validate-srpms.sh build/srpms
```

The output contains nine SRPMs: the Fedora `kernel` rebuild, six board
components, and two dependency meta-packages.

## 3. COPR

COPR provides the build chroot and publishes the resulting RPM repository.

### Create the project

In the COPR web interface, create this project under your COPR username:

```text
<your-user>/dragon-q8b
```

Enable the `fedora-45-aarch64` chroot. Fedora 45 and aarch64 are intentional:
the Dragon Q8B is an ARM64 board and the repository is currently configured
for Fedora 45.

### Configure COPR authentication

Open the [COPR API page](https://copr.fedorainfracloud.org/api/), copy the
complete CLI configuration, and save it locally as:

```text
~/.config/copr
```

Protect the file because it contains an API token:

```shell
chmod 600 ~/.config/copr
copr whoami
```

Do not commit this file or paste its contents into an issue, pull request, or
chat.

### Submit locally

After the SRPM build completes, submit all packages with the repository's
dependency-aware helper:

```shell
./scripts/submit-copr-builds.sh \
  --project <your-user>/dragon-q8b \
  --chroot fedora-45-aarch64 \
  --srpm-dir build/srpms
```

The helper submits the kernel, firmware, boot, overlays, ALSA, FastRPC, edl-ng, EDK2, and QNN packages
first. It waits for those builds to finish before submitting
`dragon-q8b-kernel` and `dragon-q8b-support`.

COPR's [user documentation](https://docs.pagure.org/copr.copr/user_documentation.html)
also describes creating projects and submitting SRPMs with `copr-cli`.

### Publish with GitHub Actions

The included workflow is usually easier than building locally. In the GitHub
repository, add these Actions secrets under **Settings → Secrets and
variables → Actions**:

```text
COPR_OWNER  = your COPR username
COPR_CONFIG = complete contents of ~/.config/copr
```

Pushes to `main` that touch `config/`, `packaging/`, `scripts/`, `vendor/` or
the workflow itself build the affected packages, run QEMU E2E, and then
publish them to COPR. Merging a pull request is such a push, so merging
publishes. Pull requests themselves build and validate SRPMs and never
publish. You can also start a publish by hand via **Actions → Build and
publish Fedora Dragon Q8B packages → Run workflow**. The vendor refresh
workflow commits pin updates to `main` (the kernel pin follows Fedora's stable
updates and lands once it passes `scripts/verify-kernel-build.sh`) and starts
that same publish job.

The publish workflow builds in a Fedora 45 container, runs Fedora QEMU aarch64
E2E validation (`scripts/test-e2e-qemu.sh`) against locally built RPMs, then
submits the same SRPMs to `dragon-q8b`. QEMU is not a hardware substitute.

You can also run the QEMU E2E test locally:

```shell
./scripts/test-e2e-qemu.sh --copr <your-user>/dragon-q8b
```

## 4. Install on the Dragon Q8B

Enable the COPR repository and install the support bundle:

```shell
sudo dnf copr enable <your-user>/dragon-q8b
sudo dnf install dragon-q8b-support
```

Install the proprietary Qualcomm QAIRT/QNN SDK directly from Qualcomm after
reviewing and accepting its bundled license, then validate SC8280XP HTP v68.
The helper tracks Qualcomm Software Center Community Edition; after this first
accept, `dnf update dragon-q8b-qnn` refreshes the SDK when the license PDF is
unchanged. Radxa's Q8B page may still document an older pin.

```shell
dragon-q8b-qnn license
sudo dragon-q8b-qnn install --accept-license
sudo dragon-q8b-qnn verify
```

The COPR RPM contains only the installer and Fedora integration. It verifies a
pinned SHA-256 and does not redistribute the Qualcomm SDK.

The bundled bootstrap script performs the same setup after verifying that it
is running on the expected board:

```shell
sudo COPR_OWNER=<your-user> \
  ./scripts/bootstrap-fedora-dragon-q8b.sh \
  --copr <your-user>/dragon-q8b --trial-boot
```

`--trial-boot` keeps the current default boot entry and boots the Dragon Q8B
kernel only once, on the next reboot. If the board does not come up (keep a
serial console attached for the first boot), power-cycle it and it starts the
kernel that works today. When it does come up, make the Q8B kernel the default
with the `grubby --set-default` command the script prints. Without the option
the Q8B kernel becomes the default immediately, as any new Fedora kernel does.

After that, `dnf upgrade` keeps a Q8B kernel as the default when Fedora ships
a newer stock kernel, and dnf refuses to remove the Q8B kernel through its
kernel retention limit (see "Kernels and `dnf upgrade`" in the README).

Do not use `--force` on a real board unless you understand which hardware or
release checks it bypasses. The script does not flash SPI/UEFI firmware,
remove old kernels, upgrade the whole system, or reboot automatically.

The `dragon-q8b-edk2` package can update EDK II in the board's SPI NOR from
the running system. `dragon-q8b-support` recommends it, but the bootstrap
script installs without weak dependencies and so leaves it out. It brings the
firmware images, `dragon-q8b-edk2-update` and `edl-ng` (with the .NET
runtime), finds the TrustZone-owned NOR by its `qcom_scm_storage` MTD name and
writes through the running kernel, so a routine update needs no firmware
download, USB cable or EDL mode:

```shell
sudo dnf install dragon-q8b-edk2
sudo dragon-q8b-edk2-update status          # read-only comparison
sudo dragon-q8b-edk2-update update_spinor
```

The updater backs up the old NOR to `/var/backups/spinor-<timestamp>.bin`
before writing, reads each image back afterwards and keeps going if the SSH
session drops. It refuses to replace a firmware that is newer than the
packaged one. If it fails, do **not** reboot: run it again. The README
section "SPI NOR / EDK2 firmware updates" describes what it writes, how to put
a backup back and how a board that no longer boots is recovered over EDL.

There is no modem/`rmtfs` stack (Wi-Fi/BT is M.2 E-key only). The optional
Heatsink 6845B PWM fan is controlled autonomously by firmware running on the
Qualcomm Hexagon ADSP (`qcadsp8280.mbn`). When Linux loads the ADSP firmware,
fan speed is regulated automatically based on temperature and system load. If
ADSP firmware is absent, the fan spins at full speed as a hardware fail-safe. No
Device Tree overlay or Linux `pwm-fan` configuration is needed. The thermal
governor stays `step_wise`, the default of Fedora's kernel. Board-owned kernel
arguments such as `clk_ignore_unused` are appended to Fedora's command line.

## 5. Validate the hardware

After installing a kernel or firmware refresh, run:

```shell
sudo ./scripts/validate-runtime.sh
```

Also test boot from the intended storage devices, both Ethernet ports, USB-C,
HDMI/DP, audio playback and capture, Wi-Fi, Bluetooth, GPIO/I²C/SPI/UART
overlays, GPU/VPU, thermals, reboot, and shutdown. QEMU cannot prove physical
Q8B peripheral support.
