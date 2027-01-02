# Maintenance: refresh, CI and publishing

How upstream changes get into this repository, what CI checks, and when
packages are published to COPR. To build the packages yourself or to set up
a COPR project of your own, see [fresh-start.md](fresh-start.md).

## From upstream to a board

```text
nightly refresh ──> pull request ──> merge by a maintainer ──> push to main
                                                                   │
        board: dnf upgrade <── COPR (dragon-q8b) <── build, QEMU E2E
```

Nothing is published without a maintainer merging a pull request, and
nothing in the refresh or the build runs on hardware. Merge when a board
that installs from the COPR may reboot into the result.

## Nightly refresh

The scheduled refresh workflow (`.github/workflows/refresh-vendor.yml`)
checks Radxa's firmware, EDK2 firmware, overlays and ALSA UCM, Armbian's
`sc8280xp-<major>.<minor>` queue (matching the Fedora kernel series),
Qualcomm's QAIRT catalogue and the Fedora 45 kernel.
When one changes, it updates the pins on the branch `bot/vendor-refresh` and
opens a pull request. It never commits to `main`.

The pull request lists the changed pins, the packages a merge rebuilds and
what the refresh run checked. GitHub does not start the pull-request checks
for a pull request that a workflow opened; close and reopen it to run them.
While the pull request is open, later nightly runs replace the branch with
the newest upstream state, unless it has a commit from a maintainer, and skip
a state the branch already holds.

For these pull requests to be opened, allow GitHub Actions to create pull
requests in the repository settings.

`edl-ng` is not refreshed automatically, because its NuGet dependencies have
to be vendored by hand; see [`vendor/README.md`](../vendor/README.md).

### What the refresh checks before it opens a pull request

It runs `scripts/ci-checks.sh` on the refreshed tree: ShellCheck, the
vendored-input checks, the helper scripts' tests, and a source and binary
build of every support package. If an upstream change breaks one of them (a
renamed Radxa patch, a moved firmware file), the run fails and no pull
request is opened until the packaging is adapted.

### Kernel pin

The kernel pin follows the newest kernel that Fedora has released as a stable
update (Bodhi), at the dist-git commit Koji built it from. Builds that are
still in `updates-testing` are not picked up, and the pin never moves back to
an older build.

New kernel inputs (a Fedora kernel update or a changed Armbian queue) must
first pass `scripts/verify-kernel-build.sh --compile`: every queued patch
applies, Fedora's `%prep` accepts `config/kernel-local`, the Q8B DTB compiles
and has what the packages and drivers rely on, every packaged overlay applies
to it, and the patched sources compile with Fedora's aarch64 config. A
candidate that fails is pushed to the `bot/kernel-refresh` branch with a pull
request of its own, and the `bot/vendor-refresh` pull request then carries
only the non-kernel updates.

To unblock a candidate, push fixes to `bot/kernel-refresh` and merge the pull
request. The nightly job replaces that branch only while it holds nothing but
its own commits, so pushed fixes are not overwritten. If Fedora's sources
cannot be downloaded, the kernel pins are simply kept for that night and no
pull request is opened.

## The Armbian patch queue

The kernel patches and the Q8B board device tree both come from Armbian's
pinned `sc8280xp-<major>.<minor>` queue (matching the Fedora kernel series),
because the drivers in that queue (for example the TC956x Ethernet stack) are
written against that device tree.

The queue is every patch in that Armbian directory except those
in `config/armbian-sc8280xp-edge-patches.exclude` (other boards and
build-system tweaks). To drop a patch, add it to that file and run
`scripts/apply-armbian-excludes.sh`, which updates the patch list, the
checksum manifests and the lock without network access.

A patch that needs a reviewed rebase onto Fedora's tree lives in
`config/armbian-sc8280xp-edge-overrides/` and is used only while the upstream
patch still has the checksum recorded in
`config/armbian-sc8280xp-edge-overrides.sha256`.

Patches of this repository itself live in `config/kernel-patches/`. They are
applied after the Armbian queue and are for fixes to the board device tree
that Armbian does not carry yet; each should also be offered to Armbian.

The step-by-step refresh flow, and how the queue relates to Radxa OS, is in
[radxa-os-porting.md](radxa-os-porting.md).

## Build and publish workflow

`.github/workflows/build-publish.yml` runs for pushes and pull requests that
touch `config/`, `packaging/`, `scripts/`, `vendor/` or the workflow itself.
Documentation changes do not start it.

