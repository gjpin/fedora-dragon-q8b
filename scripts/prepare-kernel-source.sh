#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: prepare-kernel-source.sh --output DIR [--release N]

Prepare a Fedora kernel dist-git checkout for a Dragon Q8B build.
Checks out the commit pinned by FEDORA_KERNEL_COMMIT in config/dragon-q8b.env.
The output directory contains a Fedora kernel source tree with the pinned
Armbian SC8280XP/Q8B patch series (which includes the Q8B board DTS) copied
aside and kernel-local from config/kernel-local. The combined COPR patch is
written later by check-patch-redundancy.sh from the REQUIRED patches.

Exit status 75 means the Fedora dist-git fetch failed (network or
infrastructure), as opposed to a problem with the pinned inputs.
EOF
}

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC1091
source "$repo_root/config/dragon-q8b.env"

ARMBIAN_REF=${ARMBIAN_REF_OVERRIDE:-$ARMBIAN_REF}
RADXA_FIRMWARE_REF=${RADXA_FIRMWARE_REF_OVERRIDE:-$RADXA_FIRMWARE_REF}
FEDORA_KERNEL_COMMIT=${FEDORA_KERNEL_COMMIT_OVERRIDE:-${FEDORA_KERNEL_COMMIT:-}}
FEDORA_KERNEL_VERSION=${FEDORA_KERNEL_VERSION_OVERRIDE:-${FEDORA_KERNEL_VERSION:-}}
UPDATE_PATCH_MANIFEST=${UPDATE_PATCH_MANIFEST:-0}
# The build id follows the release number, as in 300.q8b.<n>.fc45. It starts
# with "q8b" because rpm compares that as newer than "fc", so dnf prefers this
# kernel over the stock Fedora kernel of the same version (300.fc45) instead
# of installing the stock one next to it.
default_build_id=q8b.local
if git -C "$repo_root" rev-parse --verify HEAD >/dev/null 2>&1; then
    commit_time=$(git -C "$repo_root" show -s --format=%ct HEAD)
    commit_id=$(git -C "$repo_root" rev-parse --short=12 HEAD)
    default_build_id="q8b.${commit_time}.${commit_id}"
fi
KERNEL_BUILD_ID=${KERNEL_BUILD_ID_OVERRIDE:-$default_build_id}
[[ "$KERNEL_BUILD_ID" =~ ^[A-Za-z0-9._+]+$ ]] || {
    echo "invalid KERNEL_BUILD_ID_OVERRIDE: $KERNEL_BUILD_ID" >&2
    exit 2
}

output=
release=${FEDORA_RELEASE:-45}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --output) output=${2:?missing output directory}; shift 2 ;;
        --release) release=${2:?missing Fedora release}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ -n "$output" ]] || { usage >&2; exit 2; }

for command in git awk sed grep patch cp find mkdir sha256sum; do
    command -v "$command" >/dev/null || {
        echo "missing required command: $command" >&2
        exit 1
    }
done

kernel_local_file="$repo_root/config/kernel-local"
armbian_patch_dir="$repo_root/vendor/armbian/sc8280xp-edge-patches"
[[ -r "$kernel_local_file" ]] || {
    echo "missing kernel-local fragment: $kernel_local_file" >&2
    exit 1
}
[[ -d "$armbian_patch_dir" ]] || {
    echo "missing vendored Armbian patch directory: $armbian_patch_dir" >&2
    exit 1
}
# The Q8B board DTS comes from the Armbian queue itself; without the patch
# that creates it the kernel would have no Q8B DTB.
bash "$repo_root/scripts/check-armbian-queue.sh" \
    --patch-dir "$armbian_patch_dir" \
    --patch-list "$repo_root/config/armbian-sc8280xp-edge-patches.list" \
    --require-q8b-dts

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

mkdir -p "$output"
kernel_dir="$output/kernel"
patch_dir="$output/dragon-q8b-patches"
if [[ -e "$kernel_dir" ]]; then
    echo "refusing to overwrite existing kernel source: $kernel_dir" >&2
    exit 1
