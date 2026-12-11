#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: ci-smoke.sh [--engine podman|docker] [--image IMAGE] [--skip-lfs]

Run the fast, containerized portion of the GitHub Actions build locally.
This checks the Fedora tool installation, Git checkout/LFS setup, shell,
vendored inputs, and RPM spec validation without preparing or building the
kernel.
EOF
}

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
engine=
image=fedora:45
skip_lfs=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --engine) engine=${2:?missing container engine}; shift 2 ;;
        --image) image=${2:?missing container image}; shift 2 ;;
        --skip-lfs) skip_lfs=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if [[ -z "$engine" ]]; then
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        engine=docker
    elif command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
        engine=podman
    else
        echo "no usable Docker or Podman engine found" >&2
        echo "start Docker Desktop or run 'podman machine start'" >&2
        exit 1
    fi
fi

case "$engine" in
    podman|docker) command -v "$engine" >/dev/null || {
        echo "container engine not found: $engine" >&2
        exit 1
    } ;;
    *) echo "unsupported container engine: $engine" >&2; exit 2 ;;
esac

echo "Running CI smoke test with $engine and $image"

"$engine" run --rm --interactive \
    --env GITHUB_WORKSPACE=/tmp/dragon-q8b-workspace \
    --volume "$repo_root:/src:ro" \
    "$image" bash -s -- "$skip_lfs" <<'EOF'
set -Eeuo pipefail

skip_lfs=${1:?missing LFS mode}
dnf -y --disablerepo='*openh264*' install \
    bash coreutils git git-lfs findutils grep sed awk \
    fedpkg fedora-packager \
    rpm-build rpmdevtools kernel-rpm-macros systemd-rpm-macros python3-devel \
    make gcc flex bison dtc binutils openssl tar gzip xz ShellCheck

mkdir -p "$GITHUB_WORKSPACE"
cp -a /src/. "$GITHUB_WORKSPACE/"
chown -R 1001:1001 "$GITHUB_WORKSPACE"
repo_root="${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is unset}"
git config --global --add safe.directory "$repo_root"
git -C "$repo_root" rev-parse --show-toplevel
if [[ "$skip_lfs" -eq 0 ]]; then
    git -C "$repo_root" lfs install --local
    git -C "$repo_root" lfs pull
fi

cd "$repo_root"
bash -n scripts/*.sh \
    packaging/boot/dragon-q8b-bt-address \
    packaging/boot/dragon-q8b-refresh-boot \
    packaging/boot/dragon-q8b-cmdline \
    packaging/boot/dragon-q8b-thermal \
    packaging/boot/50-dragon-q8b.install \
    packaging/boot/91-dragon-q8b.install \
    packaging/boot/96-dragon-q8b.install \
    packaging/alsa/dragon-q8b-ucm-link \
    packaging/overlays/dragon-q8b-overlay \
    packaging/qnn/dragon-q8b-qnn-sync \
    packaging/qnn/dragon-q8b-qnn.sh
shellcheck scripts/*.sh \
    packaging/boot/dragon-q8b-bt-address \
    packaging/boot/dragon-q8b-refresh-boot \
    packaging/boot/dragon-q8b-cmdline \
    packaging/boot/dragon-q8b-thermal \
    packaging/boot/50-dragon-q8b.install \
    packaging/boot/91-dragon-q8b.install \
    packaging/boot/96-dragon-q8b.install \
    packaging/alsa/dragon-q8b-ucm-link \
    packaging/overlays/dragon-q8b-overlay \
    packaging/qnn/dragon-q8b-qnn-sync \
    packaging/qnn/dragon-q8b-qnn.sh
bash scripts/validate-vendor.sh
for spec in packaging/*/*.spec; do
    rpmspec --parse "$spec" >/dev/null
done

