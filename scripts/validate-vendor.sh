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

die() { echo "vendor validation: $*" >&2; exit 1; }

# config/dragon-q8b.env is sourced by nearly every script and rewritten by the
# refresh job from upstream data, so it may hold nothing but plain
# KEY=value lines: no quoting, expansion or command syntax.
env_file="$repo_root/config/dragon-q8b.env"
[[ -r "$env_file" ]] || die "missing $env_file"
if bad_line=$(grep -nEv '^(#.*|[[:space:]]*|[A-Z][A-Z0-9_]*=[A-Za-z0-9._:/,+~-]*)$' "$env_file"); then
    die "config/dragon-q8b.env has a line that is not a plain KEY=value assignment: $bad_line"
fi
# shellcheck disable=SC1090
source "$env_file"

for command in awk base64 find grep mktemp od sed sha256sum tar tr; do
    command -v "$command" >/dev/null || die "missing required command: $command"
done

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

# PATH is relative to the archive's single top-level directory.
archive_has_file() {
    tar -tzf "$1" | awk -v path="$2" '
        {entry = $0; sub(/^[^\/]*\//, "", entry)}
        entry == path {found=1}
        END {exit !found}
    '
}

check_lock_value() {
    local key=$1 expected=$2 actual
    actual=$(lock_value "$key")
    [[ "$actual" == "$expected" ]] || \
        die "packaging/inputs.lock $key is '$actual', config/dragon-q8b.env has '$expected'"
}

# Pins written by the refresh job from upstream data.
commit_re='^[0-9a-f]{40}$'
[[ "$RADXA_FIRMWARE_REF" =~ $commit_re ]] || die "RADXA_FIRMWARE_REF is not a commit id"
[[ "$RADXA_OVERLAYS_REF" =~ $commit_re ]] || die "RADXA_OVERLAYS_REF is not a commit id"
[[ "$ARMBIAN_REF" =~ $commit_re ]] || die "ARMBIAN_REF is not a commit id"
[[ "$FEDORA_KERNEL_COMMIT" =~ $commit_re ]] || die "FEDORA_KERNEL_COMMIT is not a commit id"
[[ "$FEDORA_KERNEL_VERSION" =~ ^[0-9]+(\.[0-9]+)+$ ]] || die "FEDORA_KERNEL_VERSION is not a kernel version"
[[ "${FEDORA_KERNEL_NVR:-}" == "kernel-${FEDORA_KERNEL_VERSION}-"?* ]] || \
    die "FEDORA_KERNEL_NVR does not name a kernel-${FEDORA_KERNEL_VERSION} build"
[[ "$RADXA_FIRMWARE_VERSION" =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "RADXA_FIRMWARE_VERSION is not a version"
[[ "$ALSA_UCM_VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || die "ALSA_UCM_VERSION is not a release tag"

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
# dragon-q8b-firmware ships both of Radxa's licence statements.
archive_has_file "$firmware_archive" LICENSE || die "Radxa firmware archive has no top-level LICENSE"
archive_has_file "$firmware_archive" debian/copyright || die "Radxa firmware archive has no debian/copyright"
# The RPM version is Radxa's package version in the vendored commit.
archive_firmware_version=$(tar -xzOf "$firmware_archive" \
    "radxa-firmware-${RADXA_FIRMWARE_REF}/debian/changelog" | \
    sed -n '1s/^radxa-firmware (\([^)]*\)).*/\1/p')
[[ "$archive_firmware_version" == "$RADXA_FIRMWARE_VERSION" ]] || \
    die "RADXA_FIRMWARE_VERSION is $RADXA_FIRMWARE_VERSION, the vendored archive is ${archive_firmware_version:-unknown}"
check_lock_value fedora_release "$FEDORA_RELEASE"
check_lock_value fedora_kernel_commit "$FEDORA_KERNEL_COMMIT"
check_lock_value fedora_kernel_version "$FEDORA_KERNEL_VERSION"
check_lock_value fedora_kernel_nvr "$FEDORA_KERNEL_NVR"
check_lock_value radxa_firmware_ref "$RADXA_FIRMWARE_REF"
check_lock_value radxa_firmware_version "$RADXA_FIRMWARE_VERSION"
check_lock_value radxa_overlays_ref "$RADXA_OVERLAYS_REF"
check_lock_value alsa_ucm_version "$ALSA_UCM_VERSION"
check_lock_value armbian_ref "$ARMBIAN_REF"
check_lock_hash radxa_firmware_archive_sha256 \
    "vendor/radxa/firmware/radxa-firmware-${RADXA_FIRMWARE_REF}.tar.gz"
check_lock_hash radxa_overlays_archive_sha256 \
    "vendor/radxa/overlays/radxa-overlays-${RADXA_OVERLAYS_REF}.tar.gz"
check_lock_hash alsa_ucm_archive_sha256 \
    "vendor/radxa/alsa/alsa-ucm-conf-${ALSA_UCM_VERSION}.tar.gz"
check_lock_hash patch_manifest_sha256 config/armbian-sc8280xp-edge-patches.sha256

# Radxa's prebuilt EDK2 firmware for the SPI NOR (dragon-q8b-edk2).
[[ "${EDK2_QUALCOMM_REF:-}" =~ $commit_re ]] || die "EDK2_QUALCOMM_REF is not a commit id"
[[ "${EDK2_QUALCOMM_VERSION:-}" =~ ^[0-9]+(\.[0-9]+)*-[0-9]+$ ]] || \
    die "EDK2_QUALCOMM_VERSION is not a Radxa release tag such as 0.1.0-9"
edk2_archive="$repo_root/vendor/radxa/edk2/edk2-qualcomm-${EDK2_QUALCOMM_REF}.tar.gz"
[[ -r "$edk2_archive" ]] || die "missing Radxa EDK2 archive"
tar -tzf "$edk2_archive" >/dev/null || die "invalid Radxa EDK2 archive"
# dragon-q8b-edk2 ships both of Radxa's licence statements and the SC8280XP
# images with their flash layout.
for edk2_file in LICENSE debian/copyright src/sc8280xp/rawprogram0.xml src/sc8280xp/patch0.xml; do
    archive_has_file "$edk2_archive" "$edk2_file" || die "Radxa EDK2 archive has no $edk2_file"
done
# The RPM version is Radxa's release tag, which is the package version in the
# vendored commit.
archive_edk2_version=$(tar -xzOf "$edk2_archive" \
    "edk2-qualcomm-${EDK2_QUALCOMM_REF}/debian/changelog" | \
    sed -n '1s/^edk2-qualcomm (\([^)]*\)).*/\1/p')
[[ "$archive_edk2_version" == "$EDK2_QUALCOMM_VERSION" ]] || \
    die "EDK2_QUALCOMM_VERSION is $EDK2_QUALCOMM_VERSION, the vendored archive is ${archive_edk2_version:-unknown}"
check_lock_value edk2_qualcomm_ref "$EDK2_QUALCOMM_REF"
check_lock_value edk2_qualcomm_version "$EDK2_QUALCOMM_VERSION"
check_lock_hash edk2_qualcomm_archive_sha256 \
    "vendor/radxa/edk2/edk2-qualcomm-${EDK2_QUALCOMM_REF}.tar.gz"

# The SPI NOR write routine dragon-q8b-edk2.spec extracts from Armbian's
# extension: the function must be there in the form the spec matches.
armbian_edk2_extension="$repo_root/vendor/armbian/extensions/radxa-edk2-spinor.sh"
[[ -r "$armbian_edk2_extension" ]] || die "missing Armbian radxa-edk2-spinor extension"
grep -q '^function write_uboot_platform_mtd() {$' "$armbian_edk2_extension" || \
    die "Armbian radxa-edk2-spinor extension has no write_uboot_platform_mtd()"
grep -Fq 'edl-ng --hostdev-as-target' \
    <<<"$(sed -n '/^function write_uboot_platform_mtd() {$/,/^}$/p' "$armbian_edk2_extension")" || \
    die "write_uboot_platform_mtd() no longer writes with edl-ng --hostdev-as-target"
check_lock_hash armbian_edk2_extension_sha256 \
    vendor/armbian/extensions/radxa-edk2-spinor.sh

# edl-ng, pinned by hand, and the NuGet packages it is built from.
[[ "${EDL_NG_TAG:-}" =~ ^v[0-9]+(\.[0-9]+)*$ ]] || die "EDL_NG_TAG is not a release tag such as v1.6.0"
[[ "${EDL_NG_VERSION:-}" == "${EDL_NG_TAG#v}" ]] || die "EDL_NG_VERSION is not EDL_NG_TAG without its v"
edl_ng_archive="$repo_root/vendor/edl-ng/edl-ng-${EDL_NG_VERSION}.tar.gz"
nuget_archive="$repo_root/vendor/edl-ng/nuget-packages.tgz"
[[ -r "$edl_ng_archive" ]] || die "missing edl-ng source archive"
[[ -r "$nuget_archive" ]] || die "missing edl-ng NuGet archive"
tar -tzf "$edl_ng_archive" >/dev/null || die "invalid edl-ng source archive"
archive_has_license "$edl_ng_archive" || die "edl-ng source archive has no license file"
check_lock_value edl_ng_tag "$EDL_NG_TAG"
check_lock_value edl_ng_version "$EDL_NG_VERSION"
check_lock_hash edl_ng_archive_sha256 "vendor/edl-ng/edl-ng-${EDL_NG_VERSION}.tar.gz"
check_lock_hash edl_ng_nuget_archive_sha256 vendor/edl-ng/nuget-packages.tgz
# The NuGet archive is binary code that runs during the build (it contains the
# compiler's analyzers) and ends up in the package. It must hold exactly the
# packages that this edl-ng release lists in pkgs/edl-ng/deps.json, each with
# the SHA-256 recorded there, so a rebuilt archive cannot carry anything else.
nuget_work=$(mktemp -d -t dragon-q8b-nuget.XXXXXX)
trap 'rm -rf "$nuget_work"' EXIT
mkdir "$nuget_work/archive"
tar -xzf "$nuget_archive" -C "$nuget_work/archive" || die "invalid edl-ng NuGet archive"
tar -xzOf "$edl_ng_archive" "edl-ng-${EDL_NG_VERSION}/pkgs/edl-ng/deps.json" > "$nuget_work/deps.json" || \
    die "edl-ng source archive has no pkgs/edl-ng/deps.json"
# One "<file name> <sha256 as base64>" line per entry of deps.json.
awk -F'"' '
    $2 == "pname" {name = tolower($4)}
    $2 == "version" {version = tolower($4)}
    $2 == "hash" {hash = $4}
    /^[[:space:]]*}/ {
        if (name == "" || version == "" || hash !~ /^sha256-/) exit 1
        print name "." version ".nupkg", substr(hash, 8)
        name = version = hash = ""
    }
' "$nuget_work/deps.json" > "$nuget_work/expected" || die "cannot read edl-ng pkgs/edl-ng/deps.json"
[[ -s "$nuget_work/expected" ]] || die "edl-ng pkgs/edl-ng/deps.json lists no packages"
while read -r nupkg expected_base64; do
    [[ "$nupkg" =~ ^[a-z0-9][a-z0-9._-]*\.nupkg$ ]] || die "unexpected NuGet package name in deps.json: $nupkg"
    [[ -f "$nuget_work/archive/nuget-packages/$nupkg" ]] || die "NuGet archive lacks $nupkg"
    expected_hash=$(base64 -d <<<"$expected_base64" | od -An -v -tx1 | tr -d ' \n')
    actual_hash=$(sha256sum "$nuget_work/archive/nuget-packages/$nupkg" | awk '{print $1}')
    [[ "$actual_hash" == "$expected_hash" ]] || \
        die "NuGet package $nupkg does not match the hash in edl-ng's deps.json"
done < "$nuget_work/expected"
nuget_listed=$(awk '{print "nuget-packages/" $1}' "$nuget_work/expected" | LC_ALL=C sort)
nuget_vendored=$(cd "$nuget_work/archive" && find . -mindepth 1 ! -path ./nuget-packages -printf '%P\n' | LC_ALL=C sort)
[[ "$nuget_listed" == "$nuget_vendored" ]] || \
    die "NuGet archive holds files that edl-ng's deps.json does not list"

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
