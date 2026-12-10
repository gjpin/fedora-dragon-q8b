#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: check-armbian-queue.sh --patch-dir DIR --patch-list FILE [--exclude FILE]
                              [--require-q8b-dts]

Check the Armbian sc8280xp-edge patch queue used for the Dragon Q8B kernel:
every listed patch is vendored, none is on the exclusion list, and every
reviewed override has a manifest entry.

  --require-q8b-dts  Also require that the queue creates
                     arch/arm64/boot/dts/qcom/sc8280xp-radxa-dragon-q8b.dts.
                     The board device tree comes from Armbian's queue, so a
                     kernel prepared without it has no Q8B DTB. Used by the
                     kernel build and gate, not by the plain vendor check, so
                     an upstream reshuffle blocks only the kernel candidate.
EOF
}

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
patch_dir=
patch_list=
exclude_file="$repo_root/config/armbian-sc8280xp-edge-patches.exclude"
require_q8b_dts=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --patch-dir) patch_dir=${2:?missing patch directory}; shift 2 ;;
        --patch-list) patch_list=${2:?missing patch list}; shift 2 ;;
        --exclude) exclude_file=${2:?missing exclusion list}; shift 2 ;;
        --require-q8b-dts) require_q8b_dts=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

die() { echo "armbian-queue: $*" >&2; exit 1; }
[[ -d "$patch_dir" ]] || die "missing patch directory: $patch_dir"
[[ -r "$patch_list" ]] || die "missing patch list: $patch_list"
[[ -r "$exclude_file" ]] || die "missing exclusion list: $exclude_file"

q8b_dts=arch/arm64/boot/dts/qcom/sc8280xp-radxa-dragon-q8b.dts

declare -A excluded=()
while IFS= read -r name; do
    excluded["$name"]=1
done < <(awk 'NF && $1 !~ /^#/ {print $1}' "$exclude_file")

count=0
creates_dts=0
while IFS= read -r name; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    count=$((count + 1))
    [[ -z "${excluded[$name]:-}" ]] || \
        die "$name is listed but excluded; run scripts/apply-armbian-excludes.sh"
    [[ -r "$patch_dir/$name" ]] || die "patch listed but not vendored: $name"
    # A new-file hunk: "--- /dev/null" directly followed by "+++ b/<dts>".
    if awk -v dts="+++ b/$q8b_dts" '
            prev == "--- /dev/null" && $0 == dts {found = 1}
            {prev = $0}
            END {exit !found}
        ' "$patch_dir/$name"; then
        creates_dts=$((creates_dts + 1))
    fi
done < "$patch_list"
[[ "$count" -gt 0 ]] || die "patch list is empty: $patch_list"

if [[ "$require_q8b_dts" -eq 1 ]]; then
    [[ "$creates_dts" -eq 1 ]] || \
        die "expected exactly one queued patch to create $q8b_dts, found $creates_dts"
fi

override_dir="$repo_root/config/armbian-sc8280xp-edge-overrides"
override_manifest="$repo_root/config/armbian-sc8280xp-edge-overrides.sha256"
if [[ -d "$override_dir" ]]; then
    shopt -s nullglob
    for override in "$override_dir"/*.patch; do
        name=$(basename "$override")
        awk -v name="$name" '$1 !~ /^#/ && $2 == name {found=1} END {exit !found}' \
            "$override_manifest" 2>/dev/null || die "override $name has no entry in $(basename "$override_manifest")"
    done
    shopt -u nullglob
fi
echo "Armbian queue OK: $count patches"
