#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: verify-kernel-build.sh --work DIR [--release N] [--compile]

Check that the pinned kernel inputs (Fedora kernel dist-git commit, Armbian
queue including the Q8B board DTS, config/kernel-local) produce a buildable
kernel source RPM, without a full kernel build:

  1. prepare-kernel-source.sh   pinned Fedora dist-git + Q8B inputs
  2. check-patch-redundancy.sh  every queued patch applies (or is upstream)
  3. build-srpms.sh kernel      Fedora %prep with the combined patch and
                                kernel-local (config merge/check), then -bs
  4. make <Q8B dtb>             the Q8B DTS compiles against the patched SoC
                                dtsi and has what the packages rely on
  5. overlays                   every overlay in config/overlays.list applies
                                to that DTB (skipped when the Radxa overlays
                                archive is not materialised from Git LFS)
  6. --compile                  compile, with Fedora's aarch64 config, every
                                directory that holds a patched C file
                                (aarch64 hosts only; no link or modpost)

DIR must not exist or be empty. The patch report is DIR/patch-status.tsv and
the kernel SRPMs are in DIR/srpms.

Exit status 75 means Fedora's dist-git or lookaside cache could not be
reached; any other failure is a problem with the kernel inputs.
EOF
}

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC1091
source "$repo_root/config/dragon-q8b.env"

work=
release=${FEDORA_RELEASE:-45}
compile=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --work) work=${2:?missing work directory}; shift 2 ;;
        --release) release=${2:?missing Fedora release}; shift 2 ;;
        --compile) compile=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done
[[ -n "$work" ]] || { usage >&2; exit 2; }
if [[ -e "$work" && -n "$(ls -A "$work" 2>/dev/null)" ]]; then
    echo "work directory is not empty: $work" >&2
    exit 2
fi
mkdir -p "$work"
work=$(cd "$work" && pwd)

step() { printf '\n==> %s\n' "$*"; }
fail() { echo "kernel gate: $*" >&2; exit 1; }

step "Preparing Fedora kernel source"
bash "$repo_root/scripts/prepare-kernel-source.sh" --release "$release" --output "$work"

step "Classifying the Armbian queue and the local patches against Fedora's patched source"
bash "$repo_root/scripts/check-patch-redundancy.sh" \
    --kernel-dir "$work/kernel" \
    --patch-dir "$work/dragon-q8b-patches" \
    --patch-list "$repo_root/config/armbian-sc8280xp-edge-patches.list" \
    --output "$work/patch-status.tsv"

step "Running Fedora %prep with the Q8B patch and kernel-local, building the SRPM"
bash "$repo_root/scripts/build-srpms.sh" \
    --release "$release" \
    --packages kernel \
    --source-dir "$work/kernel" \
    --output "$work/srpms"

step "Compiling the Q8B DTB in the prepared tree"
mapfile -t trees < <(find "$work/srpms/rpmbuild/BUILD" -mindepth 1 -maxdepth 4 -type d -name 'linux-*' \
    -exec test -f '{}/arch/arm64/boot/dts/qcom/sc8280xp-radxa-dragon-q8b.dts' \; -print)