| Trigger | Builds and validates SRPMs | QEMU E2E | Publishes to COPR |
| --- | --- | --- | --- |
| Pull request | yes | no | never |
| Push to `main` (a merged pull request) | yes | yes | yes, if the tests pass |
| **Run workflow** by a maintainer | yes | yes | yes, if the tests pass |

Only the packages whose inputs changed are rebuilt: a firmware-only refresh
does not ship a new kernel. The kernel build id (`q8b.<run>.<attempt>`) and
the release of every support RPM carry the workflow run and attempt numbers,
so repeated builds cannot reuse an older COPR NVR.

The build uses the vendored Radxa, Armbian and edl-ng inputs, while Fedora
supplies the pinned kernel dist-git source, the toolchain and the base RPM
dependencies. COPR does the first full kernel build; the gate above does not
link the kernel or run modpost.

Configure these repository secrets before publishing:

- `COPR_OWNER`: COPR user or group that owns the project.
- `COPR_CONFIG`: the complete `~/.config/copr` file contents for `copr-cli`.

GitHub Actions in the workflows are pinned to full commit SHAs, as
[`AGENTS.md`](../AGENTS.md) requires.

## QEMU end-to-end test

You can run the QEMU aarch64 E2E test locally against a COPR repository or a
directory of locally built RPMs:

```shell
# Test against a COPR project
./scripts/test-e2e-qemu.sh --copr gjpin/dragon-q8b

# Or test against locally built RPMs
./scripts/test-e2e-qemu.sh --rpm-dir build/rpms
```

To run only the E2E test against already published packages in GitHub
Actions, without rebuilding, start **Fedora Dragon Q8B QEMU E2E Validation**
from the Actions tab, or:

```shell
gh workflow run test-e2e.yml -f copr_project=dragon-q8b
```

The runner selects hardware acceleration by itself (`-accel hvf` on macOS
Apple Silicon, `-accel kvm` on Linux with KVM, or `-accel tcg` for software
emulation). It downloads the Fedora aarch64 Cloud image through Fedora's
mirrors and verifies it against the SHA-256 in the `CHECKSUM` file on Fedora's
own server, boots it with UEFI firmware, and installs the Dragon Q8B support
bundle. Against a COPR the whole bundle has to install, kernel included, as
it would on a board. Against local RPMs, which come without a kernel build,
every dependency of `dragon-q8b-support` except the kernel pin has to resolve.

It then validates:

- **Firmware and DSP runtime**: Radxa's supplemental CDSP, ADSP and QUPv3
  blobs and DSP runtime libraries; the VPU blob comes from Fedora's
  `qcom-firmware`.
- **Kernel and DTB**: Dragon Q8B DTB decompilation, compatible matching,
  SoundWire/WCD9385 codec, remoteproc SoC definitions.
- **Device tree overlays**: syntax and fragments of all expansion and PCIe
  overlays.
- **Boot and initramfs policy**: Qualcomm drivers and firmware in the dracut
  initramfs, and `/usr/libexec/dragon-q8b-refresh-boot`.
- **Bluetooth service**: the deterministic locally administered address and
  the systemd service.
- **FastRPC runtime**: `libcdsprpc.so`, `libadsprpc.so`, upstream
  `60-fastrpc.rules` (0640 + group `fastrpc`), and the board entry in
  `/usr/share/hexagon-dsp/conf.d`. FastRPC comes from Fedora's `fastrpc` and
  `fastrpc-services`; `dsp_check` is optional (not shipped by Fedora's
  fastrpc).
- **QNN / QAIRT integration**: when `dragon-q8b-qnn` is installed, the
  checksum-pinned Qualcomm Software Center metadata, the installer CLI, the
  licence disclosure and the profile configuration, and that the SDK is not
  on the system-wide library path. Whether QNN's HTP backend runs can only be
  checked on a board, with `dragon-q8b-qnn verify`; after a QAIRT update,
  run it before merging, since the board depends on QNN's soc_id table and
  interface layout ([qnn-soc-id.md](qnn-soc-id.md)).
- **ALSA UCM profiles**: the Q8B UCM2 profiles under `/usr/share/alsa/ucm2`,
  the conf.d aliases for the likely sound card long names, and the helper
  that links the profile to the actual long name.
- **Thermal management**: `dragon-q8b-thermal`, the `step_wise` default, the
  udev rule for late thermal zones, and persistence of the configuration.

QEMU is not a substitute for hardware. After a kernel or firmware refresh,
validate on a board as described in
[hardware.md](hardware.md#validating-a-board).
