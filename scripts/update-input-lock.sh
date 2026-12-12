#!/usr/bin/env bash
set -Eeuo pipefail

usage() { echo "Usage: update-input-lock.sh --env FILE" >&2; }
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
env_file=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --env) env_file=${2:?missing environment file}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done
[[ -r "$env_file" ]] || { echo "missing env file: $env_file" >&2; exit 1; }
# shellcheck disable=SC1090
source "$env_file"

lock="$repo_root/packaging/inputs.lock"
# awk with ENVIRON, not sed: values such as download URLs may contain the
# sed delimiter or "&".
replace() {
    local key=$1 value=$2
    LOCK_KEY=$key LOCK_VALUE=$value awk '
        index($0, ENVIRON["LOCK_KEY"] ":") == 1 {
            print ENVIRON["LOCK_KEY"] ": \"" ENVIRON["LOCK_VALUE"] "\""
            found = 1
            next
        }
        {print}
        END {if (!found) print ENVIRON["LOCK_KEY"] ": \"" ENVIRON["LOCK_VALUE"] "\""}
    ' "$lock" > "$lock.tmp"
    mv "$lock.tmp" "$lock"
}

# FastRPC comes from Fedora and the Q8B DTS from the Armbian queue; drop keys
# left by older lock files.
sed -i -e '/^fastrpc_/d' -e '/^radxa_kernel_/d' "$lock"
replace fedora_release "$FEDORA_RELEASE"
replace fedora_kernel_commit "$FEDORA_KERNEL_COMMIT"
replace fedora_kernel_version "$FEDORA_KERNEL_VERSION"
replace fedora_kernel_nvr "$FEDORA_KERNEL_NVR"
replace radxa_firmware_ref "$RADXA_FIRMWARE_REF"
replace radxa_firmware_version "$RADXA_FIRMWARE_VERSION"
replace radxa_overlays_ref "$RADXA_OVERLAYS_REF"
replace radxa_firmware_archive "vendor/radxa/firmware/radxa-firmware-${RADXA_FIRMWARE_REF}.tar.gz"
replace radxa_firmware_archive_sha256 "$RADXA_FIRMWARE_ARCHIVE_SHA256"
replace radxa_overlays_archive "vendor/radxa/overlays/radxa-overlays-${RADXA_OVERLAYS_REF}.tar.gz"
replace radxa_overlays_archive_sha256 "$RADXA_OVERLAYS_ARCHIVE_SHA256"
replace edk2_qualcomm_ref "$EDK2_QUALCOMM_REF"
replace edk2_qualcomm_version "$EDK2_QUALCOMM_VERSION"
replace edk2_qualcomm_archive "vendor/radxa/edk2/edk2-qualcomm-${EDK2_QUALCOMM_REF}.tar.gz"
replace edk2_qualcomm_archive_sha256 "$EDK2_QUALCOMM_ARCHIVE_SHA256"
replace edl_ng_repo "$EDL_NG_REPO"
replace edl_ng_tag "$EDL_NG_TAG"
replace edl_ng_version "$EDL_NG_VERSION"
replace edl_ng_archive "vendor/edl-ng/edl-ng-${EDL_NG_VERSION}.tar.gz"
replace edl_ng_archive_sha256 "$EDL_NG_ARCHIVE_SHA256"
replace edl_ng_nuget_archive "vendor/edl-ng/nuget-packages.tgz"
replace edl_ng_nuget_archive_sha256 "$EDL_NG_NUGET_ARCHIVE_SHA256"
replace armbian_edk2_extension_sha256 "$ARMBIAN_EDK2_EXTENSION_SHA256"
replace alsa_ucm_version "$ALSA_UCM_VERSION"
replace alsa_ucm_archive "vendor/radxa/alsa/${ALSA_UCM_ARCHIVE:-alsa-ucm-conf-${ALSA_UCM_VERSION}.tar.gz}"
replace alsa_ucm_archive_sha256 "$ALSA_UCM_ARCHIVE_SHA256"
replace armbian_ref "$ARMBIAN_REF"
replace patch_manifest_sha256 "$PATCH_MANIFEST_SHA256"
replace qairt_version "$QAIRT_VERSION"
replace qairt_download_url "$QAIRT_DOWNLOAD_URL"
replace qairt_archive_sha256 "$QAIRT_ARCHIVE_SHA256"
replace qairt_license_sha256 "$QAIRT_LICENSE_SHA256"
replace qairt_target "$QAIRT_TARGET"
replace qairt_dsp_arch "$QAIRT_DSP_ARCH"
