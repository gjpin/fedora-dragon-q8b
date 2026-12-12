# Vendored build inputs

This directory contains the exact Radxa, Armbian and edl-ng source inputs used
by the Dragon Q8B packages. The Radxa and edl-ng archives are large files
tracked with Git LFS; patches, metadata, and manifests remain ordinary Git
files.

`scripts/refresh-vendor.sh` is the only intended writer, except for edl-ng
(see below). It checks Radxa, Armbian, ALSA, Qualcomm Software Center QAIRT,
and Fedora's stable kernel updates. FastRPC is Fedora's `fastrpc` package and is not vendored. It
downloads a staged snapshot of redistributable inputs and updates
`packaging/inputs.lock` only after all inputs pass validation. The Fedora
kernel is pinned in `config/dragon-q8b.env`, not this directory. The QAIRT SDK
zip is checksum-pinned but never vendored (Qualcomm license).

Builds consume this directory for project-specific inputs. Fedora's kernel
dist-git source, base RPM repositories, build container, and GitHub Actions
runner remain external infrastructure dependencies.

## Original sources

The revision of each input currently in this directory is recorded in
[`../config/dragon-q8b.env`](../config/dragon-q8b.env) and
[`../packaging/inputs.lock`](../packaging/inputs.lock), which the refresh
updates together with the files. This README names no revisions, so it cannot
go stale. SHA-256 values are in the lock file and in [`SHA256SUMS`](SHA256SUMS).
This README is documentation only and is not checksummed.

| Vendored files | Original source | Pin in `config/dragon-q8b.env` |
| --- | --- | --- |
| `radxa/firmware/radxa-firmware-<commit>.tar.gz` | GitHub archive of [`radxa-pkg/radxa-firmware`](https://github.com/radxa-pkg/radxa-firmware) at that commit | `RADXA_FIRMWARE_REF` (`RADXA_FIRMWARE_VERSION` is the version in its `debian/changelog`) |
| `radxa/overlays/radxa-overlays-<commit>.tar.gz` | GitHub archive of [`radxa-pkg/radxa-overlays`](https://github.com/radxa-pkg/radxa-overlays) at that commit | `RADXA_OVERLAYS_REF` |
| `radxa/alsa/alsa-ucm-conf-<tag>.tar.gz` | Git checkout of the [`radxa-pkg/alsa-ucm-conf`](https://github.com/radxa-pkg/alsa-ucm-conf) release tag, with the `alsa-project/alsa-ucm-conf` submodule | `ALSA_UCM_VERSION` |
| `armbian/sc8280xp-edge-patches/*.patch` | `patch/kernel/archive/sc8280xp-edge/` of [`armbian/build`](https://github.com/armbian/build) at that commit | `ARMBIAN_REF` |
| `radxa/edk2/edk2-qualcomm-<commit>.tar.gz` | GitHub archive of [`radxa-pkg/edk2-qualcomm`](https://github.com/radxa-pkg/edk2-qualcomm) at that commit | `EDK2_QUALCOMM_REF` (`EDK2_QUALCOMM_VERSION` is its release tag) |
| `armbian/extensions/radxa-edk2-spinor.sh` | `extensions/radxa-edk2-spinor.sh` of [`armbian/build`](https://github.com/armbian/build) at that commit | `ARMBIAN_REF` |
| `edl-ng/edl-ng-<version>.tar.gz` | GitHub archive of the [`strongtz/edl-ng`](https://github.com/strongtz/edl-ng) release tag | `EDL_NG_TAG`, `EDL_NG_VERSION` (set by hand, see below) |
| `edl-ng/nuget-packages.tgz` | The NuGet packages listed in `pkgs/edl-ng/deps.json` of that edl-ng release, as `nuget-packages/<name>.<version>.nupkg` | `EDL_NG_TAG` |

The Q8B board device tree is not a separate vendored file: Armbian's queue
creates and maintains `sc8280xp-radxa-dragon-q8b.dts` itself.

The Armbian patch filenames are listed in
[`../config/armbian-sc8280xp-edge-patches.list`](../config/armbian-sc8280xp-edge-patches.list),
which is generated from that directory minus
[`../config/armbian-sc8280xp-edge-patches.exclude`](../config/armbian-sc8280xp-edge-patches.exclude);
each file was taken from the `patch/kernel/archive/sc8280xp-edge/` directory
at that exact commit. `SHA256SUMS` and the Armbian checksum manifest are
repository-generated provenance and integrity files, not upstream source
files.

## Licensing of the Radxa firmware archive

The firmware archive holds Qualcomm binaries. Radxa's repository declares
GPL-3.0-or-later for all of its files and carries no separate licence from
Qualcomm for them. `dragon-q8b-firmware` ships Radxa's `LICENSE` and
`debian/copyright` unchanged together with
[`../packaging/firmware/dragon-q8b-firmware.NOTICE`](../packaging/firmware/dragon-q8b-firmware.NOTICE),
which says so; it does not present the GPL text as Qualcomm's licence.

The EDK2 archive is the same case: Radxa's prebuilt boot firmware with
Qualcomm's boot chain binaries, under the same GPL-3.0-or-later statement.
`dragon-q8b-edk2` ships those two files unchanged together with
[`../packaging/edk2/dragon-q8b-edk2.NOTICE`](../packaging/edk2/dragon-q8b-edk2.NOTICE).

## edl-ng and its NuGet packages

edl-ng is not refreshed automatically. Its build needs the NuGet packages
that the release lists in `pkgs/edl-ng/deps.json`, and they have to be
vendored because COPR builds without network access. To move to a new
release:

1. Set `EDL_NG_TAG` and `EDL_NG_VERSION` in `config/dragon-q8b.env`, and the
   same two values (`edl_ng_tag`, `edl_ng_version`) and the new archive path
   in `packaging/inputs.lock`.
2. Put the GitHub archive of the tag at `edl-ng/edl-ng-<version>.tar.gz` and
   remove the old one.
3. Download every package named in that release's `pkgs/edl-ng/deps.json`
   from `https://api.nuget.org/v3-flatcontainer/<name>/<version>/<name>.<version>.nupkg`
   (names and versions in lower case) into a directory `nuget-packages/` and
   pack it as `edl-ng/nuget-packages.tgz`.
4. Update the two `edl_ng_*_sha256` values in `packaging/inputs.lock` and
   regenerate `SHA256SUMS`.

`scripts/validate-vendor.sh` then checks that the archive holds exactly the
packages in `deps.json`, each with the SHA-256 recorded there. The packages
contain compiled code that runs during the build and is installed with
edl-ng, so that check is what ties them to the upstream release.