fi
mkdir -p "$patch_dir"

fedora_repo=https://src.fedoraproject.org/rpms/kernel.git
fedora_branch="f${release}"
[[ "$release" == "$FEDORA_RELEASE" ]] || {
    echo "Fedora kernel pin is for release $FEDORA_RELEASE, not $release" >&2
    exit 2
}
[[ "$FEDORA_KERNEL_COMMIT" =~ ^[0-9a-f]{40}$ ]] || {
    echo "FEDORA_KERNEL_COMMIT must be a 40-character SHA (got: ${FEDORA_KERNEL_COMMIT:-unset})" >&2
    exit 2
}
echo "Fetching Fedora kernel dist-git ${fedora_branch} at ${FEDORA_KERNEL_COMMIT}"
mkdir -p "$kernel_dir"
git -C "$kernel_dir" init --quiet
git -C "$kernel_dir" remote add origin "$fedora_repo"
fetched=0
for attempt in 1 2 3 4; do
    if git -C "$kernel_dir" fetch --depth=1 origin "$FEDORA_KERNEL_COMMIT" || \
            git -C "$kernel_dir" fetch origin "$FEDORA_KERNEL_COMMIT"; then
        fetched=1
        break
    fi
    echo "Fedora dist-git fetch failed (attempt $attempt/4)" >&2
    sleep $((attempt * 15))
done
[[ "$fetched" -eq 1 ]] || {
    echo "could not fetch Fedora kernel dist-git; treating as an infrastructure failure" >&2
    exit 75
}
git -C "$kernel_dir" checkout --quiet --detach FETCH_HEAD
fedora_commit=$(git -C "$kernel_dir" rev-parse HEAD)
[[ "$fedora_commit" == "$FEDORA_KERNEL_COMMIT" ]] || {
    echo "Fedora kernel checkout $fedora_commit does not match pin $FEDORA_KERNEL_COMMIT" >&2
    exit 1
}
fedora_kernel_version=$(awk '/^%define specrpmversion / && !seen {print $3; seen=1}' \
    "$kernel_dir/kernel.spec")
[[ -n "$fedora_kernel_version" ]] || {
    echo "could not parse Fedora kernel version" >&2
    exit 1
}
if [[ -n "$FEDORA_KERNEL_VERSION" && "$fedora_kernel_version" != "$FEDORA_KERNEL_VERSION" ]]; then
    echo "Fedora kernel version $fedora_kernel_version does not match pin $FEDORA_KERNEL_VERSION" >&2
    exit 1
fi

override_dir="$repo_root/config/armbian-sc8280xp-edge-overrides"
override_manifest="$repo_root/config/armbian-sc8280xp-edge-overrides.sha256"
manifest="$repo_root/config/armbian-sc8280xp-edge-patches.sha256"
manifest_for_build="$output/armbian-sc8280xp-edge-patches.sha256"
cp "$manifest" "$manifest_for_build"
list="$repo_root/config/armbian-sc8280xp-edge-patches.list"

