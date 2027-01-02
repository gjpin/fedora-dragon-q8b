#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: ci-checks.sh

Run the fast checks that gate every build: shell syntax and ShellCheck, the
vendored inputs, the RPM specs, the helper scripts' unit tests, and a source
and binary build of every support package (everything except the kernel) with
checks on what the packages contain.

GitHub Actions runs this on every pull request and push, and the vendor
refresh runs it before it commits new upstream inputs. It needs a Fedora
system with the build tools installed; scripts/ci-smoke.sh runs it in a
Fedora container from any host.
USAGE
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    '') ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
esac

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_root"

for command in shellcheck rpmbuild rpmspec rpm git dtc fdtget dotnet setsid sfdisk partx; do
    command -v "$command" >/dev/null || {
        echo "missing required command: $command" >&2
        exit 1
    }
done

step() { printf '\n==> %s\n' "$*"; }
fail() { echo "ci-checks: $*" >&2; exit 1; }
# Succeeds when the command fails; its output is discarded.
fails() { ! "$@" >/dev/null 2>&1; }

work=$(mktemp -d -t dragon-q8b-ci-checks.XXXXXX)
trap 'rm -rf "$work"' EXIT

# Every shell program in the repository, in one place.
shell_sources=(
    scripts/*.sh
    packaging/boot/dragon-q8b-bt-address
    packaging/boot/dragon-q8b-refresh-boot
    packaging/boot/dragon-q8b-cmdline
    packaging/boot/50-dragon-q8b.install
    packaging/boot/91-dragon-q8b.install
    packaging/boot/96-dragon-q8b.install
    packaging/alsa/dragon-q8b-ucm-link
    packaging/overlays/dragon-q8b-overlay
    packaging/edk2/dragon-q8b-edk2-update
    packaging/qnn/dragon-q8b-qnn-sync
    packaging/qnn/dragon-q8b-qnn.sh
)

step "Shell syntax and ShellCheck"
for source_file in "${shell_sources[@]}"; do
    case "$source_file" in
        *.sh) [[ "$(head -n1 "$source_file")" == '#!'*bash* ]] || continue ;;
    esac
    bash -n "$source_file"
done
shellcheck "${shell_sources[@]}"

step "Vendored inputs and specs"
bash scripts/validate-vendor.sh
for spec in packaging/*/*.spec; do
    rpmspec --parse "$spec" >/dev/null
done
# The device tree comes from the Armbian queue and must be in it.
bash scripts/check-armbian-queue.sh \
    --patch-dir vendor/armbian/sc8280xp-edge-patches \
    --patch-list config/armbian-sc8280xp-edge-patches.list \
    --require-q8b-dts >/dev/null
test ! -e vendor/radxa/kernel
# This repository's own kernel patches (applied after the Armbian queue).
for local_patch in config/kernel-patches/*.patch; do
    [[ -e "$local_patch" ]] || continue
    grep -q '^Subject: ' "$local_patch" || fail "$local_patch has no Subject line"
    grep -q '^diff --git a/' "$local_patch" || fail "$local_patch is not a git diff"
done
test "$(wc -l < config/armbian-sc8280xp-edge-patches.list)" -eq \
    "$(wc -l < config/armbian-sc8280xp-edge-patches.sha256)"
for script in prepare-kernel-source build-srpms detect-affected-packages validate-e2e \
        test-e2e-qemu verify-kernel-build refresh-vendor propose-refresh; do
    bash "scripts/$script.sh" --help >/dev/null
done

step "Package selection"
detect() { bash scripts/detect-affected-packages.sh "$@"; }
test "$(detect --packages "boot,fastrpc")" = "dragon-q8b-boot dragon-q8b-fastrpc"
test "$(detect --packages dragon-q8b-fastrpc)" = "dragon-q8b-fastrpc"
test "$(detect --files config/armbian-sc8280xp-edge-overrides.sha256)" = "kernel dragon-q8b-kernel"
test "$(detect --files config/armbian-sc8280xp-edge-patches.exclude)" = "kernel dragon-q8b-kernel"
test -z "$(detect --packages "none")"
test "$(detect --files packaging/boot/dragon-q8b-boot.spec)" = "dragon-q8b-boot"
test "$(detect --files vendor/armbian/sc8280xp-edge-patches/0001.patch)" = "kernel dragon-q8b-kernel"
test "$(detect --files config/firmware.files)" = "dragon-q8b-firmware"
test "$(detect --files config/kernel-local)" = "kernel dragon-q8b-kernel"
test "$(detect --files config/kernel-patches/0001-example.patch)" = "kernel dragon-q8b-kernel"
test "$(detect --files config/overlays.list)" = "dragon-q8b-overlays"
test "$(detect --files config/cmdline.tokens)" = "dragon-q8b-boot"
test "$(detect --files packaging/kernel-meta/dragon-q8b-kernel.spec)" = "kernel dragon-q8b-kernel"
test "$(detect --packages dragon-q8b-kernel)" = "kernel dragon-q8b-kernel"
test "$(detect --packages non-kernel)" = "dragon-q8b-firmware dragon-q8b-boot dragon-q8b-overlays dragon-q8b-alsa-ucm dragon-q8b-fastrpc edl-ng dragon-q8b-edk2 dragon-q8b-qnn dragon-q8b-support"
test "$(detect --files scripts/qairt-catalog.sh)" = "dragon-q8b-qnn"
test "$(detect --files packaging/alsa/dragon-q8b-ucm-link)" = "dragon-q8b-alsa-ucm"
test "$(detect --files packaging/fastrpc/dragon-q8b.yaml)" = "dragon-q8b-fastrpc"
test "$(detect --files packaging/edk2/dragon-q8b-edk2-update)" = "dragon-q8b-edk2"
test "$(detect --files vendor/radxa/edk2/edk2-qualcomm-0.tar.gz)" = "dragon-q8b-edk2"
# The SPI NOR write routine comes from Armbian but is not a kernel input.
test "$(detect --files vendor/armbian/extensions/radxa-edk2-spinor.sh)" = "dragon-q8b-edk2"
test "$(detect --files vendor/edl-ng/nuget-packages.tgz packaging/edl-ng/edl-ng.spec)" = "edl-ng"
# Lock keys map to their own packages: new firmware images or a new edl-ng
# must not rebuild (and publish) the kernel.
lock_repo="$work/lock-repo"
mkdir -p "$lock_repo/packaging"
git -C "$lock_repo" init -q
lock_commit() {
    printf '%s\n' "$@" > "$lock_repo/packaging/inputs.lock"
    git -C "$lock_repo" add packaging/inputs.lock
    git -C "$lock_repo" -c user.name=ci -c user.email=ci@example.invalid commit -qm lock
}
detect_lock() { (cd "$lock_repo" && bash "$repo_root/scripts/detect-affected-packages.sh" --base HEAD~1 --head HEAD); }
lock_commit 'edk2_qualcomm_ref: "a"' 'armbian_edk2_extension_sha256: "a"' 'edl_ng_archive_sha256: "a"' 'armbian_ref: "a"'
lock_commit 'edk2_qualcomm_ref: "b"' 'armbian_edk2_extension_sha256: "b"' 'edl_ng_archive_sha256: "a"' 'armbian_ref: "a"'
test "$(detect_lock)" = "dragon-q8b-edk2"
lock_commit 'edk2_qualcomm_ref: "b"' 'armbian_edk2_extension_sha256: "b"' 'edl_ng_archive_sha256: "b"' 'armbian_ref: "a"'
test "$(detect_lock)" = "edl-ng"
lock_commit 'edk2_qualcomm_ref: "b"' 'armbian_edk2_extension_sha256: "b"' 'edl_ng_archive_sha256: "b"' 'armbian_ref: "b"'
test "$(detect_lock)" = "kernel dragon-q8b-kernel"
# Changing only ARMBIAN_PATCH_DIR / ARMBIAN_PATCH_DIR_PREFIX in dragon-q8b.env
# (used by refresh-vendor.sh) must not rebuild the kernel; ARMBIAN_REF does.
mkdir -p "$lock_repo/config"
env_commit() {
    printf '%s\n' "$@" > "$lock_repo/config/dragon-q8b.env"
    git -C "$lock_repo" add config/dragon-q8b.env
    git -C "$lock_repo" -c user.name=ci -c user.email=ci@example.invalid commit -qm env
}
env_commit 'ARMBIAN_REF=aaa' 'ARMBIAN_PATCH_DIR=patch/kernel/archive/sc8280xp-edge'
env_commit 'ARMBIAN_REF=aaa' 'ARMBIAN_PATCH_DIR_PREFIX=patch/kernel/archive/sc8280xp-' 'ARMBIAN_PATCH_DIR=patch/kernel/archive/sc8280xp-7.3'
test -z "$(detect_lock)"
env_commit 'ARMBIAN_REF=bbb' 'ARMBIAN_PATCH_DIR_PREFIX=patch/kernel/archive/sc8280xp-' 'ARMBIAN_PATCH_DIR=patch/kernel/archive/sc8280xp-7.3'
test "$(detect_lock)" = "kernel dragon-q8b-kernel"
# A misspelt package name is an error, not an empty selection.
fails detect --packages kernal || fail "detect-affected-packages.sh accepted an unknown package"
fails detect --packages "boot,nonsense" || fail "detect-affected-packages.sh accepted an unknown package"
fails detect --packages "all,nonsense" || fail "detect-affected-packages.sh accepted an unknown package next to all"
fails detect --packages "none kernal" || fail "detect-affected-packages.sh accepted an unknown package next to none"
fails detect --packages "auto,kernal" || fail "detect-affected-packages.sh accepted an unknown package next to auto"
fails bash scripts/build-srpms.sh --output "$work/typo" --packages kernal || \
    fail "build-srpms.sh accepted an unknown package"
fails bash scripts/validate-srpms.sh "$work" || fail "validate-srpms.sh accepted a directory without SRPMs"

step "Refresh proposals"
# A copy of the scripts in a scratch repository with a remote of its own; gh
# is replaced by a recorder.
proposal="$work/proposal"
mkdir -p "$proposal/bin" "$proposal/repo/scripts" "$proposal/repo/config" \
    "$proposal/repo/vendor/radxa" "$proposal/repo/packaging/qnn"
cat > "$proposal/bin/gh" <<'GH'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >> "$GH_LOG"
case "$1 $2" in
    "pr list") cat "$GH_OPEN" 2>/dev/null || true ;;
    "pr create") echo 7 > "$GH_OPEN" ;;
    "pr close") rm -f "$GH_OPEN" ;;
esac
GH
chmod +x "$proposal/bin/gh"
cp scripts/propose-refresh.sh scripts/detect-affected-packages.sh "$proposal/repo/scripts/"
cp config/dragon-q8b.env config/armbian-sc8280xp-edge-patches.list \
    config/armbian-sc8280xp-edge-patches.sha256 "$proposal/repo/config/"
cp packaging/inputs.lock "$proposal/repo/packaging/"
echo firmware > "$proposal/repo/vendor/radxa/firmware"
echo qnn > "$proposal/repo/packaging/qnn/placeholder"
git init -q --bare "$proposal/remote.git"
(
    cd "$proposal/repo"
    export PATH="$proposal/bin:$PATH" GH_LOG="$proposal/gh.log" GH_OPEN="$proposal/open"
    propose() { bash scripts/propose-refresh.sh "$@"; }
    push() {
        propose push --branch bot/vendor-refresh --title 'Refresh' --message 'chore: refresh' \
            --kernel-result unchanged | tail -n 1
    }
    # What a night's refresh leaves behind: main as it is upstream, plus pins.
    night() {
        git switch -q --force main
        git reset -q --hard origin/main
        git clean -fdq
        sed -i "s/^ALSA_UCM_VERSION=.*/ALSA_UCM_VERSION=$1/" config/dragon-q8b.env
    }
    remote_branch() { git -C "$proposal/remote.git" rev-parse --verify -q "$1"; }
    git init -q -b main .
    git config user.name Maintainer
    git config user.email maintainer@example.org
    git add -A
    git commit -q -m base
    git remote add origin "$proposal/remote.git"
    git push -q origin main
    git fetch -q origin
    main_before=$(remote_branch main)

    fails propose changed || fail "propose-refresh.sh: a clean tree counts as changed"
    test "$(push)" = current
    night 9.9.1
    propose changed
    test "$(propose status --branch bot/vendor-refresh)" = absent
    test -z "$(git diff --cached --name-only)" || fail "propose-refresh.sh status touched the index"
    test "$(push)" = pushed
    test "$(remote_branch main)" = "$main_before" || fail "propose-refresh.sh moved main"
    test "$(git -C "$proposal/remote.git" log -1 --format=%ae bot/vendor-refresh)" = \
        '41898282+github-actions[bot]@users.noreply.github.com'
    grep -q '^gh pr create --base main --head bot/vendor-refresh ' "$GH_LOG"
    # An ALSA UCM bump is not a kernel rebuild: only changed pins count, not
    # the pins next to them in the diff.
    test "$(bash scripts/detect-affected-packages.sh --base HEAD~1 --head HEAD)" = dragon-q8b-alsa-ucm

    # The next night finds the same upstream state: nothing is pushed again.
    night 9.9.1
    test "$(propose status --branch bot/vendor-refresh)" = same
    test "$(push)" = unchanged
    # Upstream moved on: the branch is replaced and its pull request updated.
    night 9.9.2
    test "$(propose status --branch bot/vendor-refresh)" = different
    test "$(push)" = pushed
    grep -q '^gh pr edit 7 ' "$GH_LOG"

    # A maintainer's commit on the branch is never overwritten or deleted.
    git switch -q --force -C fix origin/bot/vendor-refresh
    echo fix > vendor/radxa/fix
    git add -A
    git commit -q -m 'maintainer fix'
    git push -q origin HEAD:bot/vendor-refresh
    kept=$(remote_branch bot/vendor-refresh)
    night 9.9.3
    test "$(push)" = manual
    test "$(remote_branch bot/vendor-refresh)" = "$kept" ||
        fail "propose-refresh.sh replaced a maintainer's branch"
    propose close --branch bot/vendor-refresh --comment obsolete
    test -e "$GH_OPEN" || fail "propose-refresh.sh closed a pull request with a maintainer's commits"

    # Without such commits an obsolete pull request is closed.
    git push -q --force origin "$kept~1:refs/heads/bot/vendor-refresh"
    propose close --branch bot/vendor-refresh --comment obsolete
    test ! -e "$GH_OPEN" || fail "propose-refresh.sh left an obsolete pull request open"
    fails propose push --branch bot/vendor-refresh --title T --message m ||
        fail "propose-refresh.sh pushed without a description or kernel result"
)
# The workflow itself never writes to main.
fails grep -Eq 'HEAD:main|HEAD:refs/heads/main|gh workflow run|gh pr merge' .github/workflows/refresh-vendor.yml ||
    fail "refresh-vendor.yml pushes to main, merges or dispatches a publish"