# Test detect-affected-packages functionality
test "$(bash scripts/detect-affected-packages.sh --packages "boot,fastrpc")" = "dragon-q8b-boot dragon-q8b-fastrpc"
test "$(bash scripts/detect-affected-packages.sh --packages dragon-q8b-fastrpc)" = "dragon-q8b-fastrpc"
test "$(bash scripts/detect-affected-packages.sh --files config/armbian-sc8280xp-edge-overrides.sha256)" = "kernel dragon-q8b-kernel"
test "$(bash scripts/detect-affected-packages.sh --files config/armbian-sc8280xp-edge-patches.exclude)" = "kernel dragon-q8b-kernel"
test -z "$(bash scripts/detect-affected-packages.sh --packages "none")"
test "$(bash scripts/detect-affected-packages.sh --files packaging/boot/dragon-q8b-boot.spec)" = "dragon-q8b-boot"
test "$(bash scripts/detect-affected-packages.sh --files vendor/armbian/sc8280xp-edge-patches/0001.patch)" = "kernel dragon-q8b-kernel"
test "$(bash scripts/detect-affected-packages.sh --files config/firmware.files)" = "dragon-q8b-firmware"
test "$(bash scripts/detect-affected-packages.sh --files config/kernel-local)" = "kernel dragon-q8b-kernel"
test "$(bash scripts/detect-affected-packages.sh --files config/overlays.list)" = "dragon-q8b-overlays"
test "$(bash scripts/detect-affected-packages.sh --files config/cmdline.tokens)" = "dragon-q8b-boot"
test "$(bash scripts/detect-affected-packages.sh --files packaging/kernel-meta/dragon-q8b-kernel.spec)" = "kernel dragon-q8b-kernel"
test "$(bash scripts/detect-affected-packages.sh --packages dragon-q8b-kernel)" = "kernel dragon-q8b-kernel"
test "$(bash scripts/detect-affected-packages.sh --packages non-kernel)" = "dragon-q8b-firmware dragon-q8b-boot dragon-q8b-overlays dragon-q8b-alsa-ucm dragon-q8b-fastrpc dragon-q8b-qnn dragon-q8b-support"
test "$(bash scripts/detect-affected-packages.sh --files scripts/qairt-catalog.sh)" = "dragon-q8b-qnn"
test "$(bash scripts/detect-affected-packages.sh --files packaging/alsa/dragon-q8b-ucm-link)" = "dragon-q8b-alsa-ucm"

# The device tree comes from the Armbian queue and must be in it.
bash scripts/check-armbian-queue.sh \
    --patch-dir vendor/armbian/sc8280xp-edge-patches \
    --patch-list config/armbian-sc8280xp-edge-patches.list \
    --require-q8b-dts >/dev/null
test ! -e vendor/radxa/kernel

# The thermal default must be a governor Fedora's kernel builds.
grep -Fxq 'GOVERNOR=step_wise' packaging/boot/dragon-q8b-thermal.conf
# Every forced dracut driver name is spelled as a module name.
! grep -Fq 'ufshcd_platform' packaging/boot/40-dragon-q8b.conf

# UCM link helper: a long name that is not packaged gets a symlink.
ucm_tmp=$(mktemp -d)
printf ' 0 [SC8280XPRadxaDr]: sc8280xp - SC8280XP-Radxa-Dragon-Q8B\n                      RadxaComputerCo.Ltd.-RadxaDragonQ8B-X9\n' > "$ucm_tmp/cards"
: > "$ucm_tmp/RadxaComputerCo.Ltd.-RadxaDragonQ8B.conf"
DRAGON_Q8B_UCM_DIR="$ucm_tmp" DRAGON_Q8B_ASOUND_CARDS="$ucm_tmp/cards" \
    bash packaging/alsa/dragon-q8b-ucm-link 2>/dev/null
test "$(readlink "$ucm_tmp/RadxaComputerCo.Ltd.-RadxaDragonQ8B-X9.conf")" = "RadxaComputerCo.Ltd.-RadxaDragonQ8B.conf"
printf ' 0 [Device         ]: USB-Audio - USB Audio\n                      ../../etc/passwd\n' > "$ucm_tmp/cards"
DRAGON_Q8B_UCM_DIR="$ucm_tmp" DRAGON_Q8B_ASOUND_CARDS="$ucm_tmp/cards" \
    bash packaging/alsa/dragon-q8b-ucm-link 2>/dev/null
test "$(find "$ucm_tmp" -type l | wc -l)" -eq 1
rm -rf "$ucm_tmp"

test ! -e packaging/overlays/sc8280xp-radxa-dragon-q8b-pwm-fan.dtso
! grep -Fxq 'local:sc8280xp-radxa-dragon-q8b-pwm-fan' config/overlays.list
if packaging/boot/dragon-q8b-thermal --fan-speed 3 >/dev/null 2>&1; then
    echo 'dragon-q8b-thermal unexpectedly accepted the retired --fan-speed option' >&2
    exit 1
fi