while IFS= read -r patch_name; do
    [[ -z "$patch_name" || "$patch_name" == \#* ]] && continue
    destination="$patch_dir/$patch_name"
    echo "Copying vendored ${patch_name}"
    [[ -r "$armbian_patch_dir/$patch_name" ]] || {
        echo "patch listed but not vendored: $patch_name" >&2
        exit 1
    }
    cp "$armbian_patch_dir/$patch_name" "$destination"
    expected=$(awk -v name="$patch_name" '$2 == name {print $1}' "$manifest_for_build")
    [[ -n "$expected" ]] || {
        if [[ "$UPDATE_PATCH_MANIFEST" != 1 ]]; then
            echo "no checksum in manifest for $patch_name" >&2
            exit 1
        fi
        actual=$(sha256_file "$destination")
        printf '%s  %s\n' "$actual" "$patch_name" >> "$manifest_for_build"
        expected=$actual
    }
    actual=$(sha256_file "$destination")
    if [[ "$actual" != "$expected" ]]; then
        if [[ "$UPDATE_PATCH_MANIFEST" != 1 ]]; then
            echo "checksum mismatch for $patch_name: ${actual} != ${expected}" >&2
            exit 1
        fi
        echo "updating generated patch checksum for $patch_name"
        awk -v name="$patch_name" -v checksum="$actual" \
            '$2 == name {$1=checksum} {print}' "$manifest_for_build" \
            > "$manifest_for_build.tmp"
        mv "$manifest_for_build.tmp" "$manifest_for_build"
    fi
    # Reviewed rebase onto Fedora's tree, valid only for this exact upstream file.
    if [[ -r "$override_dir/$patch_name" && -r "$override_manifest" ]]; then
        rebases=$(awk -v name="$patch_name" '$1 !~ /^#/ && $2 == name {print $1}' "$override_manifest")
        if [[ "$rebases" == "$actual" ]]; then
            echo "Using reviewed Fedora rebase of ${patch_name}"
            cp "$override_dir/$patch_name" "$destination"
        else
            echo "warning: ignoring stale override for ${patch_name} (upstream changed)" >&2
        fi
    fi
done < "$list"

# Patches of this repository, applied after the Armbian queue (which creates
# the board DTS they change). check-patch-redundancy.sh classifies them like
# the queue's patches and appends them to the combined patch.
local_patch_dir="$repo_root/config/kernel-patches"
mkdir -p "$patch_dir/local"
if [[ -d "$local_patch_dir" ]]; then
    while IFS= read -r local_patch; do
        echo "Copying local $(basename "$local_patch")"
        cp "$local_patch" "$patch_dir/local/"
    done < <(find "$local_patch_dir" -maxdepth 1 -type f -name '*.patch' | LC_ALL=C sort)
fi

cp "$kernel_local_file" "$kernel_dir/kernel-local"

spec="$kernel_dir/kernel.spec"
grep -q '^Patch3003: dragon-q8b-kernel.patch$' "$spec" || \
    sed -i '/^Patch999999: linux-kernel-test.patch$/i Patch3003: dragon-q8b-kernel.patch' "$spec"
# Combined patch is non-empty (REQUIRED patches). Use ApplyPatch so Fedora does
# not skip it; ApplyOptionalPatch is only for empty files.
if grep -q '^ApplyOptionalPatch dragon-q8b-kernel.patch$' "$spec"; then
    sed -i 's/^ApplyOptionalPatch dragon-q8b-kernel.patch$/ApplyPatch dragon-q8b-kernel.patch/' "$spec"
fi
grep -q '^ApplyPatch dragon-q8b-kernel.patch$' "$spec" || \
    sed -i '/^ApplyOptionalPatch linux-kernel-test.patch$/a ApplyPatch dragon-q8b-kernel.patch' "$spec"

# Fedora's documented buildid mechanism makes the package distinguishable
# from the stock kernel while preserving the normal kernel subpackage names.
sed -i "s/^# define buildid \.local$/%define buildid .$KERNEL_BUILD_ID/" "$spec"
grep -q "^%define buildid \\.${KERNEL_BUILD_ID}$" "$spec" || {
    echo "could not set Fedora kernel buildid" >&2
    exit 1
}

cat > "$output/source-metadata.env" <<EOF
FEDORA_RELEASE=$release
FEDORA_KERNEL_BRANCH=$fedora_branch
FEDORA_KERNEL_COMMIT=$fedora_commit
FEDORA_KERNEL_VERSION=$fedora_kernel_version
RADXA_FIRMWARE_REF=$RADXA_FIRMWARE_REF
ARMBIAN_REF=$ARMBIAN_REF
KERNEL_BUILD_ID=$KERNEL_BUILD_ID
PATCH_MANIFEST=$manifest_for_build
EOF

echo "Prepared Fedora kernel source: $kernel_dir"
echo "Fedora commit: $fedora_commit"
echo "Patch manifest: $manifest"
echo "Run check-patch-redundancy.sh to write dragon-q8b-kernel.patch (REQUIRED patches + DTC_FLAGS hunk)."
