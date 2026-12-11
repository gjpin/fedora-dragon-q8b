#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: bootstrap-fedora-dragon-q8b.sh [options]

Install Fedora and COPR support for a Radxa Dragon Q8B.

Options:
  --copr OWNER/PROJECT       Override the COPR repository
  --force                    Continue past board/release detection failures
  --skip-dracut              Skip full initramfs regeneration (recommended for test VMs)
  --allow-unsigned-secure-boot
                             Continue when Secure Boot is enabled
  --trial-boot               Keep the current default boot entry and boot the
                             Dragon Q8B kernel only once, on the next reboot
                             (grub2-reboot). If it does not come up, a power
                             cycle returns to the kernel that works today.
  -h, --help                Show this help

The script never flashes SPI/UEFI firmware, removes old kernels, upgrades the
whole system, or reboots automatically. Without --trial-boot the Dragon Q8B
kernel becomes the default boot entry, as any newly installed Fedora kernel
does; the kernels already installed stay in the boot menu.
EOF
}

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC1091
source "$repo_root/config/dragon-q8b.env"

force=0
skip_dracut=0
allow_unsigned_secure_boot=0
trial_boot=0
copr_owner=${COPR_OWNER:-}
copr_project=${COPR_PROJECT:-dragon-q8b}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --copr)
            copr=${2:?missing OWNER/PROJECT after --copr}
            [[ "$copr" == */* ]] || { echo "COPR must be OWNER/PROJECT" >&2; exit 2; }
            copr_owner=${copr%%/*}
            copr_project=${copr#*/}
            shift 2
            ;;
        --force) force=1; shift ;;
        --skip-dracut) skip_dracut=1; shift ;;
        --allow-unsigned-secure-boot) allow_unsigned_secure_boot=1; shift ;;
        --trial-boot) trial_boot=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

die() { echo "bootstrap: $*" >&2; exit 1; }
warn() { echo "bootstrap: warning: $*" >&2; }

[[ $EUID -eq 0 ]] || die "run as root"
command -v rpm >/dev/null || die "rpm is required"
command -v systemctl >/dev/null || warn "systemctl is unavailable; service enablement will be skipped"

machine_arch=$(uname -m)
if [[ "$machine_arch" != aarch64 && $force -eq 0 ]]; then
    die "Dragon Q8B Fedora support requires aarch64 (detected $machine_arch); use --force only for packaging tests"
fi

compatible=
if [[ -r /proc/device-tree/compatible ]]; then
    compatible=$(tr '\0' '\n' < /proc/device-tree/compatible | paste -sd, -)
fi
if [[ "$compatible" != *"${Q8B_COMPATIBLE:-radxa,dragon-q8b}"* && $force -eq 0 ]]; then
    die "device tree does not identify Radxa Dragon Q8B (compatible: ${compatible:-unavailable})"
fi

fedora_release=$(rpm -E '%{fedora}' 2>/dev/null || true)
expected_release=${FEDORA_RELEASE:-45}
if [[ "$expected_release" != auto && -n "$fedora_release" && "$fedora_release" != "$expected_release" && $force -eq 0 ]]; then
    die "this repository is configured for Fedora $expected_release, detected Fedora $fedora_release"
fi

# UEFI SecureBoot variable (EFI_GLOBAL_VARIABLE GUID): 4 attribute bytes, then
# the 1-byte state. /sys/firmware/efi/mok_variables only holds shim's MOK
# tables, never this variable, so it cannot be used for the check.
secure_boot_enabled() {
    local var=/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c
    if command -v mokutil >/dev/null 2>&1; then
        grep -qi 'SecureBoot enabled' <<<"$(mokutil --sb-state 2>/dev/null)" && return 0
    fi
    [[ -r "$var" ]] || return 1
    [[ "$(od -An -tu1 -j4 -N1 "$var" | tr -d '[:space:]')" == 1 ]]
}
if secure_boot_enabled && [[ $allow_unsigned_secure_boot -eq 0 ]]; then
    die "Secure Boot is enabled; configure and enroll a kernel signing key before installing the unsigned COPR kernel"
fi

[[ -n "$copr_owner" ]] || die "set COPR_OWNER or pass --copr OWNER/PROJECT"

dnf_cmd=$(command -v dnf5 || command -v dnf || true)
[[ -n "$dnf_cmd" ]] || die "dnf or dnf5 is required"

