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

for command in shellcheck rpmbuild rpmspec rpm git dtc fdtget; do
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
    packaging/boot/dragon-q8b-thermal
    packaging/boot/50-dragon-q8b.install
    packaging/boot/91-dragon-q8b.install
    packaging/boot/96-dragon-q8b.install
    packaging/alsa/dragon-q8b-ucm-link
    packaging/overlays/dragon-q8b-overlay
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
# The thermal default must be a governor Fedora's kernel builds.
grep -Fxq 'GOVERNOR=step_wise' packaging/boot/dragon-q8b-thermal.conf
# Every forced dracut driver name is spelled as a module name.
fails grep -Fq 'ufshcd_platform' packaging/boot/40-dragon-q8b.conf
test ! -e packaging/overlays/sc8280xp-radxa-dragon-q8b-pwm-fan.dtso
fails grep -Fxq 'local:sc8280xp-radxa-dragon-q8b-pwm-fan' config/overlays.list
fails bash packaging/boot/dragon-q8b-thermal --fan-speed 3 || \
    fail "dragon-q8b-thermal accepted the retired --fan-speed option"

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

step "QNN helper"
# Never the host's own QNN state: on a board with an accepted licence the
# installer would otherwise really run. Callers override single paths.
qnn_sync() {
    QNN_STATE_DIR="$work/qnn-state" \
    QNN_BASE_DIR="${QNN_BASE_DIR:-$work/qnn-absent}" \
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
    qnn_sync exec sh -c 'printf "%s\n" "$LD_LIBRARY_PATH" "$ADSP_LIBRARY_PATH" "$DSP_LIBRARY_PATH"')
test "$(sed -n 1p <<<"$exec_env")" = "$qnn_base/current/lib/$QAIRT_TARGET"
test "$(sed -n 2p <<<"$exec_env")" = "$skel_dir"
test "$(sed -n 3p <<<"$exec_env")" = "$skel_dir;/somewhere"
fails qnn_sync exec || fail "dragon-q8b-qnn exec accepted an empty command"
# The program name is not parsed as an option of bash's exec builtin.
QNN_BASE_DIR="$qnn_base" fails qnn_sync exec -c true || fail "dragon-q8b-qnn exec accepted an option as the program"
grep -Fq 'Usage: dragon-q8b-qnn' <<<"$(qnn_sync exec --help)"
# DSP_LIBRARY_PATH set to nothing still counts as set for FastRPC.
# shellcheck disable=SC2016
exec_env=$(QNN_BASE_DIR="$qnn_base" DSP_LIBRARY_PATH='' \
    qnn_sync exec sh -c 'printf "%s\n" "$DSP_LIBRARY_PATH"')
test "$exec_env" = "$skel_dir"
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
has_file "$boot_files" /usr/lib/udev/rules.d/85-dragon-q8b-thermal.rules
if grep -q 'tmpfiles.d' <<<"$boot_files"; then
    fail "boot RPM must not write a thermal governor from tmpfiles.d"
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
grep -Fq '/etc/dragon-q8b/qnn.conf' <<<"$(rpm -qpc "$qnn_rpm")"
if grep -Fq '/usr/lib/dragon-q8b/qnn.conf' <<<"$(rpm -qpc "$qnn_rpm")"; then
    fail "packaged QAIRT pin must not be %config"
fi
if grep -q 'ld\.so\.conf' <<<"$qnn_files"; then
    fail "QNN RPM must not add the SDK to the system-wide library path"
fi

built_rpm dragon-q8b-support >/dev/null

step "Selective source build"
bash scripts/build-srpms.sh --packages "dragon-q8b-boot dragon-q8b-fastrpc" --output "$work/selective"
bash scripts/validate-srpms.sh "$work/selective"
compgen -G "$work/selective/dragon-q8b-boot-*.src.rpm" >/dev/null
compgen -G "$work/selective/dragon-q8b-fastrpc-*.src.rpm" >/dev/null
fails compgen -G "$work/selective/dragon-q8b-firmware-*.src.rpm"

echo
echo "CI checks passed"