cmdline_tokens=$(mktemp)
cmdline_file=$(mktemp)
cmdline_owned=$(mktemp -u)
grub_default=$(mktemp)
q8b_cmdline() {
    DRAGON_Q8B_TOKENS_FILE="$cmdline_tokens" \
    DRAGON_Q8B_CMDLINE_FILE="$cmdline_file" \
    DRAGON_Q8B_OWNED_FILE="$cmdline_owned" \
    DRAGON_Q8B_GRUB_DEFAULT_FILE="$grub_default" \
        bash packaging/boot/dragon-q8b-cmdline "$@"
}
printf 'clk_ignore_unused\n' > "$cmdline_tokens"
printf 'root=UUID=test quiet' > "$cmdline_file"
printf 'GRUB_TIMEOUT=1\nGRUB_CMDLINE_LINUX="rhgb quiet"\nGRUB_ENABLE_BLSCFG=true\n' > "$grub_default"
touch -d '2020-01-02 03:04:05' "$grub_default"
test "$(wc -c < "$cmdline_file")" -eq 20
q8b_cmdline apply
test "$(cat "$cmdline_file")" = "root=UUID=test quiet clk_ignore_unused"
test "$(cat "$cmdline_owned")" = "clk_ignore_unused"
# grub2-mkconfig rewrites every boot entry from GRUB_CMDLINE_LINUX, so the
# token must be there too, without making the file look user-modified.
grep -Fxq 'GRUB_CMDLINE_LINUX="rhgb quiet clk_ignore_unused"' "$grub_default"
test "$(wc -l < "$grub_default")" -eq 3
test "$(date -r "$grub_default" +%Y)" = 2020
q8b_cmdline apply
grep -Fxq 'GRUB_CMDLINE_LINUX="rhgb quiet clk_ignore_unused"' "$grub_default"
q8b_cmdline remove
test "$(cat "$cmdline_file")" = "root=UUID=test quiet"
grep -Fxq 'GRUB_CMDLINE_LINUX="rhgb quiet"' "$grub_default"
test ! -e "$cmdline_owned"
# A token the administrator already set is not taken over or removed.
printf 'root=UUID=test clk_ignore_unused\n' > "$cmdline_file"
q8b_cmdline apply
test "$(cat "$cmdline_file")" = "root=UUID=test clk_ignore_unused"
test ! -e "$cmdline_owned"
grep -Fxq 'GRUB_CMDLINE_LINUX="rhgb quiet"' "$grub_default"
q8b_cmdline remove
test "$(cat "$cmdline_file")" = "root=UUID=test clk_ignore_unused"
# Other GRUB_CMDLINE_LINUX spellings.
printf 'root=UUID=test quiet' > "$cmdline_file"
printf "GRUB_CMDLINE_LINUX='a b'\n" > "$grub_default"
q8b_cmdline apply
grep -Fxq "GRUB_CMDLINE_LINUX='a b clk_ignore_unused'" "$grub_default"
q8b_cmdline remove
printf 'GRUB_CMDLINE_LINUX=""\n' > "$grub_default"
q8b_cmdline apply
grep -Fxq 'GRUB_CMDLINE_LINUX="clk_ignore_unused"' "$grub_default"
q8b_cmdline remove
printf 'GRUB_TIMEOUT=1\n' > "$grub_default"
q8b_cmdline apply
grep -Fxq 'GRUB_CMDLINE_LINUX="clk_ignore_unused"' "$grub_default"
q8b_cmdline remove
# An assignment this tool cannot parse is left untouched.
printf 'GRUB_CMDLINE_LINUX="a $(echo b)" # note\n' > "$grub_default"
q8b_cmdline apply 2>/dev/null
grep -Fxq 'GRUB_CMDLINE_LINUX="a $(echo b)" # note' "$grub_default"
q8b_cmdline remove 2>/dev/null
rm -f "$cmdline_tokens" "$cmdline_file" "$cmdline_owned" "$grub_default"

# refresh-boot: Fedora's GRUB stops reading a BLS entry at its first blank
# line, so the devicetree line must sit before it (after initrd), exactly once.
# The installed DTB carries the marker that keeps Radxa's UEFI from rewriting it.
bls_root=$(mktemp -d)
bls_kver=7.0.0-1.dragonq8b.smoke.aarch64
bls_dtb=sc8280xp-radxa-dragon-q8b.dtb
mkdir -p "$bls_root/usr/lib/modules/$bls_kver/dtb/qcom" "$bls_root/boot/loader/entries"
: > "$bls_root/usr/lib/modules/$bls_kver/vmlinuz"
printf '/dts-v1/;\n/ { compatible = "radxa,dragon-q8b", "qcom,sc8280xp"; };\n' |
    dtc -q -I dts -O dtb -o "$bls_root/usr/lib/modules/$bls_kver/dtb/qcom/$bls_dtb" -
