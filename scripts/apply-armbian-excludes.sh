#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: apply-armbian-excludes.sh

Apply config/armbian-sc8280xp-edge-patches.exclude to the vendored Armbian
queue without any network access: every patch named there is removed from
vendor/armbian/sc8280xp-edge-patches, config/armbian-sc8280xp-edge-patches.list,
config/armbian-sc8280xp-edge-patches.sha256 and vendor/SHA256SUMS, and
packaging/inputs.lock is updated to the new manifest checksum.

Use it after adding a patch to the exclusion file (for example to unblock a
kernel refresh pull request). Removing a name from the exclusion file needs
the patch itself, which scripts/refresh-vendor.sh downloads.
EOF
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    '') ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
esac

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
exclude_file="$repo_root/config/armbian-sc8280xp-edge-patches.exclude"
patch_dir="$repo_root/vendor/armbian/sc8280xp-edge-patches"
patch_list="$repo_root/config/armbian-sc8280xp-edge-patches.list"
patch_manifest="$repo_root/config/armbian-sc8280xp-edge-patches.sha256"
vendor_manifest="$repo_root/vendor/SHA256SUMS"
lock="$repo_root/packaging/inputs.lock"

for file in "$exclude_file" "$patch_list" "$patch_manifest" "$vendor_manifest" "$lock"; do
    [[ -r "$file" ]] || { echo "missing $file" >&2; exit 1; }
done
[[ -d "$patch_dir" ]] || { echo "missing $patch_dir" >&2; exit 1; }

sha256_file() { sha256sum "$1" | awk '{print $1}'; }

removed=0
while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    if [[ -e "$patch_dir/$name" ]]; then
        rm -f "$patch_dir/$name"
        echo "excluded $name"
        removed=$((removed + 1))
    fi
done < <(awk 'NF && $1 !~ /^#/ {print $1}' "$exclude_file")

# The list, the manifest and the vendor checksum file follow the vendored
# directory, so they are rebuilt from it rather than edited line by line.
tmp_list=$(mktemp "$patch_list.XXXXXX")
tmp_manifest=$(mktemp "$patch_manifest.XXXXXX")
tmp_vendor=$(mktemp "$vendor_manifest.XXXXXX")
trap 'rm -f "$tmp_list" "$tmp_manifest" "$tmp_vendor"' EXIT

(cd "$patch_dir" && for patch in *.patch; do
    [[ -f "$patch" ]] && printf '%s\n' "$patch"
done) | LC_ALL=C sort > "$tmp_list"
[[ -s "$tmp_list" ]] || { echo "no patches left in $patch_dir" >&2; exit 1; }
while IFS= read -r name; do
    printf '%s  %s\n' "$(sha256_file "$patch_dir/$name")" "$name"
done < "$tmp_list" > "$tmp_manifest"

# Keep the checksum of every other vendored file that still exists (the Radxa
# archives are Git LFS files and may not be materialised here); regenerate
# only the Armbian patch lines.
{
    while read -r checksum path; do
        [[ -n "$path" && "$path" != vendor/armbian/sc8280xp-edge-patches/* ]] || continue
        [[ -e "$repo_root/$path" ]] && printf '%s  %s\n' "$checksum" "$path"
    done < "$vendor_manifest"
    while IFS= read -r name; do
        printf '%s  vendor/armbian/sc8280xp-edge-patches/%s\n' \
            "$(sha256_file "$patch_dir/$name")" "$name"
    done < "$tmp_list"
} | LC_ALL=C sort -k2 > "$tmp_vendor"

chmod 0644 "$tmp_list" "$tmp_manifest" "$tmp_vendor"
mv "$tmp_list" "$patch_list"
mv "$tmp_manifest" "$patch_manifest"
mv "$tmp_vendor" "$vendor_manifest"
trap - EXIT

manifest_sha=$(sha256_file "$patch_manifest")
MANIFEST_SHA=$manifest_sha awk '
    /^patch_manifest_sha256:/ {print "patch_manifest_sha256: \"" ENVIRON["MANIFEST_SHA"] "\""; found = 1; next}
    {print}
    END {if (!found) print "patch_manifest_sha256: \"" ENVIRON["MANIFEST_SHA"] "\""}
' "$lock" > "$lock.tmp"
mv "$lock.tmp" "$lock"

bash "$repo_root/scripts/check-armbian-queue.sh" \
    --patch-dir "$patch_dir" --patch-list "$patch_list" --exclude "$exclude_file"
echo "Armbian queue regenerated: $(wc -l < "$patch_list") patches, $removed newly excluded"
