#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: refresh-vendor.sh [--output FILE] [--hold-kernel]

Resolve current upstream revisions, stage all project-specific source inputs,
and update the repository vendor tree and source lock.

  --output FILE   Also write the resolved inputs (plus REFRESH_CHANGED and
                  KERNEL_CHANGED) as shell assignments to FILE.
  --hold-kernel   Keep the current kernel inputs (Fedora kernel dist-git
                  commit and the Armbian patch queue, which carries the Q8B
                  board DTS) and refresh everything else. The vendor workflow
                  uses this when a kernel candidate fails
                  scripts/verify-kernel-build.sh.

The Fedora kernel pin follows the newest kernel that Fedora has released as a
stable update (Bodhi), not the head of the dist-git branch, and never moves
back to an older build.
EOF
}

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC1091
source "$repo_root/config/dragon-q8b.env"
: "${ALSA_UCM_API:?missing ALSA_UCM_API in config/dragon-q8b.env}"
: "${EDK2_QUALCOMM_REPO:?missing EDK2_QUALCOMM_REPO in config/dragon-q8b.env}"
: "${EDK2_QUALCOMM_REF:?missing EDK2_QUALCOMM_REF in config/dragon-q8b.env}"
: "${EDL_NG_REPO:?missing EDL_NG_REPO in config/dragon-q8b.env}"
: "${EDL_NG_TAG:?missing EDL_NG_TAG in config/dragon-q8b.env}"
: "${EDL_NG_VERSION:?missing EDL_NG_VERSION in config/dragon-q8b.env}"
: "${QAIRT_VERSION:?missing QAIRT_VERSION in config/dragon-q8b.env}"
: "${QAIRT_DOWNLOAD_URL:?missing QAIRT_DOWNLOAD_URL in config/dragon-q8b.env}"
: "${QAIRT_ARCHIVE_SHA256:?missing QAIRT_ARCHIVE_SHA256 in config/dragon-q8b.env}"
: "${QAIRT_LICENSE_SHA256:?missing QAIRT_LICENSE_SHA256 in config/dragon-q8b.env}"
: "${QAIRT_TARGET:?missing QAIRT_TARGET in config/dragon-q8b.env}"
: "${QAIRT_DSP_ARCH:?missing QAIRT_DSP_ARCH in config/dragon-q8b.env}"

output=
hold_kernel=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --output) output=${2:?missing output file}; shift 2 ;;
        --hold-kernel) hold_kernel=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

for command in awk cp curl find git grep jq mktemp python3 rm rsync sed sha256sum sort tar unzip; do
    command -v "$command" >/dev/null || {
        echo "missing required command: $command" >&2
        exit 1
    }
done
# shellcheck disable=SC1091
source "$repo_root/scripts/qairt-catalog.sh"

work_dir=$(mktemp -d -t dragon-q8b-vendor.XXXXXX)
stage="$work_dir/stage"
mkdir -p "$stage/vendor" "$stage/config"
cleanup() { rm -rf "$work_dir"; }
trap cleanup EXIT

sha256_file() { sha256sum "$1" | awk '{print $1}'; }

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

# Everything resolved from upstream ends up in files that are sourced as shell
# (config/dragon-q8b.env, the --output file) or substituted with sed and awk.
# A git tag or a file name may contain ";", "$(...)" or backticks, so each
# value has to match a strict pattern before it is written anywhere.
require_match() {
    local name=$1 value=$2 pattern=$3
    [[ "$value" =~ $pattern ]] || {
        echo "refusing unexpected $name from upstream: '$value'" >&2
        exit 1
    }
}
commit_re='^[0-9a-f]{40}$'
sha256_re='^[0-9a-f]{64}$'
kernel_nvr_re='^kernel-[0-9]+(\.[0-9]+)+-[0-9A-Za-z][0-9A-Za-z._+~]*$'

resolve_ref() {
    local repo=$1 ref=$2
    git ls-remote "$repo" "$ref" | awk 'NR == 1 {print $1}'
}

download() {
    local url=$1 destination=$2
    mkdir -p "$(dirname "$destination")"
    curl --fail --silent --show-error --location --retry 4 --retry-all-errors \
        "$url" --output "$destination"
}

replace_config() {
    local file=$1 key=$2 value=$3 temp
    temp="$file.tmp"
    awk -v key="$key" -v value="$value" '
        $0 ~ "^" key "=" {print key "=" value; found=1; next}
        {print}
        END {if (!found) print key "=" value}
    ' "$file" > "$temp"
    mv "$temp" "$file"
}