step "Board helpers"
# Every forced dracut driver name is spelled as a module name.
fails grep -Fq 'ufshcd_platform' packaging/boot/40-dragon-q8b.conf
test ! -e packaging/overlays/sc8280xp-radxa-dragon-q8b-pwm-fan.dtso
fails grep -Fxq 'local:sc8280xp-radxa-dragon-q8b-pwm-fan' config/overlays.list
# dragon-q8b-thermal is retired (Fedora defaults to step_wise; ADSP handles the fan).
for retired_thermal in \
    packaging/boot/dragon-q8b-thermal \
    packaging/boot/dragon-q8b-thermal.conf \
    packaging/boot/dragon-q8b-thermal.service \
    packaging/boot/85-dragon-q8b-thermal.rules; do
    test ! -e "$retired_thermal" || fail "retired thermal file still exists: $retired_thermal"
done

# UCM link helper: a long name that is not packaged gets a symlink.
ucm_tmp="$work/ucm"
mkdir -p "$ucm_tmp"
printf ' 0 [SC8280XPRadxaDr]: sc8280xp - SC8280XP-Radxa-Dragon-Q8B\n                      RadxaComputerCo.Ltd.-RadxaDragonQ8B-X9\n' > "$ucm_tmp/cards"
: > "$ucm_tmp/RadxaComputerCo.Ltd.-RadxaDragonQ8B.conf"
DRAGON_Q8B_UCM_DIR="$ucm_tmp" DRAGON_Q8B_ASOUND_CARDS="$ucm_tmp/cards" \
    bash packaging/alsa/dragon-q8b-ucm-link 2>/dev/null
test "$(readlink "$ucm_tmp/RadxaComputerCo.Ltd.-RadxaDragonQ8B-X9.conf")" = "RadxaComputerCo.Ltd.-RadxaDragonQ8B.conf"
printf ' 0 [Device         ]: USB-Audio - USB Audio\n                      ../../etc/passwd\n' > "$ucm_tmp/cards"
DRAGON_Q8B_UCM_DIR="$ucm_tmp" DRAGON_Q8B_ASOUND_CARDS="$ucm_tmp/cards" \
    bash packaging/alsa/dragon-q8b-ucm-link 2>/dev/null
test "$(find "$ucm_tmp" -type l | wc -l)" -eq 1

# Overlay names: a short name must identify exactly one overlay.
overlay_tmp="$work/overlays"
mkdir -p "$overlay_tmp"
: > "$overlay_tmp/sc8280xp-uart4.dtbo"
: > "$overlay_tmp/sc8280xp-spi4-spidev.dtbo"
: > "$overlay_tmp/sc8280xp-spi9-spidev.dtbo"
: > "$overlay_tmp/overlays.conf"
q8b_overlay() {
    DRAGON_Q8B_OVERLAY_DIR="$overlay_tmp" DRAGON_Q8B_OVERLAYS_CONF="$overlay_tmp/overlays.conf" \
        bash packaging/overlays/dragon-q8b-overlay "$@"
}
grep -Fq 'sc8280xp-uart4' <<<"$(q8b_overlay list)"
overlay_err=$(q8b_overlay enable spidev 2>&1 || true)
grep -Fq 'matches several overlays' <<<"$overlay_err"
grep -Fq 'sc8280xp-spi4-spidev sc8280xp-spi9-spidev' <<<"$overlay_err"
grep -Fq 'unknown overlay: nosuch' <<<"$(q8b_overlay enable nosuch 2>&1 || true)"
# A valid name before a bad one is not reported as enabled.
overlay_err=$(q8b_overlay enable uart4 spidev 2>&1 || true)
grep -Fq 'matches several overlays' <<<"$overlay_err"
fails grep -Fq 'enabled' <<<"$overlay_err" || fail "dragon-q8b-overlay reported an overlay as enabled before failing"
# Neither failure may have changed the configuration.
test ! -s "$overlay_tmp/overlays.conf"

cmdline_tokens="$work/cmdline.tokens"
cmdline_file="$work/cmdline"
cmdline_owned="$work/cmdline-owned"
grub_default="$work/grub-default"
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
# shellcheck disable=SC2016
printf 'GRUB_CMDLINE_LINUX="a $(echo b)" # note\n' > "$grub_default"
q8b_cmdline apply 2>/dev/null
# shellcheck disable=SC2016
grep -Fxq 'GRUB_CMDLINE_LINUX="a $(echo b)" # note' "$grub_default"
q8b_cmdline remove 2>/dev/null