bls_entry="$bls_root/boot/loader/entries/smoke-$bls_kver.conf"
printf 'title Smoke\nversion %s\nlinux /vmlinuz-%s\ninitrd /initramfs-%s.img\noptions root=UUID=smoke\ngrub_class fedora\n\ndevicetree /stale.dtb\n' \
    "$bls_kver" "$bls_kver" "$bls_kver" > "$bls_entry"
DRAGON_Q8B_ROOT="$bls_root" bash packaging/boot/dragon-q8b-refresh-boot --kernel-version "$bls_kver"
test "$(sed -n 5p "$bls_entry")" = "devicetree /dtb-$bls_kver/qcom/$bls_dtb"
test "$(grep -c '^devicetree ' "$bls_entry")" -eq 1
test "$(fdtget "$bls_root/boot/dtb-$bls_kver/qcom/$bls_dtb" /chosen radxa,dtb-fixup-applied)" = 1
test "$(fdtget "$bls_root/boot/dtb-$bls_kver/qcom/$bls_dtb" / compatible)" = "radxa,dragon-q8b qcom,sc8280xp"
cp "$bls_entry" "$bls_root/entry.before"
DRAGON_Q8B_ROOT="$bls_root" bash packaging/boot/dragon-q8b-refresh-boot --kernel-version "$bls_kver"
cmp -s "$bls_entry" "$bls_root/entry.before"
# No initrd: the line follows linux.
printf 'title Smoke\nlinux /boot/vmlinuz-%s\noptions root=UUID=smoke\n\n' "$bls_kver" > "$bls_entry"
DRAGON_Q8B_ROOT="$bls_root" bash packaging/boot/dragon-q8b-refresh-boot --kernel-version "$bls_kver"
test "$(sed -n 3p "$bls_entry")" = "devicetree /boot/dtb-$bls_kver/qcom/$bls_dtb"
rm -rf "$bls_root"

qnn_pkg_conf=$(mktemp)
qnn_local_conf=$(mktemp)
printf 'QAIRT_VERSION=9.9.9.999999\n' > "$qnn_pkg_conf"
test "$(QNN_PACKAGED_CONF="$qnn_pkg_conf" QNN_CONFIG_FILE=/dev/null \
    packaging/qnn/dragon-q8b-qnn-sync status | awk -F' : ' '/Configured QAIRT version/{print $2}')" = "9.9.9.999999"
printf 'QAIRT_VERSION=8.8.8.888888\n' > "$qnn_local_conf"
test "$(QNN_PACKAGED_CONF="$qnn_pkg_conf" QNN_CONFIG_FILE="$qnn_local_conf" \
    packaging/qnn/dragon-q8b-qnn-sync status | awk -F' : ' '/Configured QAIRT version/{print $2}')" = "8.8.8.888888"
rm -f "$qnn_pkg_conf" "$qnn_local_conf"
if packaging/qnn/dragon-q8b-qnn-sync install >/dev/null 2>&1; then
    echo "QNN installer accepted installation without explicit license acceptance" >&2
    exit 1
fi
install_err=$(packaging/qnn/dragon-q8b-qnn-sync install 2>&1 || true)
grep -Fq -- '--accept-license' <<<"$install_err"

smoke_rpm_topdir=$(mktemp -d)
mkdir -p "$smoke_rpm_topdir"/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}
# shellcheck disable=SC1091
source config/dragon-q8b.env
cp packaging/firmware/dragon-q8b-firmware.spec "$smoke_rpm_topdir/SPECS/"
# Same pin substitution as build-srpms.sh; the spec defaults are placeholders.
sed -i \
    -e "s/^%global _source_firmware_ref .*/%global _source_firmware_ref $RADXA_FIRMWARE_REF/" \
    -e "s/^%global _source_firmware_version .*/%global _source_firmware_version $RADXA_FIRMWARE_VERSION/" \
    "$smoke_rpm_topdir/SPECS/dragon-q8b-firmware.spec"