remove_config() {
    local file=$1 key=$2
    awk -v key="$key" '$0 !~ "^" key "=" {print}' "$file" > "$file.tmp"
    mv "$file.tmp" "$file"
}

github_json() {
    local url=$1 dest=$2
    local -a curl_args=(--fail --silent --show-error --location --retry 4 --retry-all-errors)
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
        curl_args+=(-H "Authorization: Bearer $GITHUB_TOKEN")
    fi
    curl "${curl_args[@]}" -H "Accept: application/vnd.github+json" \
        "$url" --output "$dest"
}

# Check whether PATH exists on BRANCH of OWNER/REPO (HTTP 200 vs 404).
# Fails on unexpected errors rather than misreporting an outage as missing.
github_path_exists() {
    local repo=$1 branch=$2 path=$3 attempt code
    local -a curl_args=(--silent --location --output /dev/null --write-out '%{http_code}')
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
        curl_args+=(-H "Authorization: Bearer $GITHUB_TOKEN")
    fi
    for attempt in 1 2 3 4; do
        code=$(curl "${curl_args[@]}" -H "Accept: application/vnd.github+json" \
            "https://api.github.com/repos/${repo}/contents/${path}?ref=${branch}") || code=000
        case "$code" in
            200) return 0 ;;
            404) return 1 ;;
            *)
                if [[ "$attempt" -eq 4 ]]; then
                    echo "GitHub API returned HTTP $code checking ${repo}:${path} at ${branch}" >&2
                    exit 1
                fi
                sleep $((attempt * 2))
                ;;
        esac
    done
}

# Last commit on BRANCH of OWNER/REPO that touched PATH. Pinning to this
# instead of the branch head keeps unrelated upstream commits from looking
# like kernel input changes (and triggering kernel rebuilds).
github_last_commit_for_path() {
    local repo=$1 branch=$2 path=$3 json
    json="$work_dir/commits-$(printf '%s' "$repo:$path" | sha256sum | cut -c1-12).json"
    github_json "https://api.github.com/repos/${repo}/commits?sha=${branch}&path=${path}&per_page=1" "$json"
    jq -r '.[0].sha // empty' "$json"
}

# Newest kernel build that Fedora has pushed to the stable updates of this
# release, as "kernel-<version>-<release>". The dist-git branch head can be
# ahead of it: builds wait in updates-testing first and may never go stable.
fedora_stable_kernel_nvr() {
    local json="$work_dir/bodhi-kernel.json"
    download \
        "https://bodhi.fedoraproject.org/updates/?packages=kernel&releases=F${FEDORA_RELEASE}&status=stable&rows_per_page=20" \
        "$json" || return 1
    jq -r '.updates[].builds[].nvr | select(test("^kernel-[0-9]"))' "$json" | \
        LC_ALL=C sort -V | tail -n1
}

# dist-git commit that Koji built NVR from.
koji_build_commit() {
    local nvr=$1 attempt
    for attempt in 1 2 3 4; do
        if python3 -I - "$nvr" <<'PYEOF'
import sys
import xmlrpc.client

build = xmlrpc.client.ServerProxy("https://koji.fedoraproject.org/kojihub").getBuild(sys.argv[1])
prefix = "git+https://src.fedoraproject.org/rpms/kernel.git#"
source = (build or {}).get("source") or ""
# state 1 is COMPLETE
if not build or build.get("state") != 1 or not source.startswith(prefix):
    sys.exit(3)
print(source[len(prefix):])
PYEOF
        then
            return 0
        elif [[ $? -eq 3 ]]; then
            return 1
        fi
        sleep $((attempt * 5))
    done
    return 1
}

radxa_firmware_ref=$(resolve_ref "$RADXA_FIRMWARE_REPO" refs/heads/main)
radxa_overlays_ref=$(resolve_ref "$RADXA_OVERLAYS_REPO" refs/heads/main)
# Radxa tags every EDK2 firmware release with its package version (0.1.0-9);
# the newest tag is packaged. The tag name ends up in the sourced config file
# and in a file name, so only that form is considered at all.
edk2_version_re='^[0-9]+(\.[0-9]+)*-[0-9]+$'
edk2_qualcomm_version=$(git ls-remote --tags --refs "$EDK2_QUALCOMM_REPO" | \
    awk '{sub("refs/tags/", "", $2); print $2}' | \
    { grep -E "$edk2_version_re" || true; } | LC_ALL=C sort -V | tail -n1)
