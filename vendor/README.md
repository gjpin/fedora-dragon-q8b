# Vendored build inputs

This directory contains the exact Radxa and Armbian source inputs used by the
Dragon Q8B packages. The Radxa archives are large files tracked with Git LFS;
patches, metadata, and manifests remain ordinary Git files.

`scripts/refresh-vendor.sh` is the only intended writer. It checks Radxa,
Armbian, ALSA, Qualcomm Software Center QAIRT, and Fedora kernel dist-git
revisions. FastRPC is Fedora's `fastrpc` package and is not vendored. It
downloads a staged snapshot of redistributable inputs and updates
`packaging/inputs.lock` only after all inputs pass validation. Fedora kernel is pinned in `config/dragon-q8b.env`, not this
directory. The QAIRT SDK zip is checksum-pinned but never vendored (Qualcomm
license).

Builds consume this directory for project-specific inputs. Fedora's kernel
dist-git source, base RPM repositories, build container, and GitHub Actions
runner remain external infrastructure dependencies.

## Original sources

The revisions below are the sources used for the files currently in this
directory. SHA-256 values for those source inputs are recorded in
[`../packaging/inputs.lock`](../packaging/inputs.lock) and [`SHA256SUMS`](SHA256SUMS).
This README is documentation only and is not checksummed.

| Vendored files | Original source |
| --- | --- |
| `radxa/firmware/radxa-firmware-*.tar.gz` | [`radxa-pkg/radxa-firmware`](https://github.com/radxa-pkg/radxa-firmware/archive/11ce94cd3c889c53e7cd681a39cdf6a10bef8daf.tar.gz), commit `11ce94cd3c889c53e7cd681a39cdf6a10bef8daf` |
| `armbian/extensions/radxa-edk2-spinor.sh` | [`armbian/build`](https://github.com/armbian/build/blob/e5cd05acd7b90c1ef8d0b206ef521220e246ab4c/extensions/radxa-edk2-spinor.sh), commit `e5cd05acd7b90c1ef8d0b206ef521220e246ab4c` |
| `edl-ng/edl-ng-*.tar.gz` | [`strongtz/edl-ng`](https://github.com/strongtz/edl-ng/archive/refs/tags/v1.6.0.tar.gz), tag `v1.6.0` |
| `edl-ng/nuget-packages.tgz` | Vendored NuGet dependencies of edl-ng, generated from `pkgs/edl-ng/deps.json` |
| `radxa/edk2/edk2-qualcomm-*.tar.gz` | [`radxa-pkg/edk2-qualcomm`](https://github.com/radxa-pkg/edk2-qualcomm/archive/48835fa3de36ea80597cf39e7a41a9ddf9648f52.tar.gz), tag `0.1.0-9`, commit `48835fa3de36ea80597cf39e7a41a9ddf9648f52` |
| `radxa/overlays/radxa-overlays-*.tar.gz` | [`radxa-pkg/radxa-overlays`](https://github.com/radxa-pkg/radxa-overlays/archive/8644ac58dfcbf7d2694398424be320f082aa64ae.tar.gz), commit `8644ac58dfcbf7d2694398424be320f082aa64ae` |
| `radxa/alsa/alsa-ucm-conf-*.tar.gz` | [`radxa-pkg/alsa-ucm-conf` tag `1.2.16.1-radxa-5`](https://github.com/radxa-pkg/alsa-ucm-conf/releases/tag/1.2.16.1-radxa-5) git tarball with the `alsa-project/alsa-ucm-conf` submodule |
| `armbian/sc8280xp-edge-patches/*.patch` | [`armbian/build`](https://github.com/armbian/build/tree/e5cd05acd7b90c1ef8d0b206ef521220e246ab4c/patch/kernel/archive/sc8280xp-edge), commit `e5cd05acd7b90c1ef8d0b206ef521220e246ab4c` |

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