cp "vendor/radxa/firmware/radxa-firmware-${RADXA_FIRMWARE_REF}.tar.gz" "$smoke_rpm_topdir/SOURCES/"
cp config/firmware.files "$smoke_rpm_topdir/SOURCES/"
rpmbuild -bb --define "_topdir $smoke_rpm_topdir" "$smoke_rpm_topdir/SPECS/dragon-q8b-firmware.spec" >/dev/null
fw_rpm=$(find "$smoke_rpm_topdir/RPMS" -type f -name 'dragon-q8b-firmware-*.rpm' ! -name '*.src.rpm' -print -quit)
[[ -n "$fw_rpm" ]]
fw_files=$(rpm -qpl "$fw_rpm")
grep -Fxq '/usr/lib/firmware/qcom/sc8280xp/radxa/dragon-q8b/qcadsp8280.mbn' <<<"$fw_files"
grep -Fxq '/usr/lib/firmware/qcom/sc8280xp/qccdsp8280.mbn' <<<"$fw_files"
grep -q '/usr/share/qcom/sc8280xp/radxa/dragon-q8b/dsp' <<<"$fw_files"
# Board-specific parent directories are owned, Fedora's are not.
grep -Fxq '/usr/share/qcom' <<<"$fw_files"
grep -Fxq '/usr/lib/firmware/qcom/sc8280xp/radxa/dragon-q8b' <<<"$fw_files"
! grep -Fxq '/usr/lib/firmware/qcom/sc8280xp' <<<"$fw_files"
if grep -Eq 'qcdxkmsuc8280\.mbn|LENOVO/21BX|/qcom/vpu/|-tplg\.bin$' <<<"$fw_files"; then
    echo "firmware RPM must not own or shadow Fedora qcom-firmware blobs" >&2
    exit 1
fi

cp packaging/boot/dragon-q8b-boot.spec "$smoke_rpm_topdir/SPECS/"
find packaging/boot -maxdepth 1 -type f ! -name '*.spec' -exec cp {} "$smoke_rpm_topdir/SOURCES/" \;
cp config/cmdline.tokens "$smoke_rpm_topdir/SOURCES/cmdline.tokens"
rpmbuild -bb --define "_topdir $smoke_rpm_topdir" "$smoke_rpm_topdir/SPECS/dragon-q8b-boot.spec" >/dev/null
boot_rpm=$(find "$smoke_rpm_topdir/RPMS" -type f -name 'dragon-q8b-boot-*.rpm' ! -name '*.src.rpm' -print -quit)
[[ -n "$boot_rpm" ]]
grep -Fxq '/usr/lib/dragon-q8b/cmdline.tokens' <<<"$(rpm -qpl "$boot_rpm")"
grep -Fxq '/usr/libexec/dragon-q8b-cmdline' <<<"$(rpm -qpl "$boot_rpm")"
# The default-entry guard must run after Fedora's 95-set-boot-entry.install.
grep -Fxq '/usr/lib/kernel/install.d/96-dragon-q8b.install' <<<"$(rpm -qpl "$boot_rpm")"
grep -Fxq '/usr/lib/udev/rules.d/85-dragon-q8b-thermal.rules' <<<"$(rpm -qpl "$boot_rpm")"
if grep -q 'tmpfiles.d' <<<"$(rpm -qpl "$boot_rpm")"; then
    echo "boot RPM must not write a thermal governor from tmpfiles.d" >&2
    exit 1
fi
if grep -Eq 'kernel/cmdline(\.d)?' <<<"$(rpm -qpl "$boot_rpm")"; then
    echo "boot RPM must not ship /usr/lib/kernel/cmdline or cmdline.d" >&2
    exit 1
fi

cp packaging/alsa/dragon-q8b-alsa-ucm.spec "$smoke_rpm_topdir/SPECS/"
sed -i "s/^%global alsa_ucm_version .*/%global alsa_ucm_version $ALSA_UCM_VERSION/" \
    "$smoke_rpm_topdir/SPECS/dragon-q8b-alsa-ucm.spec"