require_match "Radxa EDK2 firmware release tag" "$edk2_qualcomm_version" "$edk2_version_re"
# The commit the tag names: for an annotated tag that is the peeled entry.
edk2_qualcomm_ref=$(resolve_ref "$EDK2_QUALCOMM_REPO" "refs/tags/${edk2_qualcomm_version}^{}")
[[ -n "$edk2_qualcomm_ref" ]] || \
    edk2_qualcomm_ref=$(resolve_ref "$EDK2_QUALCOMM_REPO" "refs/tags/${edk2_qualcomm_version}")
exclude_file="$repo_root/config/armbian-sc8280xp-edge-patches.exclude"
[[ -r "$exclude_file" ]] || {
    echo "missing Armbian exclusion list: $exclude_file" >&2
    exit 1
}

# The current kernel pins come from config/dragon-q8b.env (sourced above).
# shellcheck disable=SC2153
fedora_kernel_commit=$FEDORA_KERNEL_COMMIT
# shellcheck disable=SC2153
fedora_kernel_version=$FEDORA_KERNEL_VERSION
fedora_kernel_nvr=${FEDORA_KERNEL_NVR:-}
# shellcheck disable=SC2153
armbian_patch_dir=$ARMBIAN_PATCH_DIR
armbian_patch_dir_prefix=${ARMBIAN_PATCH_DIR_PREFIX:-patch/kernel/archive/sc8280xp-}
if [[ "$hold_kernel" -eq 1 ]]; then
    echo "Holding kernel inputs at their current pins"
    # shellcheck disable=SC2153
    armbian_ref=$ARMBIAN_REF