# refresh-boot: Fedora's GRUB stops reading a BLS entry at its first blank
# line, so the devicetree line must sit before it (after initrd), exactly once.
# The installed DTB carries the marker that keeps Radxa's UEFI from rewriting it.
bls_root="$work/bls"
bls_kver=7.0.0-1.q8b.smoke.aarch64
bls_dtb=sc8280xp-radxa-dragon-q8b.dtb
mkdir -p "$bls_root/usr/lib/modules/$bls_kver/dtb/qcom" "$bls_root/boot/loader/entries"
: > "$bls_root/usr/lib/modules/$bls_kver/vmlinuz"
printf '/dts-v1/;\n/ { compatible = "radxa,dragon-q8b", "qcom,sc8280xp"; };\n' |
    dtc -q -I dts -O dtb -o "$bls_root/usr/lib/modules/$bls_kver/dtb/qcom/$bls_dtb" -
bls_entry="$bls_root/boot/loader/entries/smoke-$bls_kver.conf"
printf 'title Smoke\nversion %s\nlinux /vmlinuz-%s\ninitrd /initramfs-%s.img\noptions root=UUID=smoke\ngrub_class fedora\n\ndevicetree /stale.dtb\n' \
    "$bls_kver" "$bls_kver" "$bls_kver" > "$bls_entry"
q8b_refresh_boot() {
    DRAGON_Q8B_ROOT="$bls_root" bash packaging/boot/dragon-q8b-refresh-boot --kernel-version "$bls_kver"
}
q8b_refresh_boot
test "$(sed -n 5p "$bls_entry")" = "devicetree /dtb-$bls_kver/qcom/$bls_dtb"
test "$(grep -c '^devicetree ' "$bls_entry")" -eq 1
test "$(fdtget "$bls_root/boot/dtb-$bls_kver/qcom/$bls_dtb" /chosen radxa,dtb-fixup-applied)" = 1
test "$(fdtget "$bls_root/boot/dtb-$bls_kver/qcom/$bls_dtb" / compatible)" = "radxa,dragon-q8b qcom,sc8280xp"
cp "$bls_entry" "$bls_root/entry.before"
q8b_refresh_boot
cmp -s "$bls_entry" "$bls_root/entry.before"
# No initrd: the line follows linux.
printf 'title Smoke\nlinux /boot/vmlinuz-%s\noptions root=UUID=smoke\n\n' "$bls_kver" > "$bls_entry"
q8b_refresh_boot
test "$(sed -n 3p "$bls_entry")" = "devicetree /boot/dtb-$bls_kver/qcom/$bls_dtb"

step "SPI NOR firmware updater"
# dragon-q8b-edk2-update against a file standing in for the SPI NOR. The write
# routine is replaced by a stub in every test, so nothing here can write
# firmware, wherever this script is run.
edk2_tmp="$work/edk2"
mkdir -p "$edk2_tmp/fw" "$edk2_tmp/sys/mtd0" "$edk2_tmp/sys/mtd0ro" "$edk2_tmp/sys/mtd1" "$edk2_tmp/dev" "$edk2_tmp/bin"
echo qcom_scm_storage > "$edk2_tmp/sys/mtd0/name"
echo qcom_scm_storage > "$edk2_tmp/sys/mtd0ro/name"
echo something_else > "$edk2_tmp/sys/mtd1/name"
# An XBL image says when it was built; the downgrade check goes by that.
edk2_xbl() {
    head -c 3000 /dev/urandom
    printf 'OEM_IMAGE_UUID_STRING=Q_SENTINEL_{94A74505-BEE0-496D-A02F-9239F963B399}_%s' "$1"
    head -c 1000 /dev/urandom
}
edk2_xbl 20260923_0058 > "$edk2_tmp/fw/boot.elf"
edk2_xbl 20261015_0935 > "$edk2_tmp/xbl-newer"
edk2_xbl 20260916_1200 > "$edk2_tmp/xbl-older"
head -c 4096 /dev/urandom > "$edk2_tmp/fw/tz.mbn"
head -c 8192 /dev/zero > "$edk2_tmp/fw/zeros.bin"
head -c 4096 /dev/urandom > "$edk2_tmp/fw/gpt_main0.bin"
head -c 4096 /dev/urandom > "$edk2_tmp/fw/gpt_backup0.bin"
cat > "$edk2_tmp/fw/rawprogram0.xml" <<'XML'
<?xml version="1.0" ?>
<data>
  <program start_sector="6" num_partition_sectors="4" partofsingleimage="false" filename="" label="VarStore"/>
  <program start_sector="10" num_partition_sectors="2" partofsingleimage="false" filename="boot.elf" label="XBL"/>
  <program start_sector="12" num_partition_sectors="1" partofsingleimage="false" filename="tz.mbn" label="TZ"/>
  <program start_sector="13" num_partition_sectors="2" partofsingleimage="false" filename="zeros.bin" label="ddr"/>
  <program start_sector="0" num_partition_sectors="6" partofsingleimage="true" filename="gpt_main0.bin" label="PrimaryGPT"/>
  <program start_sector="NUM_DISK_SECTORS-5." num_partition_sectors="5" partofsingleimage="true" filename="gpt_backup0.bin" label="BackupGPT"/>
</data>
XML
: > "$edk2_tmp/fw/patch0.xml"
edk2_nor="$edk2_tmp/dev/mtd0"
head -c $((64 * 4096)) /dev/urandom > "$edk2_nor"
echo $((64 * 4096)) > "$edk2_tmp/sys/mtd0/size"
# A partition table with the NOR's 4096-byte sectors: "start size name" each.
edk2_gpt() {
    local file=$1 start size name
    shift
    {
        printf 'label: gpt\nfirst-lba: 6\nlast-lba: 58\n'
        for name in "$@"; do
            read -r start size name <<<"$name"
            printf 'start=%s, size=%s, name=%s\n' "$start" "$size" "$name"
        done
    } | sfdisk --quiet --sector-size 4096 "$file" >/dev/null
}
edk2_gpt "$edk2_nor" "6 4 VarStore" "10 2 XBL" "12 1 TZ" "13 2 ddr"
# Sectors "$2" to "$2 + $3 - 1" of "$1".
edk2_range() { dd if="$1" bs=4096 skip="$2" count="$3" status=none; }
dd if="$edk2_tmp/fw/boot.elf" of="$edk2_nor" bs=4096 seek=10 conv=notrunc status=none
dd if="$edk2_tmp/fw/tz.mbn" of="$edk2_nor" bs=4096 seek=12 conv=notrunc status=none
printf 'radxa,dragon-q8b\0qcom,sc8280xp\0' > "$edk2_tmp/compatible"
printf 'lenovo,thinkpad-x13s\0qcom,sc8280xp\0' > "$edk2_tmp/compatible-other"
# shellcheck disable=SC2016
printf '%s\n' 'function write_uboot_platform_mtd() {' \
    '    echo "stub: dir=$1 log=$3" >> "$3"' \
    '    : > "$STUB_STARTED"' \
    '    sleep "${STUB_SLEEP:-0}"' \
    '    echo "stub: finished" >> "$3"' \
    '    return "${STUB_RC:-0}"' \
    '}' > "$edk2_tmp/stub.sh"