find packaging/alsa -maxdepth 1 -type f ! -name '*.spec' -exec cp {} "$smoke_rpm_topdir/SOURCES/" \;
cp "vendor/radxa/alsa/alsa-ucm-conf-${ALSA_UCM_VERSION}.tar.gz" "$smoke_rpm_topdir/SOURCES/"
rpmbuild -bb --define "_topdir $smoke_rpm_topdir" "$smoke_rpm_topdir/SPECS/dragon-q8b-alsa-ucm.spec" >/dev/null
alsa_rpm=$(find "$smoke_rpm_topdir/RPMS" -type f -name 'dragon-q8b-alsa-ucm-*.rpm' -print -quit)
alsa_files=$(rpm -qpl "$alsa_rpm")
grep -Fxq '/usr/share/alsa/ucm2/Qualcomm/sc8280xp/Radxa-Dragon-Q8B.conf' <<<"$alsa_files"
grep -Fxq '/usr/libexec/dragon-q8b-ucm-link' <<<"$alsa_files"
grep -Fxq '/usr/share/alsa/ucm2/conf.d/sc8280xp/SC8280XP-Radxa-Dragon-Q8B.conf' <<<"$alsa_files"
if grep -q '^/etc/alsa' <<<"$alsa_files"; then
    echo "UCM files must be under /usr/share/alsa/ucm2 (alsa-lib never reads /etc/alsa/ucm2)" >&2
    exit 1
fi

cp packaging/fastrpc/dragon-q8b-fastrpc.spec "$smoke_rpm_topdir/SPECS/"
find packaging/fastrpc -maxdepth 1 -type f ! -name '*.spec' -exec cp {} "$smoke_rpm_topdir/SOURCES/" \;
rpmbuild -bb --define "_topdir $smoke_rpm_topdir" "$smoke_rpm_topdir/SPECS/dragon-q8b-fastrpc.spec" >/dev/null

cp packaging/qnn/dragon-q8b-qnn.spec "$smoke_rpm_topdir/SPECS/"
find packaging/qnn -maxdepth 1 -type f ! -name '*.spec' -exec cp {} "$smoke_rpm_topdir/SOURCES/" \;
rpmbuild -bb --define "_topdir $smoke_rpm_topdir" "$smoke_rpm_topdir/SPECS/dragon-q8b-qnn.spec" >/dev/null
packaging/qnn/dragon-q8b-qnn-sync --help >/dev/null
grep -Fq "$QAIRT_DOWNLOAD_URL" <<<"$(packaging/qnn/dragon-q8b-qnn-sync license)"
grep -Fq "Configured QAIRT version : $QAIRT_VERSION" <<<"$(packaging/qnn/dragon-q8b-qnn-sync status)"
qnn_rpm=$(find "$smoke_rpm_topdir/RPMS" -name 'dragon-q8b-qnn-*.rpm' | head -n 1)
grep -Fxq '/usr/lib/dragon-q8b/qnn.conf' <<<"$(rpm -qpl "$qnn_rpm")"
grep -Fq '/etc/dragon-q8b/qnn.conf' <<<"$(rpm -qpc "$qnn_rpm")"
if grep -Fq '/usr/lib/dragon-q8b/qnn.conf' <<<"$(rpm -qpc "$qnn_rpm")"; then
    echo "packaged QAIRT pin must not be %config" >&2
    exit 1
fi

cp packaging/meta/dragon-q8b-support.spec "$smoke_rpm_topdir/SPECS/"
find packaging/meta -maxdepth 1 -type f ! -name '*.spec' -exec cp {} "$smoke_rpm_topdir/SOURCES/" \;
rpmbuild -bb --define "_topdir $smoke_rpm_topdir" "$smoke_rpm_topdir/SPECS/dragon-q8b-support.spec" >/dev/null

rm -rf "$smoke_rpm_topdir"

# Test selective build-srpms
smoke_srpm_dir=$(mktemp -d)
bash scripts/build-srpms.sh --packages "dragon-q8b-boot dragon-q8b-fastrpc" --output "$smoke_srpm_dir"
bash scripts/validate-srpms.sh "$smoke_srpm_dir"
test -f "$smoke_srpm_dir"/dragon-q8b-boot-*.src.rpm
test -f "$smoke_srpm_dir"/dragon-q8b-fastrpc-*.src.rpm
test ! -f "$smoke_srpm_dir"/dragon-q8b-firmware-*.src.rpm
rm -rf "$smoke_srpm_dir"

bash scripts/prepare-kernel-source.sh --help >/dev/null
bash scripts/build-srpms.sh --help >/dev/null
bash scripts/validate-e2e.sh --help >/dev/null
bash scripts/test-e2e-qemu.sh --help >/dev/null
test "$(wc -l < config/armbian-sc8280xp-edge-patches.list)" -eq \
    "$(wc -l < config/armbian-sc8280xp-edge-patches.sha256)"
echo "CI smoke test passed"
EOF