else
    # Bodhi or Koji being unreachable says nothing about the kernel, so the
    # pin is kept and the rest of the refresh goes ahead.
    stable_nvr=$(fedora_stable_kernel_nvr) || stable_nvr=
    if [[ -z "$stable_nvr" ]]; then
        echo "warning: could not determine the stable Fedora ${FEDORA_RELEASE} kernel; keeping ${fedora_kernel_nvr:-the current pin}" >&2
    elif [[ "$stable_nvr" == "$fedora_kernel_nvr" ]]; then
        echo "Fedora ${FEDORA_RELEASE} stable kernel is still $stable_nvr"
    elif [[ -n "$fedora_kernel_nvr" && \
            "$(printf '%s\n%s\n' "$stable_nvr" "$fedora_kernel_nvr" | LC_ALL=C sort -V | tail -n1)" != "$stable_nvr" ]]; then
        # Publishing an older kernel than the one already in COPR would leave
        # dragon-q8b-kernel pinned below what users have installed.
        echo "Pinned $fedora_kernel_nvr is newer than Fedora's stable $stable_nvr; keeping the pin"
    else
        require_match "Fedora kernel build" "$stable_nvr" "$kernel_nvr_re"
        if stable_commit=$(koji_build_commit "$stable_nvr"); then
            fedora_kernel_nvr=$stable_nvr
            fedora_kernel_commit=$stable_commit
            fedora_kernel_version=${stable_nvr#kernel-}
            fedora_kernel_version=${fedora_kernel_version%%-*}
        else
            echo "warning: Koji did not return the dist-git commit of $stable_nvr; keeping ${fedora_kernel_nvr:-the current pin}" >&2
        fi
    fi
    # Armbian keeps sc8280xp patches under versioned directories matching the
    # kernel major.minor series (e.g. patch/kernel/archive/sc8280xp-7.3).
    IFS=. read -r kernel_major kernel_minor _ <<< "$fedora_kernel_version"
    candidate_armbian_dir="${armbian_patch_dir_prefix}${kernel_major}.${kernel_minor}"
    if github_path_exists armbian/build main "$candidate_armbian_dir"; then
        armbian_patch_dir=$candidate_armbian_dir
    elif [[ "$armbian_patch_dir" != "$candidate_armbian_dir" ]] && \
            github_path_exists armbian/build main "$armbian_patch_dir"; then
        echo "warning: Armbian has no ${candidate_armbian_dir} on main for Fedora kernel ${fedora_kernel_version}; keeping ${armbian_patch_dir}" >&2
    else
        echo "Armbian patch directory '${candidate_armbian_dir}' does not exist on armbian/build main" >&2
        exit 1
    fi
    armbian_ref=$(github_last_commit_for_path armbian/build main "$armbian_patch_dir")
fi
require_match "Radxa firmware commit" "$radxa_firmware_ref" "$commit_re"
require_match "Radxa overlays commit" "$radxa_overlays_ref" "$commit_re"
require_match "Armbian patch directory" "$armbian_patch_dir" '^[A-Za-z0-9._/-]+$'
require_match "Armbian commit" "$armbian_ref" "$commit_re"
require_match "Radxa EDK2 firmware commit" "$edk2_qualcomm_ref" "$commit_re"
require_match "Fedora kernel dist-git commit" "$fedora_kernel_commit" "$commit_re"
require_match "Fedora kernel version" "$fedora_kernel_version" '^[0-9]+(\.[0-9]+)+$'
require_match "Fedora kernel build" "$fedora_kernel_nvr" "$kernel_nvr_re"
echo "Fedora ${FEDORA_RELEASE} kernel ${fedora_kernel_nvr} at ${fedora_kernel_commit}"

firmware_archive="$stage/vendor/radxa/firmware/radxa-firmware-${radxa_firmware_ref}.tar.gz"
download "${RADXA_FIRMWARE_REPO%.git}/archive/${radxa_firmware_ref}.tar.gz" \
    "$firmware_archive"
tar -tzf "$firmware_archive" >/dev/null
archive_has_license "$firmware_archive" || {
    echo "Radxa firmware archive has no license file" >&2
    exit 1
}
# dragon-q8b-firmware ships Radxa's own licence statements next to its notice.
archive_has_file "$firmware_archive" debian/copyright || {
    echo "Radxa firmware archive has no debian/copyright" >&2
    exit 1
}
# The RPM version is Radxa's package version, first line of debian/changelog:
#   radxa-firmware (0.2.44) noble; urgency=medium
radxa_firmware_version=$(tar -xzOf "$firmware_archive" \
    "radxa-firmware-${radxa_firmware_ref}/debian/changelog" | \
    sed -n '1s/^radxa-firmware (\([^)]*\)).*/\1/p')
require_match "Radxa firmware version" "$radxa_firmware_version" '^[0-9]+(\.[0-9]+)*$'

edk2_archive="$stage/vendor/radxa/edk2/edk2-qualcomm-${edk2_qualcomm_ref}.tar.gz"
existing_edk2_archive="$repo_root/vendor/radxa/edk2/edk2-qualcomm-${edk2_qualcomm_ref}.tar.gz"
if [[ "$edk2_qualcomm_ref" == "$EDK2_QUALCOMM_REF" && -r "$existing_edk2_archive" ]]; then
    echo "Radxa EDK2 firmware ${edk2_qualcomm_version} archive is already current"
    mkdir -p "$(dirname "$edk2_archive")"
    cp "$existing_edk2_archive" "$edk2_archive"
else
    download "${EDK2_QUALCOMM_REPO%.git}/archive/${edk2_qualcomm_ref}.tar.gz" \
        "$edk2_archive"
fi
tar -tzf "$edk2_archive" >/dev/null
# dragon-q8b-edk2 ships Radxa's own licence statements next to its notice and
# the SC8280XP images with their flash layout.
for edk2_file in LICENSE debian/copyright src/sc8280xp/rawprogram0.xml src/sc8280xp/patch0.xml; do
    archive_has_file "$edk2_archive" "$edk2_file" || {
        echo "Radxa EDK2 archive has no $edk2_file" >&2
        exit 1
    }
done
# The tag and the package version in that commit are the same thing:
#   edk2-qualcomm (0.1.0-9) unstable; urgency=medium
edk2_archive_version=$(tar -xzOf "$edk2_archive" \
    "edk2-qualcomm-${edk2_qualcomm_ref}/debian/changelog" | \
    sed -n '1s/^edk2-qualcomm (\([^)]*\)).*/\1/p')
[[ "$edk2_archive_version" == "$edk2_qualcomm_version" ]] || {
    echo "Radxa EDK2 tag $edk2_qualcomm_version holds package version '${edk2_archive_version}'" >&2
    exit 1
}

# edl-ng is pinned by hand (EDL_NG_TAG and EDL_NG_VERSION in
# config/dragon-q8b.env): a new release needs its NuGet archive rebuilt from
# pkgs/edl-ng/deps.json, which this script cannot do. The vendored files are
# kept as they are, and only the source of a newly pinned tag is downloaded.
# scripts/validate-vendor.sh checks the NuGet archive against that deps.json.
edl_ng_archive="$stage/vendor/edl-ng/edl-ng-${EDL_NG_VERSION}.tar.gz"
existing_edl_ng_archive="$repo_root/vendor/edl-ng/edl-ng-${EDL_NG_VERSION}.tar.gz"
mkdir -p "$(dirname "$edl_ng_archive")"
if [[ -r "$existing_edl_ng_archive" ]]; then
    cp "$existing_edl_ng_archive" "$edl_ng_archive"
else
    require_match "edl-ng tag" "$EDL_NG_TAG" '^v[0-9]+(\.[0-9]+)*$'
    require_match "edl-ng version" "$EDL_NG_VERSION" '^[0-9]+(\.[0-9]+)*$'
    download "${EDL_NG_REPO%.git}/archive/refs/tags/${EDL_NG_TAG}.tar.gz" \
        "$edl_ng_archive"
fi
tar -tzf "$edl_ng_archive" >/dev/null
[[ -r "$repo_root/vendor/edl-ng/nuget-packages.tgz" ]] || {
    echo "missing vendor/edl-ng/nuget-packages.tgz (the NuGet packages of edl-ng ${EDL_NG_TAG})" >&2
    exit 1
}
cp "$repo_root/vendor/edl-ng/nuget-packages.tgz" "$stage/vendor/edl-ng/nuget-packages.tgz"

# The SPI NOR write routine of dragon-q8b-edk2 is a function of Armbian's
# radxa-edk2-spinor extension, taken at the same commit as the patch queue.
# If Armbian moves or drops the file, the vendored copy keeps the package
# building and the rest of the refresh goes ahead.
armbian_edk2_extension="$stage/vendor/armbian/extensions/radxa-edk2-spinor.sh"
existing_armbian_edk2_extension="$repo_root/vendor/armbian/extensions/radxa-edk2-spinor.sh"
mkdir -p "$(dirname "$armbian_edk2_extension")"
if [[ "$hold_kernel" -eq 1 ]]; then
    cp "$existing_armbian_edk2_extension" "$armbian_edk2_extension"
elif ! download "https://raw.githubusercontent.com/armbian/build/${armbian_ref}/extensions/radxa-edk2-spinor.sh" \
        "$armbian_edk2_extension" || \
        ! grep -q '^function write_uboot_platform_mtd() {$' "$armbian_edk2_extension"; then
    echo "warning: Armbian ${armbian_ref} has no usable extensions/radxa-edk2-spinor.sh; keeping the vendored copy" >&2
    cp "$existing_armbian_edk2_extension" "$armbian_edk2_extension"
fi

overlays_archive="$stage/vendor/radxa/overlays/radxa-overlays-${radxa_overlays_ref}.tar.gz"
download "${RADXA_OVERLAYS_REPO%.git}/archive/${radxa_overlays_ref}.tar.gz" \
    "$overlays_archive"
tar -tzf "$overlays_archive" >/dev/null
archive_has_license "$overlays_archive" || {
    echo "Radxa overlays archive has no license file" >&2
    exit 1
}

# Armbian sc8280xp-edge queue: every upstream patch except the documented
# exclusions. New upstream patches are included automatically; whether they
# build is decided by scripts/verify-kernel-build.sh, not by this script.
patch_dir="$stage/vendor/armbian/sc8280xp-edge-patches"
patch_list="$stage/config/armbian-sc8280xp-edge-patches.list"
patch_manifest="$stage/config/armbian-sc8280xp-edge-patches.sha256"
mkdir -p "$patch_dir"
if [[ "$hold_kernel" -eq 1 ]]; then
    cp -a "$repo_root/vendor/armbian/sc8280xp-edge-patches/." "$patch_dir/"
    cp "$repo_root/config/armbian-sc8280xp-edge-patches.list" "$patch_list"
    cp "$repo_root/config/armbian-sc8280xp-edge-patches.sha256" "$patch_manifest"
else
    armbian_dir_json="$work_dir/armbian-dir.json"
    github_json \
        "https://api.github.com/repos/armbian/build/contents/${armbian_patch_dir}?ref=${armbian_ref}" \
        "$armbian_dir_json"
    mapfile -t upstream_patches < <(jq -r '
        .[] | select(.type == "file" and (.name | endswith(".patch"))) | .name
    ' "$armbian_dir_json" | LC_ALL=C sort)
    [[ ${#upstream_patches[@]} -gt 0 ]] || {
        echo "Armbian ${armbian_patch_dir} at ${armbian_ref} has no patches" >&2
        exit 1
    }
    declare -A excluded=() upstream_set=()
    while IFS= read -r name; do
        excluded["$name"]=1
    done < <(awk 'NF && $1 !~ /^#/ {print $1}' "$exclude_file")
    : > "$patch_list"
    for name in "${upstream_patches[@]}"; do
        upstream_set["$name"]=1
        [[ -z "${excluded[$name]:-}" ]] || continue
        # The name becomes a file name, a URL component and a manifest field.
        require_match "Armbian patch name" "$name" '^[A-Za-z0-9][A-Za-z0-9._+-]*\.patch$'
        printf '%s\n' "$name" >> "$patch_list"
    done
    for name in "${!excluded[@]}"; do
        [[ -n "${upstream_set[$name]:-}" ]] || \
            echo "warning: excluded Armbian patch no longer exists upstream: $name" >&2
    done
    : > "$patch_manifest"
    patch_base_url="https://raw.githubusercontent.com/armbian/build/${armbian_ref}/${armbian_patch_dir}"
    while IFS= read -r patch_name; do
        patch_file="$patch_dir/$patch_name"
        echo "Downloading Armbian patch $patch_name"
        download "${patch_base_url}/${patch_name}" "$patch_file"
        printf '%s  %s\n' "$(sha256_file "$patch_file")" "$patch_name" >> "$patch_manifest"
    done < "$patch_list"
fi
# Structural check only. Whether the queue still provides the Q8B board DTS
# and builds is decided by scripts/verify-kernel-build.sh, so an upstream
# reshuffle blocks the kernel candidate instead of the whole refresh.
bash "$repo_root/scripts/check-armbian-queue.sh" \
    --patch-dir "$patch_dir" --patch-list "$patch_list" --exclude "$exclude_file"

alsa_release_json="$work_dir/alsa-release.json"
download "${ALSA_UCM_API}/releases/latest" "$alsa_release_json"
alsa_version=$(jq -er '.tag_name | select(type == "string" and length > 0)' "$alsa_release_json")
# A release tag chosen upstream: it is used as a git ref, a file name and a
# value in the sourced config file.
require_match "Radxa ALSA UCM release tag" "$alsa_version" '^[A-Za-z0-9][A-Za-z0-9._+-]*$'
alsa_archive="$stage/vendor/radxa/alsa/alsa-ucm-conf-${alsa_version}.tar.gz"
existing_alsa_archive="$repo_root/vendor/radxa/alsa/alsa-ucm-conf-${alsa_version}.tar.gz"
if [[ "$alsa_version" == "$ALSA_UCM_VERSION" && -r "$existing_alsa_archive" ]]; then
    echo "Radxa ALSA UCM ${alsa_version} archive is already current"
    mkdir -p "$(dirname "$alsa_archive")"
    cp "$existing_alsa_archive" "$alsa_archive"
else
    alsa_clone="$work_dir/alsa-ucm-conf"
    echo "Cloning Radxa ALSA UCM ${alsa_version} with submodule"
    git clone --depth=1 --branch "$alsa_version" --recurse-submodules \
        "$ALSA_UCM_REPO" "$alsa_clone"
    [[ -d "$alsa_clone/src/ucm2" ]] || {
        echo "ALSA UCM git checkout is missing src/ucm2 (submodule)" >&2
        exit 1
    }
    alsa_export="$work_dir/alsa-export/alsa-ucm-conf-${alsa_version}"
    mkdir -p "$alsa_export"
    rsync -a --exclude '.git' "$alsa_clone/" "$alsa_export/"
    mkdir -p "$(dirname "$alsa_archive")"
    tar -C "$work_dir/alsa-export" -czf "$alsa_archive" "alsa-ucm-conf-${alsa_version}"
fi
archive_has_license "$alsa_archive" || {
    echo "ALSA UCM git archive has no license file" >&2
    exit 1
}

config_file="$stage/dragon-q8b.env"
cp "$repo_root/config/dragon-q8b.env" "$config_file"
replace_config "$config_file" RADXA_FIRMWARE_REF "$radxa_firmware_ref"
replace_config "$config_file" RADXA_FIRMWARE_VERSION "$radxa_firmware_version"
replace_config "$config_file" RADXA_OVERLAYS_REF "$radxa_overlays_ref"
replace_config "$config_file" EDK2_QUALCOMM_REF "$edk2_qualcomm_ref"
replace_config "$config_file" EDK2_QUALCOMM_VERSION "$edk2_qualcomm_version"
replace_config "$config_file" ARMBIAN_REF "$armbian_ref"
replace_config "$config_file" ARMBIAN_PATCH_DIR "$armbian_patch_dir"
replace_config "$config_file" ALSA_UCM_VERSION "$alsa_version"
replace_config "$config_file" FEDORA_KERNEL_COMMIT "$fedora_kernel_commit"
replace_config "$config_file" FEDORA_KERNEL_VERSION "$fedora_kernel_version"
replace_config "$config_file" FEDORA_KERNEL_NVR "$fedora_kernel_nvr"
# FastRPC comes from Fedora and the Q8B DTS from the Armbian queue; drop pins
# left by older refreshes.
for key in FASTRPC_REPO FASTRPC_TAG FASTRPC_VERSION FASTRPC_REF \
        RADXA_KERNEL_REPO RADXA_KERNEL_REF RADXA_KERNEL_BRANCH; do
    remove_config "$config_file" "$key"
done

echo "Resolving latest QAIRT Community Edition from Qualcomm Software Center"
qairt_version=$(qairt_catalog_latest)
qairt_url=$(qairt_zip_url "$qairt_version")
# The URL and version are substituted into config files with sed and awk and
# end up in a shell-sourced file, so only plain URL characters are accepted.
[[ "$qairt_url" =~ ^https://[A-Za-z0-9._/-]+$ && "$qairt_version" =~ ^[0-9]+(\.[0-9]+)+$ ]] || {
    echo "unexpected QAIRT version or download URL: $qairt_version $qairt_url" >&2
    exit 1
}
qairt_target=$QAIRT_TARGET
qairt_dsp_arch=${QAIRT_DSP_ARCH:-68}
qairt_archive_sha256=$QAIRT_ARCHIVE_SHA256
qairt_license_sha256=$QAIRT_LICENSE_SHA256
if [[ "$qairt_version" != "$QAIRT_VERSION" || ! "$qairt_archive_sha256" =~ ^[0-9a-f]{64}$ || "$qairt_archive_sha256" =~ ^0{64}$ ]]; then
    echo "Downloading QAIRT $qairt_version to verify HTP v68 runtime and checksums"
    qairt_zip="$work_dir/v${qairt_version}.zip"
    download "$qairt_url" "$qairt_zip"
    qairt_archive_sha256=$(sha256_file "$qairt_zip")
    qairt_target=$(qairt_pick_target "$qairt_zip" "$qairt_version") || {
        echo "QAIRT $qairt_version is missing Hexagon v68 or an aarch64-oe-linux-gcc* runtime" >&2
        exit 1
    }
    qairt_license_sha256=$(unzip -p "$qairt_zip" "qairt/${qairt_version}/LICENSE.pdf" | sha256sum | awk '{print $1}')
    rm -f "$qairt_zip"
fi
require_match "QAIRT target" "$qairt_target" '^[A-Za-z0-9][A-Za-z0-9._-]*$'
require_match "QAIRT DSP architecture" "$qairt_dsp_arch" '^[0-9]+$'
require_match "QAIRT archive checksum" "$qairt_archive_sha256" "$sha256_re"
require_match "QAIRT license checksum" "$qairt_license_sha256" "$sha256_re"
replace_config "$config_file" QAIRT_VERSION "$qairt_version"
replace_config "$config_file" QAIRT_DOWNLOAD_URL "$qairt_url"
replace_config "$config_file" QAIRT_ARCHIVE_SHA256 "$qairt_archive_sha256"
replace_config "$config_file" QAIRT_LICENSE_SHA256 "$qairt_license_sha256"
replace_config "$config_file" QAIRT_TARGET "$qairt_target"
replace_config "$config_file" QAIRT_DSP_ARCH "$qairt_dsp_arch"

# SHA256SUMS covers staged source inputs only. vendor/README.md is human
# documentation and must not be mixed into the integrity manifest.
manifest="$stage/vendor/SHA256SUMS"
(cd "$stage" && find vendor -type f ! -path vendor/SHA256SUMS ! -name README.md -print | LC_ALL=C sort | \
    while IFS= read -r path; do sha256sum "$path"; done) > "$manifest"

kernel_changed=0
if [[ "$fedora_kernel_commit" != "$FEDORA_KERNEL_COMMIT" || \
        "$armbian_ref" != "$ARMBIAN_REF" || \
        "$armbian_patch_dir" != "$ARMBIAN_PATCH_DIR" ]] || \
        ! cmp -s "$patch_list" "$repo_root/config/armbian-sc8280xp-edge-patches.list" || \
        ! cmp -s "$patch_manifest" "$repo_root/config/armbian-sc8280xp-edge-patches.sha256"; then
    kernel_changed=1
fi

env_file="$work_dir/current-inputs.env"
cat > "$env_file" <<EOF
FEDORA_RELEASE=$FEDORA_RELEASE
FEDORA_KERNEL_COMMIT=$fedora_kernel_commit
FEDORA_KERNEL_VERSION=$fedora_kernel_version
FEDORA_KERNEL_NVR=$fedora_kernel_nvr
RADXA_FIRMWARE_REF=$radxa_firmware_ref
RADXA_FIRMWARE_VERSION=$radxa_firmware_version
RADXA_FIRMWARE_ARCHIVE_SHA256=$(sha256_file "$firmware_archive")
RADXA_OVERLAYS_REF=$radxa_overlays_ref
RADXA_OVERLAYS_ARCHIVE_SHA256=$(sha256_file "$overlays_archive")
EDK2_QUALCOMM_REF=$edk2_qualcomm_ref
EDK2_QUALCOMM_VERSION=$edk2_qualcomm_version
EDK2_QUALCOMM_ARCHIVE_SHA256=$(sha256_file "$edk2_archive")
EDL_NG_TAG=$EDL_NG_TAG
EDL_NG_VERSION=$EDL_NG_VERSION
EDL_NG_ARCHIVE_SHA256=$(sha256_file "$edl_ng_archive")
EDL_NG_NUGET_ARCHIVE_SHA256=$(sha256_file "$stage/vendor/edl-ng/nuget-packages.tgz")
ARMBIAN_EDK2_EXTENSION_SHA256=$(sha256_file "$armbian_edk2_extension")
ALSA_UCM_VERSION=$alsa_version
ALSA_UCM_ARCHIVE=$(basename "$alsa_archive")
ALSA_UCM_ARCHIVE_SHA256=$(sha256_file "$alsa_archive")
ARMBIAN_REF=$armbian_ref
PATCH_MANIFEST_SHA256=$(sha256_file "$patch_manifest")
QAIRT_VERSION=$qairt_version
QAIRT_DOWNLOAD_URL=$qairt_url
QAIRT_ARCHIVE_SHA256=$qairt_archive_sha256
QAIRT_LICENSE_SHA256=$qairt_license_sha256
QAIRT_TARGET=$qairt_target
QAIRT_DSP_ARCH=$qairt_dsp_arch
KERNEL_CHANGED=$kernel_changed
EOF

mkdir -p "$repo_root/vendor"
for component in radxa armbian edl-ng; do
    rm -rf "${repo_root:?}/vendor/$component"
    cp -a "$stage/vendor/$component" "$repo_root/vendor/"
done
# FastRPC is no longer vendored (Fedora ships it).
rm -rf "${repo_root:?}/vendor/qualcomm"
cp "$stage/vendor/SHA256SUMS" "$repo_root/vendor/SHA256SUMS"
cp "$patch_list" "$repo_root/config/armbian-sc8280xp-edge-patches.list"
cp "$patch_manifest" "$repo_root/config/armbian-sc8280xp-edge-patches.sha256"
cp "$config_file" "$repo_root/config/dragon-q8b.env"
for qnn_source in "$repo_root/packaging/qnn/dragon-q8b-qnn-sync" "$repo_root/packaging/qnn/dragon-q8b-qnn.conf"; do
    sed -i \
        -e "s#^QAIRT_VERSION=.*#QAIRT_VERSION=$qairt_version#" \
        -e "s#^QAIRT_DOWNLOAD_URL=.*#QAIRT_DOWNLOAD_URL=$qairt_url#" \
        -e "s#^QAIRT_ARCHIVE_SHA256=.*#QAIRT_ARCHIVE_SHA256=$qairt_archive_sha256#" \
        -e "s#^QAIRT_LICENSE_SHA256=.*#QAIRT_LICENSE_SHA256=$qairt_license_sha256#" \
        -e "s#^QAIRT_TARGET=.*#QAIRT_TARGET=$qairt_target#" \
        -e "s#^QAIRT_DSP_ARCH=.*#QAIRT_DSP_ARCH=$qairt_dsp_arch#" \
        "$qnn_source"
done
bash "$repo_root/scripts/update-input-lock.sh" --env "$env_file"

changed=0
if [[ -n "$(git -C "$repo_root" status --short --untracked-files=all -- \
        vendor config/dragon-q8b.env config/armbian-sc8280xp-edge-patches.sha256 \
        config/armbian-sc8280xp-edge-patches.list packaging/inputs.lock \
        packaging/qnn)" ]]; then
    changed=1
fi
printf 'REFRESH_CHANGED=%s\n' "$changed" >> "$env_file"
if [[ -n "$output" ]]; then
    cp "$env_file" "$output"
fi

echo "Vendored source refresh complete; changed=$changed kernel_changed=$kernel_changed"