# restore_spinor writes with edl-ng; this one programs the images of a
# rawprogram0.xml the plain way.
cat > "$edk2_tmp/bin/edl-ng" <<'STUB'
#!/usr/bin/bash
[[ "$1" == --hostdev-as-target && "$3" == rawprogram && "$4" == rawprogram0.xml && $# -eq 4 ]] || exit 64
: > "$STUB_STARTED"
sleep "${STUB_SLEEP:-0}"
[[ "${STUB_RC:-0}" -eq 0 ]] || exit "$STUB_RC"
total=$(($(stat -c %s "$2") / 4096))
while read -r entry; do
    file=$(sed -n 's/.* filename="\([^"]*\)".*/\1/p' <<<"$entry")
    start=$(sed -n 's/.* start_sector="\([^"]*\)".*/\1/p' <<<"$entry")
    [[ -n "$file" ]] || continue
    [[ "$start" != NUM_DISK_SECTORS-5. ]] || start=$((total - 5))
    dd if="$file" of="$2" bs=4096 seek="$start" conv=notrunc status=none || exit 1
done < <(grep -o '<program [^>]*' rawprogram0.xml)
[[ -z "${STUB_CORRUPT:-}" ]] || head -c 16 /dev/zero | dd of="$2" bs=1 seek=$((10 * 4096 + 9)) conv=notrunc status=none
STUB
chmod 755 "$edk2_tmp/bin/edl-ng"
edk2_env=(
    PATH="$edk2_tmp/bin:$(printenv PATH)"
    DRAGON_Q8B_EDK2_DIR="$edk2_tmp/fw"
    DRAGON_Q8B_EDK2_SPINOR_LIB="$edk2_tmp/stub.sh"
    DRAGON_Q8B_EDK2_VERSION_FILE="$edk2_tmp/version"
    DRAGON_Q8B_EDK2_LOG="$edk2_tmp/update.log"
    DRAGON_Q8B_MTD_SYSFS="$edk2_tmp/sys"
    DRAGON_Q8B_MTD_DEV_DIR="$edk2_tmp/dev"
    STUB_STARTED="$edk2_tmp/stub-started"
)
q8b_edk2() {
    env "${edk2_env[@]}" \
        DRAGON_Q8B_COMPATIBLE_FILE="${DRAGON_Q8B_COMPATIBLE_FILE:-$edk2_tmp/compatible}" \
        bash packaging/edk2/dragon-q8b-edk2-update "$@"
}
q8b_edk2 help >/dev/null
fails q8b_edk2 nonsense || fail "dragon-q8b-edk2-update accepted an unknown action"
# status: the placeholder that the update clears is not compared, the GPT is
# not either, and a changed image is reported with exit status 2.
edk2_out=$(q8b_edk2 status)
grep -Fq "SPI NOR device    : $edk2_nor" <<<"$edk2_out"
grep -Fq 'Images compared   : 2 (1 cleared-on-update partitions not compared)' <<<"$edk2_out"
grep -Fq 'the SPI NOR holds the packaged firmware' <<<"$edk2_out"
grep -Fq 'Packaged build    : 2026-09-23 00:58' <<<"$edk2_out"
grep -Fq 'SPI NOR build     : 2026-09-23 00:58' <<<"$edk2_out"
printf 'X' | dd of="$edk2_nor" bs=1 seek=$((12 * 4096 + 7)) conv=notrunc status=none
edk2_rc=0
edk2_out=$(q8b_edk2 status) || edk2_rc=$?
test "$edk2_rc" -eq 2
grep -Fq 'differs           : TZ (tz.mbn)' <<<"$edk2_out"
fails grep -Fq 'XBL' <<<"$edk2_out" || fail "status reported an unchanged image"
# A NOR that holds a newer firmware than the package is reported as such
# (exit status 3); an older one is an ordinary difference.
cp "$edk2_nor" "$edk2_tmp/nor-before-stamps"
dd if="$edk2_tmp/xbl-newer" of="$edk2_nor" bs=4096 seek=10 conv=notrunc status=none
edk2_rc=0
edk2_out=$(q8b_edk2 status) || edk2_rc=$?
test "$edk2_rc" -eq 3
grep -Fq 'SPI NOR build     : 2026-10-15 09:35' <<<"$edk2_out"
grep -Fq 'holds a NEWER firmware than this package' <<<"$edk2_out"
dd if="$edk2_tmp/xbl-older" of="$edk2_nor" bs=4096 seek=10 conv=notrunc status=none
edk2_rc=0
edk2_out=$(q8b_edk2 status) || edk2_rc=$?
test "$edk2_rc" -eq 2
grep -Fq 'differs           : XBL (boot.elf)' <<<"$edk2_out"
# An erased XBL partition says nothing, which is not an error.
dd if=/dev/zero of="$edk2_nor" bs=4096 seek=10 count=2 conv=notrunc status=none
edk2_rc=0
edk2_out=$(q8b_edk2 status) || edk2_rc=$?
test "$edk2_rc" -eq 2
grep -Fq 'SPI NOR build     : unknown' <<<"$edk2_out"
cp "$edk2_tmp/nor-before-stamps" "$edk2_nor"
# The device is found by name only; a read-only alias (mtd0ro) is not it.
echo something_else > "$edk2_tmp/sys/mtd0/name"
grep -Fq 'no qcom_scm_storage MTD device' <<<"$(q8b_edk2 status 2>&1 || true)"
echo qcom_scm_storage > "$edk2_tmp/sys/mtd0/name"
# backup_spinor: a full copy that only its owner can read, never overwritten.
q8b_edk2 backup_spinor "$edk2_tmp/backup/nor.bin" >/dev/null
cmp -s "$edk2_nor" "$edk2_tmp/backup/nor.bin"
test "$(stat -c %a "$edk2_tmp/backup/nor.bin")" = 600
fails q8b_edk2 backup_spinor "$edk2_tmp/backup/nor.bin" || fail "backup_spinor overwrote an existing file"
# update_spinor never reaches the write routine on another board.
rm -f "$edk2_tmp/stub-started"
edk2_out=$(DRAGON_Q8B_COMPATIBLE_FILE="$edk2_tmp/compatible-other" q8b_edk2 update_spinor 2>&1 || true)
grep -Fq 'this is not a Radxa Dragon Q8B' <<<"$edk2_out"
edk2_out=$(DRAGON_Q8B_COMPATIBLE_FILE="$edk2_tmp/absent" q8b_edk2 update_spinor 2>&1 || true)
grep -Fq 'this is not a Radxa Dragon Q8B' <<<"$edk2_out"
edk2_out=$(DRAGON_Q8B_COMPATIBLE_FILE="$edk2_tmp/compatible-other" q8b_edk2 restore_spinor "$edk2_tmp/backup/nor.bin" 2>&1 || true)
grep -Fq 'this is not a Radxa Dragon Q8B' <<<"$edk2_out"
fails q8b_edk2 restore_spinor || fail "restore_spinor ran without a backup file"
test ! -e "$edk2_tmp/stub-started"
if [[ "$(id -u)" -eq 0 ]]; then
    # On a Q8B it runs the routine with the packaged directory, shows its
    # output, keeps a log, and passes its result on.
    edk2_out=$(q8b_edk2 update_spinor)
    grep -Fq "stub: dir=$edk2_tmp/fw log=/dev/stdout" <<<"$edk2_out"
    grep -Fq 'The new firmware is used from the next boot.' <<<"$edk2_out"
    grep -Fq 'stub: finished' "$edk2_tmp/update.log"
    edk2_rc=0
    edk2_out=$(STUB_RC=1 q8b_edk2 update_spinor 2>&1) || edk2_rc=$?
    test "$edk2_rc" -eq 1
    grep -Fq 'DO NOT REBOOT OR POWER OFF' <<<"$edk2_out"
    fails q8b_edk2 update_spinor --force || fail "update_spinor accepted an unknown option"
    # A newer firmware in the NOR is not replaced unless that is asked for.
    # An older one, or a NOR whose XBL says nothing, is written as usual.
    cp "$edk2_nor" "$edk2_tmp/nor-before-downgrade"
    dd if="$edk2_tmp/xbl-newer" of="$edk2_nor" bs=4096 seek=10 conv=notrunc status=none
    rm -f "$edk2_tmp/stub-started"
    edk2_rc=0
    edk2_out=$(q8b_edk2 update_spinor 2>&1) || edk2_rc=$?
    test "$edk2_rc" -eq 1
    grep -Fq 'holds a newer firmware (built 2026-10-15 09:35) than this package (built 2026-09-23 00:58)' <<<"$edk2_out"
    test ! -e "$edk2_tmp/stub-started"
    edk2_out=$(q8b_edk2 update_spinor --allow-downgrade)
    grep -Fq 'Replacing the newer firmware' <<<"$edk2_out"
    test -e "$edk2_tmp/stub-started"
    dd if="$edk2_tmp/xbl-older" of="$edk2_nor" bs=4096 seek=10 conv=notrunc status=none
    q8b_edk2 update_spinor >/dev/null
    dd if=/dev/zero of="$edk2_nor" bs=4096 seek=10 count=2 conv=notrunc status=none
    q8b_edk2 update_spinor >/dev/null
    cp "$edk2_tmp/nor-before-downgrade" "$edk2_nor"
    # restore_spinor takes a full backup of this device with the packaged
    # partition layout; anything else is refused before edl-ng runs.
    rm -f "$edk2_tmp/stub-started"
    head -c 4096 "$edk2_tmp/backup/nor.bin" > "$edk2_tmp/short.bin"
    grep -Fq 'not a full backup' <<<"$(q8b_edk2 restore_spinor "$edk2_tmp/short.bin" 2>&1 || true)"
    head -c $((64 * 4096)) /dev/urandom > "$edk2_tmp/not-a-nor.bin"
    grep -Fq 'does not look like a SPI NOR backup' <<<"$(q8b_edk2 restore_spinor "$edk2_tmp/not-a-nor.bin" 2>&1 || true)"
    cp "$edk2_tmp/backup/nor.bin" "$edk2_tmp/other-layout.bin"
    edk2_gpt "$edk2_tmp/other-layout.bin" "6 4 VarStore" "10 3 XBL" "13 2 ddr"
    grep -Fq 'not laid out like the packaged firmware' <<<"$(q8b_edk2 restore_spinor "$edk2_tmp/other-layout.bin" 2>&1 || true)"
    grep -Fq 'cannot read' <<<"$(q8b_edk2 restore_spinor "$edk2_tmp/absent.bin" 2>&1 || true)"
    test ! -e "$edk2_tmp/stub-started"
    # It puts back what update_spinor writes (the partitions with an image
    # and both partition tables) and nothing else: TrustZone refuses writes to
    # the partitions it keeps, here VarStore.
    edk2_restored() {
        cmp -s <(edk2_range "$edk2_nor" 0 6) <(edk2_range "$edk2_tmp/backup/nor.bin" 0 6) &&
            cmp -s <(edk2_range "$edk2_nor" 10 5) <(edk2_range "$edk2_tmp/backup/nor.bin" 10 5) &&
            cmp -s <(edk2_range "$edk2_nor" 59 5) <(edk2_range "$edk2_tmp/backup/nor.bin" 59 5)
    }
    head -c $((64 * 4096)) /dev/urandom > "$edk2_nor"
    fails edk2_restored || fail "the test did not change the stand-in NOR"
    cp "$edk2_nor" "$edk2_tmp/nor-before-restore"
    edk2_out=$(q8b_edk2 restore_spinor "$edk2_tmp/backup/nor.bin")
    grep -Fq '5 partitions verified' <<<"$edk2_out"
    grep -Fq 'The restored firmware is used from the next boot.' <<<"$edk2_out"
    edk2_restored
    cmp -s <(edk2_range "$edk2_nor" 6 4) <(edk2_range "$edk2_tmp/nor-before-restore" 6 4) ||
        fail "restore_spinor wrote a partition that update_spinor leaves alone"
    cmp -s <(edk2_range "$edk2_nor" 15 44) <(edk2_range "$edk2_tmp/nor-before-restore" 15 44) ||
        fail "restore_spinor wrote outside the partitions of the firmware"
    # A failed write and a NOR that reads back differently are both failures.
    edk2_rc=0
    edk2_out=$(STUB_RC=1 q8b_edk2 restore_spinor "$edk2_tmp/backup/nor.bin" 2>&1) || edk2_rc=$?
    test "$edk2_rc" -eq 1
    grep -Fq 'DO NOT REBOOT OR POWER OFF' <<<"$edk2_out"
    edk2_rc=0
    edk2_out=$(STUB_CORRUPT=1 q8b_edk2 restore_spinor "$edk2_tmp/backup/nor.bin" 2>&1) || edk2_rc=$?
    test "$edk2_rc" -eq 1
    grep -Fq 'XBL on' <<<"$edk2_out"
    grep -Fq 'does not match' <<<"$edk2_out"
    cp "$edk2_tmp/backup/nor.bin" "$edk2_nor"
    # A lost terminal (SIGHUP), Ctrl-C or SIGTERM must not stop a write that
    # is under way. The command gets its own process group so the signals
    # reach it, the routine and tee, as they would from a terminal.
    rm -f "$edk2_tmp/stub-started" "$edk2_tmp/update.log"
    setsid env "${edk2_env[@]}" DRAGON_Q8B_COMPATIBLE_FILE="$edk2_tmp/compatible" STUB_SLEEP=2 \
        bash packaging/edk2/dragon-q8b-edk2-update update_spinor > "$edk2_tmp/signal.out" 2>&1 &
    edk2_pid=$!
    for _ in $(seq 100); do
        [[ -e "$edk2_tmp/stub-started" ]] && break
        sleep 0.1
    done
    test -e "$edk2_tmp/stub-started"
    kill -HUP -- "-$edk2_pid"
    kill -INT -- "-$edk2_pid"
    kill -TERM -- "-$edk2_pid"
    wait "$edk2_pid" || fail "update_spinor was stopped by a signal while writing"
    grep -Fq 'stub: finished' "$edk2_tmp/signal.out"
    grep -Fq 'stub: finished' "$edk2_tmp/update.log"
    # The same holds for a restore.
    rm -f "$edk2_tmp/stub-started"
    setsid env "${edk2_env[@]}" DRAGON_Q8B_COMPATIBLE_FILE="$edk2_tmp/compatible" STUB_SLEEP=2 \
        bash packaging/edk2/dragon-q8b-edk2-update restore_spinor "$edk2_tmp/backup/nor.bin" > "$edk2_tmp/signal.out" 2>&1 &
    edk2_pid=$!
    for _ in $(seq 100); do
        [[ -e "$edk2_tmp/stub-started" ]] && break
        sleep 0.1
    done
    test -e "$edk2_tmp/stub-started"
    kill -HUP -- "-$edk2_pid"
    kill -INT -- "-$edk2_pid"
    kill -TERM -- "-$edk2_pid"
    wait "$edk2_pid" || fail "restore_spinor was stopped by a signal while writing"
    grep -Fq '5 partitions verified' "$edk2_tmp/signal.out"
    edk2_restored
fi

step "QNN helper"
# Never the host's own QNN state: on a board with an accepted licence the
# installer would otherwise really run. Callers override single paths.
qnn_sync() {
    QNN_STATE_DIR="$work/qnn-state" \
    QNN_BASE_DIR="${QNN_BASE_DIR:-$work/qnn-absent}" \
    QNN_HELPER_DIR="${QNN_HELPER_DIR:-$work/qnn-helper}" \
    QNN_PACKAGED_CONF="${QNN_PACKAGED_CONF:-$work/qnn-absent.conf}" \
    QNN_CONFIG_FILE="${QNN_CONFIG_FILE:-$work/qnn-absent-local.conf}" \
        bash packaging/qnn/dragon-q8b-qnn-sync "$@"
}
qnn_pkg_conf="$work/qnn-pkg.conf"
qnn_local_conf="$work/qnn-local.conf"
printf 'QAIRT_VERSION=9.9.9.999999\n' > "$qnn_pkg_conf"
test "$(QNN_PACKAGED_CONF="$qnn_pkg_conf" QNN_CONFIG_FILE=/dev/null \
    qnn_sync status | awk -F' : ' '/Configured QAIRT version/{print $2}')" = "9.9.9.999999"
printf 'QAIRT_VERSION=8.8.8.888888\n' > "$qnn_local_conf"
test "$(QNN_PACKAGED_CONF="$qnn_pkg_conf" QNN_CONFIG_FILE="$qnn_local_conf" \
    qnn_sync status | awk -F' : ' '/Configured QAIRT version/{print $2}')" = "8.8.8.888888"
fails qnn_sync install || fail "QNN installer accepted installation without explicit license acceptance"
grep -Fq -- '--accept-license' <<<"$(qnn_sync install 2>&1 || true)"
qnn_sync --help >/dev/null
# shellcheck disable=SC1091
source config/dragon-q8b.env
grep -Fq "$QAIRT_DOWNLOAD_URL" <<<"$(qnn_sync license)"
grep -Fq "Configured QAIRT version : $QAIRT_VERSION" <<<"$(qnn_sync status)"
# The compatibility library answers reads of /sys/devices/soc0/soc_id only,
# and only when DRAGON_Q8B_QNN_SOC_ID is set; everything else passes through.
qnn_helper="$work/qnn-helper"
mkdir -p "$qnn_helper"
gcc -O2 -Wall -Wextra -Werror -fPIC -fvisibility=hidden -shared \
    -o "$qnn_helper/libdragon-q8b-qnn-compat.so" packaging/qnn/dragon-q8b-qnn-compat.c -ldl
gcc -O2 -Wall -Wextra -Werror -o "$qnn_helper/dragon-q8b-qnn-check" packaging/qnn/dragon-q8b-qnn-check.c -ldl
qnn_shim="$qnn_helper/libdragon-q8b-qnn-compat.so"
test "$(DRAGON_Q8B_QNN_SOC_ID=497 LD_PRELOAD="$qnn_shim" cat /sys/devices/soc0/soc_id)" = 497
# sed reads through fopen(), cat through open().
test "$(DRAGON_Q8B_QNN_SOC_ID=497 LD_PRELOAD="$qnn_shim" sed -n p /sys/devices/soc0/soc_id)" = 497
test "$(DRAGON_Q8B_QNN_SOC_ID=497 LD_PRELOAD="$qnn_shim" head -c 3 /etc/os-release)" = "$(head -c 3 /etc/os-release)"
if [[ -r /sys/devices/soc0/soc_id ]]; then
    test "$(LD_PRELOAD="$qnn_shim" cat /sys/devices/soc0/soc_id)" = "$(cat /sys/devices/soc0/soc_id)"
else
    fails env LD_PRELOAD="$qnn_shim" cat /sys/devices/soc0/soc_id ||
        fail "the compatibility library answered without DRAGON_Q8B_QNN_SOC_ID"
fi
test "$(DRAGON_Q8B_QNN_SOC_ID='1;x' LD_PRELOAD="$qnn_shim" cat /sys/devices/soc0/soc_id 2>/dev/null || true)" != '1;x' ||
    fail "the compatibility library accepted a non-numeric soc_id"
# HTP graphs get DRAGON_Q8B_QNN_VTCM_MB unless they set a VTCM size. A fake
# QNN backend records the graph configuration it receives through the same
# interface table that applications use.
qnn_fake="$work/qnn-fake"
mkdir -p "$qnn_fake"
cat > "$qnn_fake/backend.c" <<'FAKE'
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include "dragon-q8b-qnn-abi.h"

static qnn_error fake_graph_create(void *context, const char *name,
                                   const struct qnn_graph_config **config, void **graph)
{
    unsigned count = 0;
    long vtcm = -1;

    (void)context;
    (void)graph;
    for (; config && *config; config++, count++) {
        const struct qnn_htp_graph_config *custom = (*config)->u.custom;
        if ((*config)->option == QNN_GRAPH_CONFIG_OPTION_CUSTOM && custom &&
            custom->option == QNN_HTP_GRAPH_CONFIG_OPTION_VTCM_SIZE_IN_MB)
            vtcm = custom->u.vtcm_size_in_mb;
    }
    printf("%s configs=%u vtcm=%ld\n", name, count, vtcm);
    return QNN_SUCCESS;
}

/* Relocated pointers in a const object end up read-only after RELRO. */
static const struct qnn_interface read_only = {
    .backend_id = QNN_BACKEND_ID_HTP,
    .core_api = { QNN_API_MAJOR, 42, 0 },
    .functions = { [QNN_GRAPH_CREATE_INDEX] = (void *)fake_graph_create },
};
static const struct qnn_interface *providers[1];

qnn_error QnnInterface_getProviders(const struct qnn_interface ***list, uint32_t *count)
{
    if (!providers[0]) {
        struct qnn_interface *heap;

        if (getenv("FAKE_READ_ONLY")) {
            providers[0] = &read_only;
        } else {
            heap = calloc(1, sizeof(*heap) + (QNN_GRAPH_CREATE_INDEX + 1) * sizeof(void *));
            heap->backend_id = QNN_BACKEND_ID_HTP;
            heap->core_api.major = QNN_API_MAJOR;
            /* A table laid out differently from the declared one. */
            heap->functions[QNN_GRAPH_CREATE_INDEX] =
                getenv("FAKE_FOREIGN") ? (void *)puts : (void *)fake_graph_create;
            providers[0] = heap;
        }
    }
    *list = providers;
    *count = 1;
    return QNN_SUCCESS;
}
FAKE
cat > "$qnn_fake/app.c" <<'FAKE'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include "dragon-q8b-qnn-abi.h"

/* app BACKEND [VTCM_MB]: create one graph with an unrelated custom option
   and, when given, a VTCM size of its own. */
int main(int argc, char **argv)
{
    const struct qnn_interface **providers;
    struct qnn_htp_graph_config other = { .option = 1 };
    struct qnn_htp_graph_config vtcm = { .option = QNN_HTP_GRAPH_CONFIG_OPTION_VTCM_SIZE_IN_MB };
    struct qnn_graph_config other_config = { QNN_GRAPH_CONFIG_OPTION_CUSTOM, { &other } };
    struct qnn_graph_config vtcm_config = { QNN_GRAPH_CONFIG_OPTION_CUSTOM, { &vtcm } };
    const struct qnn_graph_config *configs[3] = { &other_config, NULL, NULL };
    qnn_get_providers_fn get_providers;
    uint32_t count;
    void *backend;

    /* The wrapper's own lookups must not leave errors for the program. */
    if (!dlopen("libc.so.6", RTLD_NOW) || dlerror())
        return 3;
    backend = dlopen(argv[1], RTLD_NOW);
    get_providers = backend ? (qnn_get_providers_fn)dlsym(backend, "QnnInterface_getProviders") : NULL;
    if (!get_providers || get_providers(&providers, &count) != QNN_SUCCESS)
        return 4;
    if (argc > 2) {
        vtcm.u.vtcm_size_in_mb = (uint32_t)atoi(argv[2]);
        configs[1] = &vtcm_config;
    }
    return (int)((qnn_graph_create_fn)providers[0]->functions[QNN_GRAPH_CREATE_INDEX])(
        NULL, "graph", configs, NULL);
}
FAKE
gcc -O2 -Wall -Werror -fPIC -shared -Ipackaging/qnn -o "$qnn_fake/libQnnHtp.so" "$qnn_fake/backend.c"
gcc -O2 -Wall -Werror -Ipackaging/qnn -o "$qnn_fake/app" "$qnn_fake/app.c" -ldl
qnn_fake_app() { LD_PRELOAD="$qnn_shim" "$qnn_fake/app" "$qnn_fake/libQnnHtp.so" "$@"; }
test "$(DRAGON_Q8B_QNN_VTCM_MB=4 qnn_fake_app)" = "graph configs=2 vtcm=4"
test "$(DRAGON_Q8B_QNN_VTCM_MB=4 FAKE_READ_ONLY=1 qnn_fake_app)" = "graph configs=2 vtcm=4"
test "$(DRAGON_Q8B_QNN_VTCM_MB=4 qnn_fake_app 2)" = "graph configs=2 vtcm=2"
test "$(qnn_fake_app)" = "graph configs=1 vtcm=-1"
test "$(DRAGON_Q8B_QNN_VTCM_MB=x qnn_fake_app)" = "graph configs=1 vtcm=-1"
test "$(DRAGON_Q8B_QNN_VTCM_MB=9 qnn_fake_app)" = "graph configs=1 vtcm=-1"
test "$(DRAGON_Q8B_QNN_VTCM_MB=4 DRAGON_Q8B_QNN_DEBUG=1 qnn_fake_app 2>&1 >/dev/null | tail -n1)" = \
    "dragon-q8b-qnn: graph graph: VTCM 4 MB"
# The check program tells whether graphCreate goes through the wrapper.
DRAGON_Q8B_QNN_VTCM_MB=4 LD_PRELOAD="$qnn_shim" "$qnn_helper/dragon-q8b-qnn-check" "$qnn_fake/libQnnHtp.so" >/dev/null
fails "$qnn_helper/dragon-q8b-qnn-check" "$qnn_fake/libQnnHtp.so" ||
    fail "dragon-q8b-qnn-check reported the VTCM wrapper without it"
# A table that does not have the declared layout is left alone, with a warning.
grep -Fq 'unexpected QNN interface layout' <<<"$(DRAGON_Q8B_QNN_VTCM_MB=4 FAKE_FOREIGN=1 \
    LD_PRELOAD="$qnn_shim" "$qnn_helper/dragon-q8b-qnn-check" "$qnn_fake/libQnnHtp.so" 2>&1 || true)"
DRAGON_Q8B_QNN_VTCM_MB=4 FAKE_FOREIGN=1 LD_PRELOAD="$qnn_shim" \
    fails "$qnn_helper/dragon-q8b-qnn-check" "$qnn_fake/libQnnHtp.so" ||
    fail "the VTCM wrapper patched an interface table with an unexpected layout"
# Then the soc_id read after loading the backend becomes the fallback.
qnn_check_soc_id() {
    DRAGON_Q8B_QNN_SOC_ID=460 DRAGON_Q8B_QNN_VTCM_MB=4 LD_PRELOAD="$qnn_shim" \
        "$qnn_helper/dragon-q8b-qnn-check" "$qnn_fake/libQnnHtp.so" 2>/dev/null | sed -n 's/^soc_id: //p'
}
test "$(DRAGON_Q8B_QNN_FALLBACK_SOC_ID=497 qnn_check_soc_id)" = 460
test "$(DRAGON_Q8B_QNN_FALLBACK_SOC_ID=497 FAKE_FOREIGN=1 qnn_check_soc_id)" = 497
test "$(FAKE_FOREIGN=1 qnn_check_soc_id)" = 460
# "exec" runs a program inside an installed SDK with its paths set.
qnn_base="$work/qairt"
qnn_release="$qnn_base/releases/$QAIRT_VERSION"
mkdir -p "$qnn_release/bin/$QAIRT_TARGET" "$qnn_release/lib/$QAIRT_TARGET" \
    "$qnn_release/lib/hexagon-v${QAIRT_DSP_ARCH}/unsigned"
printf '#!/bin/sh\n' > "$qnn_release/bin/$QAIRT_TARGET/qnn-platform-validator"
chmod 0755 "$qnn_release/bin/$QAIRT_TARGET/qnn-platform-validator"
: > "$qnn_release/lib/$QAIRT_TARGET/libQnnHtp.so"
: > "$qnn_release/lib/$QAIRT_TARGET/libQnnHtpV${QAIRT_DSP_ARCH}Stub.so"
: > "$qnn_release/lib/hexagon-v${QAIRT_DSP_ARCH}/unsigned/libQnnHtpV${QAIRT_DSP_ARCH}Skel.so"
: > "$qnn_release/LICENSE.pdf"
QNN_BASE_DIR="$qnn_base" fails qnn_sync exec true || \
    fail "dragon-q8b-qnn exec ran without an active SDK"
ln -s "releases/$QAIRT_VERSION" "$qnn_base/current"
skel_dir="$qnn_base/current/lib/hexagon-v${QAIRT_DSP_ARCH}/unsigned"
# shellcheck disable=SC2016
exec_env=$(QNN_BASE_DIR="$qnn_base" DSP_LIBRARY_PATH=/somewhere LD_LIBRARY_PATH='' ADSP_LIBRARY_PATH='' \
    LD_PRELOAD='' PYTHONPATH='' qnn_sync exec sh -c 'printf "%s\n" "$LD_LIBRARY_PATH" "$ADSP_LIBRARY_PATH" \
        "$DSP_LIBRARY_PATH" "$LD_PRELOAD" "$DRAGON_Q8B_QNN_SOC_ID" "$(cat /sys/devices/soc0/soc_id)" \
        "$DRAGON_Q8B_QNN_VTCM_MB" "$PYTHONPATH" "$DRAGON_Q8B_QNN_FALLBACK_SOC_ID"')
test "$(sed -n 1p <<<"$exec_env")" = "$qnn_base/current/lib/$QAIRT_TARGET:$qnn_helper"
test "$(sed -n 2p <<<"$exec_env")" = "$skel_dir"
test "$(sed -n 3p <<<"$exec_env")" = "$skel_dir;/somewhere"
test "$(sed -n 4p <<<"$exec_env")" = "$qnn_shim"
test "$(sed -n 5p <<<"$exec_env")" = 460
test "$(sed -n 6p <<<"$exec_env")" = 460
test "$(sed -n 7p <<<"$exec_env")" = 4
test "$(sed -n 8p <<<"$exec_env")" = "$qnn_base/current/lib/python"
test "$(sed -n 9p <<<"$exec_env")" = 497
# Empty values in the local configuration turn each setting off, and the
# library is not preloaded when neither is left.
printf 'QAIRT_GRAPH_VTCM_MB=\n' > "$qnn_local_conf"
# shellcheck disable=SC2016
exec_env=$(QNN_BASE_DIR="$qnn_base" QNN_CONFIG_FILE="$qnn_local_conf" LD_PRELOAD='' DRAGON_Q8B_QNN_VTCM_MB=8 \
    DRAGON_Q8B_QNN_FALLBACK_SOC_ID=1 qnn_sync exec sh -c \
    'printf "%s\n" "${LD_PRELOAD:-none}" "${DRAGON_Q8B_QNN_VTCM_MB:-none}" "${DRAGON_Q8B_QNN_FALLBACK_SOC_ID:-none}"')
test "$exec_env" = "$(printf '%s\nnone\nnone' "$qnn_shim")"
printf 'QAIRT_SOC_ID_FALLBACK=x\n' > "$qnn_local_conf"
QNN_BASE_DIR="$qnn_base" QNN_CONFIG_FILE="$qnn_local_conf" fails qnn_sync exec true ||
    fail "dragon-q8b-qnn exec accepted a non-numeric fallback soc_id"
printf 'QAIRT_SOC_ID_OVERRIDE=\nQAIRT_GRAPH_VTCM_MB=\n' > "$qnn_local_conf"
# shellcheck disable=SC2016
exec_env=$(QNN_BASE_DIR="$qnn_base" QNN_CONFIG_FILE="$qnn_local_conf" LD_PRELOAD='' \
    qnn_sync exec sh -c 'printf "%s\n" "${LD_PRELOAD:-none}" "${DRAGON_Q8B_QNN_SOC_ID:-none}"')
test "$exec_env" = "$(printf 'none\nnone')"
printf 'QAIRT_SOC_ID_OVERRIDE=abc\n' > "$qnn_local_conf"
QNN_BASE_DIR="$qnn_base" QNN_CONFIG_FILE="$qnn_local_conf" fails qnn_sync exec true ||
    fail "dragon-q8b-qnn exec accepted a non-numeric soc_id override"
for bad_vtcm in 0 9 abc; do
    printf 'QAIRT_GRAPH_VTCM_MB=%s\n' "$bad_vtcm" > "$qnn_local_conf"
    QNN_BASE_DIR="$qnn_base" QNN_CONFIG_FILE="$qnn_local_conf" fails qnn_sync exec true ||
        fail "dragon-q8b-qnn exec accepted QAIRT_GRAPH_VTCM_MB=$bad_vtcm"
done
QNN_BASE_DIR="$qnn_base" QNN_HELPER_DIR="$work/qnn-helper-absent" fails qnn_sync exec true ||
    fail "dragon-q8b-qnn exec ran without the compatibility library"
fails qnn_sync exec || fail "dragon-q8b-qnn exec accepted an empty command"
# The program name is not parsed as an option of bash's exec builtin.
QNN_BASE_DIR="$qnn_base" fails qnn_sync exec -c true || fail "dragon-q8b-qnn exec accepted an option as the program"
grep -Fq 'Usage: dragon-q8b-qnn' <<<"$(qnn_sync exec --help)"
# DSP_LIBRARY_PATH set to nothing still counts as set for FastRPC.
# shellcheck disable=SC2016
exec_env=$(QNN_BASE_DIR="$qnn_base" DSP_LIBRARY_PATH='' \
    qnn_sync exec sh -c 'printf "%s\n" "$DSP_LIBRARY_PATH"')
test "$exec_env" = "$skel_dir"
# "verify" judges the validator's report, not its exit status, and keeps the
# report out of the validator's default Android path.
if [[ "$(uname -m)" == aarch64 ]]; then
    cat > "$qnn_release/bin/$QAIRT_TARGET/qnn-platform-validator" <<'VALIDATOR'
#!/bin/sh
while [ $# -gt 0 ]; do
    [ "$1" = --targetPath ] && dir=$2
    shift
done
[ -n "$dir" ] || exit 0
printf 'Platform Validator Results:\nBackend,Hardware Backend,Overall Result\nDSP,Supported,%s\n' \
    "$QNN_TEST_RESULT" > "$dir/Result.csv"
VALIDATOR
    : > "$qnn_helper/libcdsprpc.so"
    : > "$work/fastrpc-cdsp"
    cp "$qnn_fake/libQnnHtp.so" "$qnn_release/lib/$QAIRT_TARGET/libQnnHtp.so"
    qnn_verify() {
        QNN_BASE_DIR="$qnn_base" QNN_SKIP_BOARD_CHECK=1 \
            QNN_FASTRPC_DEVICE="${QNN_FASTRPC_DEVICE:-$work/fastrpc-cdsp}" \
            TMPDIR="$work/qnn-tmp" qnn_sync verify
    }
    mkdir -p "$work/qnn-tmp"
    grep -Fxq 'HTP graphs get 4 MB of VTCM unless they set it' <<<"$(QNN_TEST_RESULT=Passed qnn_verify)"
    QNN_TEST_RESULT=Failed fails qnn_verify || fail "dragon-q8b-qnn verify accepted a failed validation"
    QNN_TEST_RESULT=Passed QNN_FASTRPC_DEVICE="$work/absent" fails qnn_verify ||
        fail "dragon-q8b-qnn verify ran without the FastRPC device"
    # Without the VTCM size, verify validates the fallback and says so.
    verify_out=$(QNN_TEST_RESULT=Passed FAKE_FOREIGN=1 qnn_verify 2>&1)
    grep -Fq 'QNN programs fall back to soc_id 497' <<<"$verify_out"
    grep -Fxq 'soc_id shown to QNN: 497' <<<"$verify_out"
    printf 'QAIRT_SOC_ID_FALLBACK=\n' > "$qnn_local_conf"
    QNN_TEST_RESULT=Passed FAKE_FOREIGN=1 QNN_CONFIG_FILE="$qnn_local_conf" fails qnn_verify ||
        fail "dragon-q8b-qnn verify passed although HTP graphs would not get the VTCM size"
    printf 'QAIRT_SOC_ID_OVERRIDE=497\nQAIRT_GRAPH_VTCM_MB=\n' > "$qnn_local_conf"
    QNN_TEST_RESULT=Passed FAKE_FOREIGN=1 QNN_CONFIG_FILE="$qnn_local_conf" qnn_verify >/dev/null
    test -z "$(ls -A "$work/qnn-tmp")" || fail "dragon-q8b-qnn verify left its report directory behind"
    rm -f "$qnn_helper/libcdsprpc.so"
fi
# The login profile: FastRPC ignores ADSP_LIBRARY_PATH once DSP_LIBRARY_PATH
# is set, so the QNN skel directory has to reach both, and only once.
sed "s#/opt/qualcomm/qairt/current#$qnn_base/current#g" packaging/qnn/dragon-q8b-qnn.sh > "$work/qnn-profile.sh"
# shellcheck disable=SC2016
profile_env=$(env -u ADSP_LIBRARY_PATH DSP_LIBRARY_PATH=/somewhere sh -c '
    . "$1" && . "$1" && printf "%s\n" "$ADSP_LIBRARY_PATH" "$DSP_LIBRARY_PATH"' sh "$work/qnn-profile.sh")
test "$(sed -n 1p <<<"$profile_env")" = "$skel_dir"
test "$(sed -n 2p <<<"$profile_env")" = "$skel_dir;/somewhere"
# shellcheck disable=SC2016
profile_env=$(env -u ADSP_LIBRARY_PATH -u DSP_LIBRARY_PATH sh -c '
    . "$1" && printf "%s\n" "$ADSP_LIBRARY_PATH" "${DSP_LIBRARY_PATH-unset}"' sh "$work/qnn-profile.sh")
test "$(sed -n 1p <<<"$profile_env")" = "$skel_dir"
test "$(sed -n 2p <<<"$profile_env")" = unset
# shellcheck disable=SC2016
profile_env=$(env -u ADSP_LIBRARY_PATH DSP_LIBRARY_PATH='' QAIRT_DSP_ARCH="$QAIRT_DSP_ARCH" sh -c '
    . "$1" && printf "%s\n" "$DSP_LIBRARY_PATH"' sh "$work/qnn-profile.sh")
test "$profile_env" = "$skel_dir"

step "Building every support package (source and binary)"
bash scripts/build-srpms.sh --output "$work/srpms" --binary-output "$work/rpms" --packages non-kernel
bash scripts/validate-srpms.sh "$work/srpms"
built_rpm() {
    local rpm_file
    rpm_file=$(find "$work/rpms" -maxdepth 1 -type f -name "$1-[0-9]*.rpm" -print -quit)
    [[ -n "$rpm_file" ]] || fail "no binary RPM was built for $1"
    printf '%s\n' "$rpm_file"
}
has_file() { grep -Fxq "$2" <<<"$1"; }

fw_rpm=$(built_rpm dragon-q8b-firmware)
fw_files=$(rpm -qpl "$fw_rpm")
has_file "$fw_files" /usr/lib/firmware/qcom/sc8280xp/radxa/dragon-q8b/qcadsp8280.mbn
has_file "$fw_files" /usr/lib/firmware/qcom/sc8280xp/qccdsp8280.mbn
has_file "$fw_files" /usr/lib/firmware/qcom/sc8280xp/qupv3fw.elf
has_file "$fw_files" /usr/share/qcom/sc8280xp/radxa/dragon-q8b/dsp
has_file "$fw_files" /usr/share/qcom/sc8280xp/radxa/dragon-q8b/dsp/adsp/fastrpc_shell_0
has_file "$fw_files" /usr/share/qcom/sc8280xp/radxa/dragon-q8b/dsp/cdsp/fastrpc_shell_3
# Board-specific parent directories are owned, Fedora's are not.
has_file "$fw_files" /usr/share/qcom
has_file "$fw_files" /usr/lib/firmware/qcom/sc8280xp/radxa/dragon-q8b
fails has_file "$fw_files" /usr/lib/firmware/qcom/sc8280xp
if grep -Eq 'qcdxkmsuc8280\.mbn|LENOVO/21BX|/qcom/vpu/|-tplg\.bin$' <<<"$fw_files"; then
    fail "firmware RPM must not own or shadow Fedora qcom-firmware blobs"
fi
# The sound driver asks for qcom/sc8280xp/<card name>-tplg.bin; the package
# links that name to the topology Fedora's qcom-firmware ships.
grep -Fxq '/usr/lib/firmware/qcom/sc8280xp/SC8280XP-Radxa-Dragon-Q8B-tplg.bin.xz -> radxa/dragon-q8b/SC8280XP-Radxa-Dragon-Q8B-tplg.bin.xz' \
    <<<"$(rpm -qp --qf '[%{FILENAMES} -> %{FILELINKTOS}\n]' "$fw_rpm")"
# Radxa's licence statements are shipped as what they are, with a notice;
# nothing is installed under the bare name LICENSE.
has_file "$fw_files" /usr/share/licenses/dragon-q8b-firmware/NOTICE
has_file "$fw_files" /usr/share/licenses/dragon-q8b-firmware/radxa-firmware.LICENSE
has_file "$fw_files" /usr/share/licenses/dragon-q8b-firmware/radxa-firmware.copyright
fails has_file "$fw_files" /usr/share/licenses/dragon-q8b-firmware/LICENSE
# The tag must not assert redistributability that nobody has established.
test "$(rpm -qp --qf '%{LICENSE}' "$fw_rpm")" = LicenseRef-Radxa-Firmware-Unspecified
test "$(rpm -qp --qf '%{VERSION}' "$fw_rpm")" = "$RADXA_FIRMWARE_VERSION"

boot_files=$(rpm -qpl "$(built_rpm dragon-q8b-boot)")
has_file "$boot_files" /usr/lib/dragon-q8b/cmdline.tokens
has_file "$boot_files" /usr/libexec/dragon-q8b-cmdline
# The default-entry guard must run after Fedora's 95-set-boot-entry.install.
has_file "$boot_files" /usr/lib/kernel/install.d/96-dragon-q8b.install
if grep -q 'dragon-q8b-thermal\|tmpfiles\.d' <<<"$boot_files"; then
    fail "boot RPM must not ship retired dragon-q8b-thermal files or tmpfiles.d"
fi
if grep -Eq 'kernel/cmdline(\.d)?' <<<"$boot_files"; then
    fail "boot RPM must not ship /usr/lib/kernel/cmdline or cmdline.d"
fi

overlay_files=$(rpm -qpl "$(built_rpm dragon-q8b-overlays)")
while IFS= read -r overlay; do
    case "$overlay" in ''|\#*) continue ;; esac
    has_file "$overlay_files" "/usr/share/dragon-q8b/overlays/${overlay#local:}.dtbo" || \
        fail "overlays RPM lacks $overlay"
done < config/overlays.list

alsa_files=$(rpm -qpl "$(built_rpm dragon-q8b-alsa-ucm)")
has_file "$alsa_files" /usr/share/alsa/ucm2/Qualcomm/sc8280xp/Radxa-Dragon-Q8B.conf
has_file "$alsa_files" /usr/libexec/dragon-q8b-ucm-link
has_file "$alsa_files" /usr/share/alsa/ucm2/conf.d/sc8280xp/SC8280XP-Radxa-Dragon-Q8B.conf
if grep -q '^/etc/alsa' <<<"$alsa_files"; then
    fail "UCM files must be under /usr/share/alsa/ucm2 (alsa-lib never reads /etc/alsa/ucm2)"
fi

# FastRPC: the board is registered where Fedora's fastrpc looks, the path it
# names leads to the firmware package's DSP files, and no profile script
# overrides the search path.
fastrpc_rpm=$(built_rpm dragon-q8b-fastrpc)
fastrpc_files=$(rpm -qpl "$fastrpc_rpm")
has_file "$fastrpc_files" /usr/share/hexagon-dsp/conf.d/dragon-q8b.yaml
grep -Fxq '/usr/share/hexagon-dsp/sc8280xp/radxa/dragon-q8b -> ../../../qcom/sc8280xp/radxa/dragon-q8b' \
    <<<"$(rpm -qp --qf '[%{FILENAMES} -> %{FILELINKTOS}\n]' "$fastrpc_rpm")"
if grep -q 'profile\.d' <<<"$fastrpc_files"; then
    fail "fastrpc RPM must not set ADSP_LIBRARY_PATH/DSP_LIBRARY_PATH from profile.d"
fi
grep -Eq '^  "Radxa Dragon Q8B":$' packaging/fastrpc/dragon-q8b.yaml
grep -Eq '^    DSP_LIBRARY_PATH: sc8280xp/radxa/dragon-q8b/dsp$' packaging/fastrpc/dragon-q8b.yaml
# The machine name is the device-tree model of the board DTS in the queue.
grep -rhq '^+[[:space:]]*model = "Radxa Dragon Q8B";$' vendor/armbian/sc8280xp-edge-patches

qnn_rpm=$(built_rpm dragon-q8b-qnn)
qnn_files=$(rpm -qpl "$qnn_rpm")
has_file "$qnn_files" /usr/lib/dragon-q8b/qnn.conf
has_file "$qnn_files" /usr/lib64/dragon-q8b-qnn/libdragon-q8b-qnn-compat.so
has_file "$qnn_files" /usr/lib64/dragon-q8b-qnn/dragon-q8b-qnn-check
grep -Fxq '/usr/lib64/dragon-q8b-qnn/libcdsprpc.so -> ../libcdsprpc.so.1' \
    <<<"$(rpm -qp --qf '[%{FILENAMES} -> %{FILELINKTOS}\n]' "$qnn_rpm")"
# The script looks for the shim where the package installs it.
mkdir -p "$work/qnn-rpm"
rpm2archive - < "$qnn_rpm" | tar -xzf - -C "$work/qnn-rpm"
# shellcheck disable=SC2016
grep -Fxq 'QNN_HELPER_DIR=${QNN_HELPER_DIR:-/usr/lib64/dragon-q8b-qnn}' "$work/qnn-rpm/usr/libexec/dragon-q8b-qnn-sync"
grep -Fxq 'QAIRT_SOC_ID_OVERRIDE=460' "$work/qnn-rpm/usr/lib/dragon-q8b/qnn.conf"
grep -Fxq 'QAIRT_GRAPH_VTCM_MB=4' "$work/qnn-rpm/usr/lib/dragon-q8b/qnn.conf"
grep -Fxq 'QAIRT_SOC_ID_FALLBACK=497' "$work/qnn-rpm/usr/lib/dragon-q8b/qnn.conf"
# The SDK's qnn-net-run and libQnnSystem.so need libatomic.so.1.
grep -Fxq 'libatomic.so.1()(64bit)' <<<"$(rpm -qp --requires "$qnn_rpm")"
# Private libraries must not satisfy other packages' dependencies.
if grep -Fq 'dragon-q8b-qnn-compat' <<<"$(rpm -qp --provides "$qnn_rpm")"; then
    fail "dragon-q8b-qnn provides its private compatibility library"
fi
grep -Fq '/etc/dragon-q8b/qnn.conf' <<<"$(rpm -qpc "$qnn_rpm")"
if grep -Fq '/usr/lib/dragon-q8b/qnn.conf' <<<"$(rpm -qpc "$qnn_rpm")"; then
    fail "packaged QAIRT pin must not be %config"
fi
if grep -q 'ld\.so\.conf' <<<"$qnn_files"; then
    fail "QNN RPM must not add the SDK to the system-wide library path"
fi

# The firmware updater: Radxa's images and layout, Armbian's write routine,
# licence statements under their own names, and nothing that runs on install.
edk2_rpm=$(built_rpm dragon-q8b-edk2)
edk2_files=$(rpm -qpl "$edk2_rpm")
has_file "$edk2_files" /usr/bin/dragon-q8b-edk2-update
has_file "$edk2_files" /usr/lib/dragon-q8b/edk2-spinor.sh
has_file "$edk2_files" /usr/lib/dragon-q8b/edk2-version
has_file "$edk2_files" /usr/lib/edk2/radxa/sc8280xp/rawprogram0.xml
has_file "$edk2_files" /usr/lib/edk2/radxa/sc8280xp/patch0.xml
has_file "$edk2_files" /usr/lib/edk2/radxa/sc8280xp/xbl.elf
has_file "$edk2_files" /usr/lib/edk2/radxa/sc8280xp/prog_firehose_ddr.elf
grep -Fxq '/usr/lib/edk2/radxa/radxa-dragon-q8b -> sc8280xp' \
    <<<"$(rpm -qp --qf '[%{FILENAMES} -> %{FILELINKTOS}\n]' "$edk2_rpm")"
has_file "$edk2_files" /usr/share/licenses/dragon-q8b-edk2/NOTICE
has_file "$edk2_files" /usr/share/licenses/dragon-q8b-edk2/edk2-qualcomm.LICENSE
has_file "$edk2_files" /usr/share/licenses/dragon-q8b-edk2/edk2-qualcomm.copyright
fails has_file "$edk2_files" /usr/share/licenses/dragon-q8b-edk2/LICENSE
test "$(rpm -qp --qf '%{LICENSE}' "$edk2_rpm")" = \
    'LicenseRef-Radxa-Firmware-Unspecified AND GPL-2.0-only AND MIT'
test "$(rpm -qp --qf '%{VERSION}' "$edk2_rpm")" = "${EDK2_QUALCOMM_VERSION//-/.}"
grep -Fxq edl-ng <<<"$(rpm -qp --requires "$edk2_rpm")"
# Installing or upgrading the package must never write firmware.
if [[ -n "$(rpm -qp --scripts --triggers "$edk2_rpm")" ]]; then
    fail "dragon-q8b-edk2 must not have scriptlets or triggers"
fi
if grep -Eq '^[-d]....w|^[-d].......w' <<<"$(rpm -qp --qf '[%{FILEMODES:perms} %{FILENAMES}\n]' "$edk2_rpm")"; then
    fail "dragon-q8b-edk2 ships group- or world-writable files"
fi

edl_ng_rpm=$(built_rpm edl-ng)
edl_ng_files=$(rpm -qpl "$edl_ng_rpm")
has_file "$edl_ng_files" /usr/bin/edl-ng
test "$(rpm -qp --qf '%{VERSION}' "$edl_ng_rpm")" = "$EDL_NG_VERSION"
grep -Fxq dotnet-runtime-10.0 <<<"$(rpm -qp --requires "$edl_ng_rpm")"
# LibUsbDotNet's prebuilt libusb for other operating systems is left out.
if grep -Eq '/runtimes/|\.dylib$|libusb-1\.0\.dll$' <<<"$edl_ng_files"; then
    fail "edl-ng RPM ships prebuilt native libraries for other operating systems"
fi

# The updater comes with the support bundle as a weak dependency, so it can
# be removed again; installing it writes no firmware (no scriptlets, above).
support_rpm=$(built_rpm dragon-q8b-support)
grep -Fxq dragon-q8b-edk2 <<<"$(rpm -qp --recommends "$support_rpm")"
if grep -Eq '^(dragon-q8b-edk2|edl-ng)' <<<"$(rpm -qp --requires "$support_rpm")"; then
    fail "dragon-q8b-support must not require the firmware updater"
fi

step "Selective source build"
bash scripts/build-srpms.sh --packages "dragon-q8b-boot dragon-q8b-fastrpc" --output "$work/selective"
bash scripts/validate-srpms.sh "$work/selective"
compgen -G "$work/selective/dragon-q8b-boot-*.src.rpm" >/dev/null
compgen -G "$work/selective/dragon-q8b-fastrpc-*.src.rpm" >/dev/null
fails compgen -G "$work/selective/dragon-q8b-firmware-*.src.rpm"

echo
echo "CI checks passed"