[[ ${#trees[@]} -eq 1 ]] || fail "expected one prepared tree containing the Q8B DTS, found ${#trees[@]}"
tree=${trees[0]}
# Fedora's %prep leaves a .config in the tree, which O= builds refuse
# ("source tree is not clean"). The SRPM is already built, so build in-tree.
make -s -C "$tree" ARCH=arm64 defconfig
make -s -C "$tree" ARCH=arm64 -j"$(nproc)" "${Q8B_DTB:?}"
dtb="$tree/arch/arm64/boot/dts/$Q8B_DTB"
[[ -s "$dtb" ]] || fail "Q8B DTB was not produced"
cp "$dtb" "$work/$(basename "$dtb")"
dtb="$work/$(basename "$dtb")"
dts_out=$(dtc -I dtb -O dts "$dtb" 2>/dev/null)

# What the packages and the queue's drivers rely on in the board DTB.
dtb_has() { grep -Fq -- "$1" <<<"$dts_out"; }
# The model string is what dragon-q8b-fastrpc's board entry
# (packaging/fastrpc/dragon-q8b.yaml) is matched against.
for marker in \
    "\"${Q8B_COMPATIBLE:?}\"" \
    'model = "Radxa Dragon Q8B";' \
    '__symbols__' \
    'qcom,no-battery' \
    'qcom/sc8280xp/radxa/dragon-q8b/qcadsp8280.mbn' \
    'qcom/sc8280xp/qccdsp8280.mbn' \
    'qcom/sc8280xp/qupv3fw.elf' \
    'qcom/vpu/vpu20_p4_gen2_s6.mbn' \
    'qcom/sc8280xp/LENOVO/21BX/qcdxkmsuc8280.mbn' \
    'SC8280XP-Radxa-Dragon-Q8B' \
    'qcom,wcd9385-codec' \
    'adsp-rpc-remote-heap' \
    'st,m41t11'; do
    dtb_has "$marker" || fail "Q8B DTB lacks $marker"
done
# tc956x_pci only creates the Ethernet and GPIO devices for child nodes named
# "ethernet" and "gpio" under each PCI function; a DTS that puts the PHY
# properties on the PCI node itself gives no network interface and no error.
eth_nodes=$(dtc -I dtb -O dts "$dtb" 2>/dev/null | awk '
    /^[[:space:]]*pci@0,[01] \{/ {depth = 1; in_fn = 1; next}
    in_fn {
        if ($0 ~ /^[[:space:]]*ethernet \{/ && depth == 1) count++
        if ($0 ~ /\{[[:space:]]*$/) depth++
        if ($0 ~ /^[[:space:]]*\};/) { depth--; if (depth == 0) in_fn = 0 }
    }
    END {print count + 0}
')
[[ "$eth_nodes" -eq 2 ]] || \
    fail "expected an \"ethernet\" child node under both TC956x PCI functions, found $eth_nodes"
# Since 7.3.8 "adsprpcd audiopd" needs a remote heap on the ADSP FastRPC node
# (config/kernel-patches/0001-*). The node must point at the region.
heap_phandle=$(fdtget -t x "$dtb" /reserved-memory/adsp-rpc-remote-heap phandle 2>/dev/null || true)
heap_ref=$(fdtget -t x "$dtb" /soc@0/remoteproc@3000000/glink-edge/fastrpc memory-region 2>/dev/null || true)
[[ -n "$heap_phandle" && "$heap_ref" == "$heap_phandle" ]] || \
    fail "the ADSP FastRPC node does not reference the remote heap (memory-region=${heap_ref:-none})"
echo "Q8B DTB OK: $(basename "$dtb"), $(stat -c %s "$dtb") bytes"

step "Applying every packaged overlay to the Q8B DTB"
overlays_archive="$repo_root/vendor/radxa/overlays/radxa-overlays-${RADXA_OVERLAYS_REF:?}.tar.gz"
if ! command -v fdtoverlay >/dev/null 2>&1; then
    fail "fdtoverlay (dtc) is required for the overlay check"
elif ! tar -tzf "$overlays_archive" >/dev/null 2>&1; then
    echo "skipped: $overlays_archive is not a materialised archive (git lfs pull)"
else
    overlay_work="$work/overlays"
    mkdir -p "$overlay_work/src" "$overlay_work/built"
    tar -xzf "$overlays_archive" -C "$overlay_work/src"
    overlay_src=$(find "$overlay_work/src" -type d -path '*/arch/arm64/boot/dts/qcom/overlays' -print -quit)
    [[ -n "$overlay_src" ]] || fail "Radxa overlays archive has no qcom overlays directory"
    applied=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in ''|\#*) continue ;; esac
        name=$line
        case "$name" in
            local:*) name=${name#local:}; src="$repo_root/packaging/overlays/${name}.dtso" ;;
            *) src="$overlay_src/${name}.dtso" ;;
        esac
        [[ -f "$src" ]] || fail "overlay source not found: $name"
        cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp -I "$tree/include" \
            "$src" > "$overlay_work/built/${name}.dts"
        dtc -@ -I dts -O dtb -o "$overlay_work/built/${name}.dtbo" \
            "$overlay_work/built/${name}.dts" 2>/dev/null || fail "overlay does not compile: $name"
        fdtoverlay -i "$dtb" -o "$overlay_work/built/${name}.merged.dtb" \
            "$overlay_work/built/${name}.dtbo" 2>"$overlay_work/built/${name}.err" || {
            cat "$overlay_work/built/${name}.err" >&2
            fail "overlay does not apply to the Q8B DTB: $name"
        }
        applied=$((applied + 1))
    done < "$repo_root/config/overlays.list"
    echo "Overlays OK: $applied apply to the Q8B DTB"
fi

if [[ "$compile" -eq 1 ]]; then
    step "Compiling the patched kernel directories with Fedora's aarch64 config"
    if [[ "$(uname -m)" != aarch64 ]]; then
        echo "skipped: compile check needs an aarch64 host (this is $(uname -m))"
    else
        fedora_config="$tree/configs/kernel-${FEDORA_KERNEL_VERSION:?}-aarch64.config"
        [[ -r "$fedora_config" ]] || fail "missing Fedora aarch64 config: $fedora_config"
        mapfile -t touched < <(grep -h '^+++ b/.*\.c$' "$work/kernel/dragon-q8b-kernel.patch" | \
            sed 's#^+++ b/##' | LC_ALL=C sort -u)
        [[ ${#touched[@]} -gt 0 ]] || fail "combined patch touches no C files"
        declare -A dir_set=()
        for file in "${touched[@]}"; do
            [[ -f "$tree/$file" ]] || continue
            # Nearest directory kbuild can build: some drivers (drm/msm) list
            # objects from subdirectories in a parent Makefile.
            dir=$(dirname "$file")
            while [[ "$dir" != . && ! -f "$tree/$dir/Makefile" && ! -f "$tree/$dir/Kbuild" ]]; do
                dir=$(dirname "$dir")
            done
            [[ "$dir" != . ]] || fail "no kbuild directory found for $file"
            dir_set["$dir/"]=1
        done
        # Sorted, so a parent directory comes before its subdirectories; a
        # subdirectory is dropped because building the parent covers it, and
        # kbuild cannot build a directory and one nested in it as two targets.
        dirs=()
        while IFS= read -r dir; do
            covered=0
            for kept in "${dirs[@]}"; do
                [[ "$dir" == "$kept"* ]] && { covered=1; break; }
            done
            [[ "$covered" -eq 1 ]] || dirs+=("$dir")
        done < <(printf '%s\n' "${!dir_set[@]}" | LC_ALL=C sort)
        compile_log="$work/compile.log"
        make -s -C "$tree" ARCH=arm64 mrproper >/dev/null 2>&1
        cp "$fedora_config" "$tree/.config"
        make -s -C "$tree" ARCH=arm64 olddefconfig
        compile_failed() {
            grep -E 'error:|Error [0-9]|\*\*\*' "$compile_log" | head -40 >&2 || true
            fail "patched kernel sources do not compile: $1 (log: $compile_log)"
        }
        make -s -C "$tree" ARCH=arm64 -j"$(nproc)" modules_prepare >"$compile_log" 2>&1 || \
            compile_failed modules_prepare
        for dir in "${dirs[@]}"; do
            make -s -C "$tree" ARCH=arm64 -j"$(nproc)" "$dir" >>"$compile_log" 2>&1 || \
                compile_failed "$dir"
        done
        built=0
        not_configured=()
        for file in "${touched[@]}"; do
            if [[ -f "$tree/${file%.c}.o" ]]; then
                built=$((built + 1))
            else
                not_configured+=("$file")
            fi
        done
        echo "Compile OK: $built of ${#touched[@]} patched C files built in ${#dirs[@]} directories," \
            "$(grep -c 'warning:' "$compile_log" || true) warnings"
        if [[ ${#not_configured[@]} -gt 0 ]]; then
            echo "Not built by Fedora's config (disabled there):"
            printf '  %s\n' "${not_configured[@]}"
        fi
    fi
fi

step "Kernel inputs verified"
awk -F'\t' '$1 == "summary" {print $2}' "$work/patch-status.tsv"
ls -1 "$work/srpms"/*.src.rpm