echo "Installing COPR integration for $copr_owner/$copr_project"
mkdir -p /etc/yum.repos.d
if ! "$dnf_cmd" copr --help >/dev/null 2>&1; then
    "$dnf_cmd" -y install --setopt=install_weak_deps=False --nodocs dnf-plugins-core >/dev/null 2>&1 || \
        "$dnf_cmd" -y install --setopt=install_weak_deps=False --nodocs dnf5-plugins || true
fi
"$dnf_cmd" -y copr enable "$copr_owner/$copr_project" || \
    die "could not enable COPR $copr_owner/$copr_project for this Fedora release"

packages=(
    qrtr
    tqftpserv
    bluez
    alsa-ucm
    qcom-firmware
    dragon-q8b-support
)

# Default boot entry before the Q8B kernel is installed (for --trial-boot).
previous_default=
if command -v grubby >/dev/null 2>&1; then
    previous_default=$(grubby --default-kernel 2>/dev/null || true)
fi
if [[ $trial_boot -eq 1 ]]; then
    command -v grub2-reboot >/dev/null 2>&1 || die "--trial-boot needs grub2-reboot (grub2-tools-minimal)"
    [[ "$previous_default" == /* && -f "$previous_default" ]] || \
        die "--trial-boot could not determine the current default kernel (grubby --default-kernel)"
fi

echo "Installing Fedora and Dragon Q8B packages"
dnf_opts=(
    --nodocs
    --setopt=install_weak_deps=False
    --setopt=max_parallel_downloads=1
    --setopt=timeout=120
    --setopt=retries=10
)

install_success=0
for attempt in {1..5}; do
    if "$dnf_cmd" -y install "${dnf_opts[@]}" "${packages[@]}"; then
        install_success=1
        break
    else
        echo "Package install attempt $attempt failed, retrying in 5s..."
        sleep 5
    fi
done

[[ $install_success -eq 1 ]] || die "Failed to install required packages after 5 attempts"

if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload || :
    if systemctl cat pd-mapper.service >/dev/null 2>&1; then
        systemctl enable pd-mapper.service || warn "could not enable pd-mapper.service"
    fi
    if systemctl list-unit-files dragon-q8b-bt.service >/dev/null 2>&1; then
        systemctl enable dragon-q8b-bt.service || warn "could not enable dragon-q8b-bt.service"
    fi
    if systemctl list-unit-files dragon-q8b-thermal.service >/dev/null 2>&1; then
        systemctl enable dragon-q8b-thermal.service || warn "could not enable dragon-q8b-thermal.service"
    fi
    if systemctl list-unit-files bluetooth.service >/dev/null 2>&1; then
        systemctl enable bluetooth.service || warn "could not enable bluetooth.service"
    fi
    # Not tqftpserv-populate-readwrite.service: it waits 90 s at every boot for
    # a "persist" partition, which this board does not have, and holds up
    # tqftpserv.service meanwhile.
    while read -r unit _; do
        [[ -n "$unit" ]] || continue
        systemctl enable "$unit" || warn "could not enable $unit"
    done < <(systemctl list-unit-files --type=service --no-legend 'qrtr*' 'tqftpserv.service' 2>/dev/null || true)
fi

if [[ -x /usr/libexec/dragon-q8b-refresh-boot ]]; then
    /usr/libexec/dragon-q8b-refresh-boot || warn "could not update all Fedora boot entries"
fi
if [[ -x /usr/libexec/dragon-q8b-thermal ]]; then
    /usr/libexec/dragon-q8b-thermal --apply-config || warn "could not apply thermal governor configuration"
fi
if [[ $skip_dracut -eq 0 ]] && command -v dracut >/dev/null 2>&1; then
    found_dragon_kernel=0
    declare -A seen_kvers
    for mod_dir in /usr/lib/modules/* /lib/modules/*; do
        [[ -d "$mod_dir" ]] || continue
        kver=$(basename "$mod_dir")
        [[ -z "${seen_kvers[$kver]:-}" ]] || continue
        seen_kvers["$kver"]=1
        
        if [[ "$kver" == *dragon* ]] || [[ -f "$mod_dir/dtb/qcom/sc8280xp-radxa-dragon-q8b.dtb" ]]; then
            echo "Regenerating initramfs for Dragon Q8B kernel $kver..."
            dracut --kver "$kver" --force || warn "could not regenerate initramfs for $kver"
            found_dragon_kernel=1
        fi
    done
    
    if [[ $found_dragon_kernel -eq 0 ]]; then
        target_kver=$(uname -r)
        echo "Regenerating initramfs for fallback kernel $target_kver..."
        dracut --kver "$target_kver" --force || warn "could not regenerate initramfs for $target_kver"
    fi
fi

q8b_dtb_relpath=${Q8B_DTB:-qcom/sc8280xp-radxa-dragon-q8b.dtb}
# Newest installed kernel that ships the Q8B DTB.
newest_q8b_kernel() {
    local version newest=
    while IFS= read -r version; do
        [[ -n "$version" && -f "/boot/vmlinuz-$version" ]] || continue
        [[ -f "/usr/lib/modules/$version/dtb/$q8b_dtb_relpath" ]] && newest=$version
    done < <(find /usr/lib/modules -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | sort -V)
    [[ -n "$newest" ]] && printf '%s\n' "$newest"
}
q8b_version=$(newest_q8b_kernel || true)

trial_armed=0
if [[ $trial_boot -eq 1 && -n "$q8b_version" ]]; then
    if [[ "$previous_default" == "/boot/vmlinuz-$q8b_version" ]]; then
        warn "the Dragon Q8B kernel was already the default boot entry; --trial-boot changes nothing"
    else
        entry_id=
        for entry in /boot/loader/entries/*-"$q8b_version".conf; do
            [[ -f "$entry" ]] || continue
            entry_id=$(basename "$entry" .conf)
            break
        done
        if [[ -n "$entry_id" ]] && grubby --set-default "$previous_default" >/dev/null && \
                grub2-reboot "$entry_id"; then
            trial_armed=1
        else
            warn "could not arm a one-time boot of $q8b_version; check 'grubby --default-kernel' before rebooting"
        fi
    fi
fi

echo
echo "Installed package versions:"
rpm -q "${packages[@]}"
echo
echo "Q8B postflight:"
printf '  architecture: %s\n' "$machine_arch"
printf '  compatible: %s\n' "${compatible:-unavailable}"
printf '  running kernel: %s\n' "$(uname -r)"
printf '  custom kernels: %s\n' "$(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' 2>/dev/null | \
    grep -E '\.(q8b|dragonq8b)\.' | LC_ALL=C sort | tr '\n' ' ' || true)"
default_now=
if command -v grubby >/dev/null 2>&1; then
    default_now=$(grubby --default-kernel 2>/dev/null || true)
fi
printf '  default boot entry: %s\n' "${default_now:-unknown}"

if [[ -e /proc/device-tree/compatible && "$compatible" == *"${Q8B_COMPATIBLE:-radxa,dragon-q8b}"* ]]; then
    command -v lspci >/dev/null 2>&1 && lspci -nn || true
    command -v aplay >/dev/null 2>&1 && aplay -l || true
fi

echo
if [[ -z "$q8b_version" ]]; then
    echo "No kernel with the Dragon Q8B device tree is installed; check the package installation above."
elif [[ "$(uname -r)" == "$q8b_version" ]]; then
    echo "The Dragon Q8B kernel $q8b_version is running."
elif [[ $trial_armed -eq 1 ]]; then
    echo "The next boot, and only that one, uses the Dragon Q8B kernel $q8b_version."
    echo "The default boot entry is still $previous_default."
    echo "  If the board comes up, make the Q8B kernel the default:"
    echo "    sudo grubby --set-default /boot/vmlinuz-$q8b_version"
    echo "  If it does not, power-cycle the board; it boots the default entry again."
elif [[ "$default_now" == "/boot/vmlinuz-$q8b_version" ]]; then
    echo "The Dragon Q8B kernel $q8b_version is installed and is the default boot entry. Reboot to use it."
    echo "The previously installed kernels stay in the boot menu as fallback entries."
else
    echo "The Dragon Q8B kernel $q8b_version is installed but is not the default boot entry (${default_now:-unknown})."
    echo "Select it in the boot menu, or run: sudo grubby --set-default /boot/vmlinuz-$q8b_version"
fi
echo "Bootstrap completed without flashing firmware or removing rollback kernels."
