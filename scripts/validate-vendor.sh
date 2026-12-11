#!/usr/bin/env bash
set -Eeuo pipefail

usage() { echo "Usage: validate-vendor.sh [--root DIR]" >&2; }
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
while [[ $# -gt 0 ]]; do
    case "$1" in
        --root) repo_root=$(cd "${2:?missing repository root}" && pwd); shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage; exit 2 ;;
    esac
done

# shellcheck disable=SC1091
source "$repo_root/config/dragon-q8b.env"
: "${EDK2_QUALCOMM_REF:?missing EDK2_QUALCOMM_REF in config/dragon-q8b.env}"
: "${EDK2_QUALCOMM_VERSION:?missing EDK2_QUALCOMM_VERSION in config/dragon-q8b.env}"
: "${EDL_NG_TAG:?missing EDL_NG_TAG in config/dragon-q8b.env}"
: "${EDL_NG_VERSION:?missing EDL_NG_VERSION in config/dragon-q8b.env}"

for command in awk find grep sha256sum tar; do
    command -v "$command" >/dev/null || {
        echo "missing required command: $command" >&2
        exit 1
    }
done

die() { echo "vendor validation: $*" >&2; exit 1; }

lock_value() {
    local key=$1
    awk -v key="$key" '$1 == key ":" {gsub(/"/, "", $2); print $2; exit}' \
        "$repo_root/packaging/inputs.lock"
}

check_lock_hash() {
    local key=$1 file=$2 expected actual
    expected=$(lock_value "$key")
    [[ "$expected" =~ ^[[:xdigit:]]{64}$ ]] || die "invalid or missing lock hash: $key"
    actual=$(sha256sum "$repo_root/$file" | awk '{print $1}')
    [[ "$actual" == "$expected" ]] || \
        die "lock hash mismatch for $file: $actual != $expected"
}

archive_has_license() {
    tar -tzf "$1" | awk -F/ '
        tolower($NF) ~ /^(license|copying)(\..*)?$/ {found=1}
        END {exit !found}
    '
}

manifest="$repo_root/vendor/SHA256SUMS"
[[ -r "$manifest" ]] || die "missing vendor manifest: $manifest"
if grep -Eq '(^|[[:space:]])vendor/README\.md$' "$manifest"; then
    die "vendor/README.md is documentation and must not be listed in SHA256SUMS"
fi
listed=$(awk 'NF && $1 !~ /^#/ {print $2}' "$manifest" | LC_ALL=C sort)
expected=$(cd "$repo_root" && find vendor -type f ! -path vendor/SHA256SUMS ! -name README.md -print | LC_ALL=C sort)
[[ "$listed" == "$expected" ]] || die "SHA256SUMS does not match vendored source inputs"
(cd "$repo_root" && sha256sum --check vendor/SHA256SUMS) || die "vendor checksum validation failed"

patch_dir="$repo_root/vendor/armbian/sc8280xp-edge-patches"
patch_manifest="$repo_root/config/armbian-sc8280xp-edge-patches.sha256"
[[ -d "$patch_dir" ]] || die "missing Armbian patch directory"
bash "$repo_root/scripts/check-armbian-queue.sh" \
    --patch-dir "$patch_dir" \
    --patch-list "$repo_root/config/armbian-sc8280xp-edge-patches.list" >/dev/null || \
    die "Armbian patch queue check failed"
(cd "$patch_dir" && sha256sum --check "$patch_manifest") || \
    die "Armbian patch checksum validation failed"
# The vendored directory holds exactly the listed patches.
vendored_patches=$(cd "$patch_dir" && for patch in *.patch; do
    [[ -f "$patch" ]] && printf '%s\n' "$patch"
done | LC_ALL=C sort)
listed_patches=$(awk 'NF && $1 !~ /^#/ {print $1}' \
    "$repo_root/config/armbian-sc8280xp-edge-patches.list" | LC_ALL=C sort)
[[ "$vendored_patches" == "$listed_patches" ]] || \
    die "vendored Armbian patches do not match the patch list"
while IFS= read -r patch_name; do
    [[ -z "$patch_name" || "$patch_name" == \#* ]] && continue
    [[ -r "$patch_dir/$patch_name" ]] || die "patch listed but not vendored: $patch_name"
done < "$repo_root/config/armbian-sc8280xp-edge-patches.list"

firmware_archive="$repo_root/vendor/radxa/firmware/radxa-firmware-${RADXA_FIRMWARE_REF}.tar.gz"
overlays_archive="$repo_root/vendor/radxa/overlays/radxa-overlays-${RADXA_OVERLAYS_REF}.tar.gz"
alsa_archive="$repo_root/vendor/radxa/alsa/alsa-ucm-conf-${ALSA_UCM_VERSION}.tar.gz"
[[ -r "$firmware_archive" ]] || die "missing Radxa firmware archive"
[[ -r "$overlays_archive" ]] || die "missing Radxa overlays archive"
[[ -r "$alsa_archive" ]] || die "missing ALSA UCM archive"
tar -tzf "$firmware_archive" >/dev/null || die "invalid Radxa firmware archive"
tar -tzf "$overlays_archive" >/dev/null || die "invalid Radxa overlays archive"
tar -tzf "$alsa_archive" >/dev/null || die "invalid ALSA UCM archive"
archive_has_license "$firmware_archive" || die "Radxa firmware archive has no license file"
archive_has_license "$overlays_archive" || die "Radxa overlays archive has no license file"
archive_has_license "$alsa_archive" || die "ALSA UCM archive has no license file"
check_lock_hash radxa_firmware_archive_sha256 \
    "vendor/radxa/firmware/radxa-firmware-${RADXA_FIRMWARE_REF}.tar.gz"
check_lock_hash radxa_overlays_archive_sha256 \
    "vendor/radxa/overlays/radxa-overlays-${RADXA_OVERLAYS_REF}.tar.gz"
check_lock_hash alsa_ucm_archive_sha256 \
    "vendor/radxa/alsa/alsa-ucm-conf-${ALSA_UCM_VERSION}.tar.gz"
check_lock_hash patch_manifest_sha256 config/armbian-sc8280xp-edge-patches.sha256

edk2_archive="$repo_root/vendor/radxa/edk2/edk2-qualcomm-${EDK2_QUALCOMM_REF}.tar.gz"
[[ -r "$edk2_archive" ]] || die "missing EDK2 qualifier archive"
tar -tzf "$edk2_archive" >/dev/null || die "invalid EDK2 qualifier archive"
archive_has_license "$edk2_archive" || die "EDK2 qualifier archive has no license file"
check_lock_hash edk2_qualcomm_archive_sha256 \
    "vendor/radxa/edk2/edk2-qualcomm-${EDK2_QUALCOMM_REF}.tar.gz"
[[ "$(lock_value edk2_qualcomm_ref)" == "$EDK2_QUALCOMM_REF" ]] || \
    die "EDK2 qualifier ref lock mismatch"
[[ "$(lock_value edk2_qualcomm_version)" == "$EDK2_QUALCOMM_VERSION" ]] || \
    die "EDK2 qualifier version lock mismatch"

edl_ng_archive="$repo_root/vendor/edl-ng/edl-ng-${EDL_NG_VERSION}.tar.gz"
nuget_archive="$repo_root/vendor/edl-ng/nuget-packages.tgz"
armbian_edk2_extension="$repo_root/vendor/armbian/extensions/radxa-edk2-spinor.sh"
[[ -r "$edl_ng_archive" && -r "$nuget_archive" && -r "$armbian_edk2_extension" ]] || \
    die "missing edl-ng or Armbian EDK2 extension source"
tar -tzf "$edl_ng_archive" >/dev/null || die "invalid edl-ng archive"
tar -tzf "$nuget_archive" >/dev/null || die "invalid edl-ng NuGet archive"
grep -Fq 'function write_uboot_platform_mtd()' "$armbian_edk2_extension" || \
    die "Armbian EDK2 extension has no write_uboot_platform_mtd"
check_lock_hash edl_ng_archive_sha256 \
    "vendor/edl-ng/edl-ng-${EDL_NG_VERSION}.tar.gz"
check_lock_hash edl_ng_nuget_archive_sha256 vendor/edl-ng/nuget-packages.tgz
check_lock_hash armbian_edk2_extension_sha256 \
    vendor/armbian/extensions/radxa-edk2-spinor.sh
[[ "$(lock_value edl_ng_tag)" == "$EDL_NG_TAG" ]] || die "edl-ng tag lock mismatch"
[[ "$(lock_value edl_ng_version)" == "$EDL_NG_VERSION" ]] || die "edl-ng version lock mismatch"

[[ ! -e "$repo_root/vendor/qualcomm/fastrpc" ]] || \
    die "FastRPC comes from Fedora; vendor/qualcomm/fastrpc must not exist"
[[ ! -e "$repo_root/vendor/radxa/kernel" ]] || \
    die "the Q8B DTS comes from the Armbian queue; vendor/radxa/kernel must not exist"
if grep -Eq '^(RADXA_KERNEL_|FASTRPC_)' "$repo_root/config/dragon-q8b.env"; then
    die "config/dragon-q8b.env still has RADXA_KERNEL_*/FASTRPC_* pins"
fi

[[ "$(lock_value qairt_version)" == "$QAIRT_VERSION" ]] || die "QAIRT version lock mismatch"
[[ "$(lock_value qairt_download_url)" == "$QAIRT_DOWNLOAD_URL" ]] || die "QAIRT URL lock mismatch"
[[ "$(lock_value qairt_archive_sha256)" == "$QAIRT_ARCHIVE_SHA256" ]] || die "QAIRT checksum lock mismatch"
[[ "$(lock_value qairt_license_sha256)" == "$QAIRT_LICENSE_SHA256" ]] || die "QAIRT license lock mismatch"
[[ "$(lock_value qairt_target)" == "$QAIRT_TARGET" ]] || die "QAIRT target lock mismatch"
[[ "$(lock_value qairt_dsp_arch)" == "$QAIRT_DSP_ARCH" ]] || die "QAIRT DSP architecture lock mismatch"
[[ "$QAIRT_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "QAIRT version is not a four-part Community Edition id"
[[ "$QAIRT_DOWNLOAD_URL" =~ ^https://[A-Za-z0-9._/-]+$ ]] || die "QAIRT download URL has unexpected characters"
[[ "$QAIRT_ARCHIVE_SHA256" =~ ^[0-9a-f]{64}$ ]] || die "QAIRT archive checksum is invalid"
[[ ! "$QAIRT_ARCHIVE_SHA256" =~ ^0{64}$ ]] || die "QAIRT archive checksum is unset"

for spec in "$repo_root"/packaging/*/*.spec; do
    if grep -Eq '^Source[0-9]*:[[:space:]]+https?://' "$spec"; then
        die "remote Source URL remains in $spec"
    fi
done
for build_script in prepare-kernel-source.sh build-srpms.sh check-patch-redundancy.sh; do
    script="$repo_root/scripts/$build_script"
    if grep -Eq 'curl|raw\.githubusercontent\.com|github\.com/(radxa|armbian)' "$script"; then
        die "Radxa/Armbian source acquisition remains in $script"
    fi
done

echo "vendored source inputs are complete and checksummed"
