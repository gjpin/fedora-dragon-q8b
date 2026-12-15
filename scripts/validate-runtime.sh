#!/usr/bin/env bash
set -Eeuo pipefail

failures=0
check() {
    local description=$1
    shift
    if "$@"; then
        printf 'ok: %s\n' "$description"
    else
        printf 'FAIL: %s\n' "$description" >&2
        failures=$((failures + 1))
    fi
}

check_q8b_compatible() {
    [[ -r /proc/device-tree/compatible ]] || return 1
    grep -Fxq 'radxa,dragon-q8b' <<<"$(tr '\0' '\n' < /proc/device-tree/compatible)"
}
# By capability: Fedora's qrtr provides pd-mapper, for example.
check_package() { rpm -q --whatprovides "$1" >/dev/null 2>&1; }
# bluetoothctl waits forever for bluetoothd, which does not run without a
# controller, and exits 0 when it lists none.
check_bluetooth() {
    grep -q '^Controller ' <<<"$(timeout 10 bluetoothctl list 2>/dev/null || true)"
}
# Fedora qcom-firmware ships .xz; the kernel loader tries both names.
check_firmware() { test -e "$1" || test -e "$1.xz"; }
check_dtb() {
    local version=$1
    test -e "/usr/lib/modules/$version/dtb/qcom/sc8280xp-radxa-dragon-q8b.dtb" || \
        test -e "/lib/modules/$version/dtb/qcom/sc8280xp-radxa-dragon-q8b.dtb" || \
        test -e "/boot/dtb-$version/qcom/sc8280xp-radxa-dragon-q8b.dtb"
}
check_adsp_running() {
    local remoteproc firmware state
    for remoteproc in /sys/class/remoteproc/remoteproc*; do
        [[ -d "$remoteproc" ]] || continue
        firmware=$(cat "$remoteproc/firmware" 2>/dev/null || true)
        [[ "$firmware" == *qcadsp8280.mbn ]] || continue
        state=$(cat "$remoteproc/state" 2>/dev/null || true)
        if [[ "$state" != running ]]; then
            printf 'ADSP remoteproc %s is %s (firmware: %s)\n' \
                "${remoteproc##*/}" "${state:-unknown}" "$firmware" >&2
            return 1
        fi
        return 0
    done
    printf 'no remoteproc using qcadsp8280.mbn was found\n' >&2
    return 1
}

# Q8B kernels carry the build id "q8b" (before December 2026: "dragonq8b").
q8b_kernel_re='\.(q8b|dragonq8b)\.'
check_running_q8b_kernel() {
    [[ "$(uname -r)" =~ $q8b_kernel_re ]] || {
        printf 'running kernel %s is not a Dragon Q8B kernel\n' "$(uname -r)" >&2
        return 1
    }
}
# The firmware's own device tree also claims radxa,dragon-q8b, so the
# compatible check above cannot tell it from ours. Radxa's UEFI marks its
# built-in DT in /chosen, and its fixups add lenovo,thinkpad-x13s to the
# compatible list; the running DT must match the installed Q8B DTB instead.
check_q8b_dtb_in_use() {
    local dtb want have
    dtb="/boot/dtb-$(uname -r)/qcom/sc8280xp-radxa-dragon-q8b.dtb"
    [[ -r "$dtb" ]] || { printf 'no Q8B DTB at %s\n' "$dtb" >&2; return 1; }
    if [[ -e /proc/device-tree/chosen/radxa,dtb-builtin ]]; then
        printf 'the kernel got the UEFI built-in device tree, not %s (check the devicetree line of its boot entry)\n' "$dtb" >&2
        return 1
    fi
    command -v fdtget >/dev/null 2>&1 || { printf 'fdtget (dtc) is not installed\n' >&2; return 1; }
    want=$(fdtget "$dtb" / compatible)
    have=$(tr '\0' ' ' < /proc/device-tree/compatible)
    have=${have% }
    [[ "$have" == "$want" ]] || {
        printf 'running compatible "%s" differs from %s ("%s"): UEFI Device Tree Auto Fixup rewrote it\n' \
            "$have" "$dtb" "$want" >&2
        return 1
    }
}
# Both onboard ports are TC956x (QPS615) functions driven by dwmac-tc956x.
check_tc956x_ethernet() {
    local iface driver count=0
    for iface in /sys/class/net/*; do
        driver=$(readlink -f "$iface/device/driver" 2>/dev/null || true)
        [[ "${driver##*/}" == *tc956x* ]] && count=$((count + 1))
    done
    [[ "$count" -ge 2 ]] || {
        printf 'found %s TC956x Ethernet interfaces, expected 2\n' "$count" >&2
        return 1
    }
}
# alsa-lib needs ucm2/conf.d/sc8280xp/<sound card long name>.conf.
check_ucm_profile() {
    local long_name
    [[ -x /usr/libexec/dragon-q8b-ucm-link ]] || return 1
    long_name=$(/usr/libexec/dragon-q8b-ucm-link --print 2>/dev/null || true)
    [[ -n "$long_name" ]] || {
        printf 'the SC8280XP-Radxa-Dragon-Q8B sound card is not registered\n' >&2
        return 1
    }
    [[ -e "/usr/share/alsa/ucm2/conf.d/sc8280xp/$long_name.conf" ]] || {
        printf 'no UCM profile for sound card long name "%s"\n' "$long_name" >&2
        return 1
    }
}
# Fedora's FastRPC finds the board's DSP files through
# /usr/share/hexagon-dsp/conf.d: the device-tree model must be a machine name
# there, and the directory it points at must hold each DSP's shell.
check_fastrpc_board_config() {
    local model conf=/usr/share/hexagon-dsp/conf.d/dragon-q8b.yaml
    local dsp_dir=/usr/share/hexagon-dsp/sc8280xp/radxa/dragon-q8b/dsp shell
    [[ -r "$conf" ]] || { printf 'missing %s\n' "$conf" >&2; return 1; }
    model=$(tr -d '\0' < /sys/firmware/devicetree/base/model 2>/dev/null || true)
    grep -Fq "\"$model\":" "$conf" || {
        printf 'device-tree model "%s" is not a machine in %s\n' "$model" "$conf" >&2
        return 1
    }
    for shell in adsp/fastrpc_shell_0 cdsp/fastrpc_shell_3; do
        [[ -r "$dsp_dir/$shell" ]] || { printf 'missing %s\n' "$dsp_dir/$shell" >&2; return 1; }
    done
}
# The daemons that serve the DSPs' file requests. They only start when the
# matching /dev/fastrpc-* node exists.
check_fastrpc_daemon() {
    local unit=$1 node=$2
    compgen -G "/dev/fastrpc-${node}*" >/dev/null || {
        printf 'no /dev/fastrpc-%s device node\n' "$node" >&2
        return 1
    }
    systemctl is-active --quiet "$unit" || {
        printf '%s is not active\n' "$unit" >&2
        return 1
    }
}
# The card only registers once the topology has loaded; this does not need
# alsa-utils.
check_sound_card() {
    grep -Fq 'SC8280XP-Radxa-Dragon-Q8B' /proc/asound/cards 2>/dev/null || {
        printf 'no SC8280XP-Radxa-Dragon-Q8B sound card in /proc/asound/cards\n' >&2
        return 1
    }
}
# Each USB-C port has a controller of its own (a600000 and a800000). When one
# fails to start, its host controller is left without a driver.
check_usb_c_controller() {
    local dev=/sys/bus/platform/devices/$1.usb xhci role
    local ufs=/sys/bus/platform/devices/1d84000.ufshc
    for xhci in "$dev"/xhci-hcd.*; do
        [[ -e "$xhci/driver" ]] && return 0
    done
    # With the usb-otg overlay a port with a host computer attached is a USB
    # device and has no host controller (docs/hardware.md, USB-C device mode).
    role=$(cat "/sys/class/usb_role/$1.usb-role-switch/role" 2>/dev/null || :)
    if [[ "$role" == device ]]; then
        printf 'note: %s.usb is in USB device role (usb-otg overlay), not a host\n' "$1"
        return 0
    fi
    printf 'the USB host controller of %s.usb is not running\n' "$1" >&2
    # Kernels without config/kernel-patches/0005-* restarted this port's PHY
    # while its controller started, on some boots; more often when the UFS
    # probe had failed (no module fitted).
    if [[ "$1" == a800000 ]]; then
        if [[ -d "$ufs" && ! -e "$ufs/driver" ]]; then
            printf 'UFS is enabled but found no device; without a UFS module run: dragon-q8b-overlay enable no-ufs\n' >&2
        fi
        printf 'see docs/hardware.md (second USB-C port); the port stays down until the next boot\n' >&2
    fi
    return 1
}
check_cmdline_token() {
    local token
    while IFS= read -r token; do
        [[ " $(cat /proc/cmdline) " == *" $token "* ]] || {
            printf 'kernel command line lacks %s\n' "$token" >&2
            return 1
        }
    done < <(awk 'NF && $1 !~ /^#/ {print $1}' /usr/lib/dragon-q8b/cmdline.tokens 2>/dev/null)
}

check 'device tree identifies Radxa Dragon Q8B' check_q8b_compatible
check 'running kernel is a Dragon Q8B kernel' check_running_q8b_kernel
check 'the running device tree is the installed Q8B DTB' check_q8b_dtb_in_use
check 'board kernel command-line tokens are active' check_cmdline_token
for package in qrtr tqftpserv bluez alsa-ucm qcom-firmware pd-mapper dragon-q8b-support \
    dragon-q8b-kernel dragon-q8b-firmware dragon-q8b-boot dragon-q8b-overlays \
    dragon-q8b-alsa-ucm fastrpc fastrpc-services dragon-q8b-fastrpc; do
    check "RPM $package is installed" check_package "$package"
done
if command -v rpm >/dev/null 2>&1 && rpm -q dragon-q8b-qnn >/dev/null 2>&1; then
    check "RPM dragon-q8b-qnn is installed" check_package dragon-q8b-qnn
fi

if command -v rpm >/dev/null 2>&1; then
    while IFS= read -r version; do
        [[ -n "$version" ]] || continue
        check "Q8B DTB installed for kernel $version" check_dtb "$version"
    done < <(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' 2>/dev/null | grep -E "$q8b_kernel_re" || true)
fi

for firmware in \
    /lib/firmware/qcom/sc8280xp/qccdsp8280.mbn \
    /lib/firmware/qcom/sc8280xp/radxa/dragon-q8b/qcadsp8280.mbn \
    /lib/firmware/qcom/sc8280xp/qupv3fw.elf \
    /lib/firmware/qcom/vpu/vpu20_p4_gen2_s6.mbn; do
    check "firmware $firmware exists" check_firmware "$firmware"
done
check 'ADSP remoteproc loaded qcadsp8280.mbn and is running' check_adsp_running

if ! compgen -G '/sys/class/bluetooth/hci*' >/dev/null; then
    printf 'skip: no Bluetooth controller is present\n'
elif command -v bluetoothctl >/dev/null 2>&1; then
    check 'Bluetooth controller is visible' check_bluetooth
fi
if command -v lspci >/dev/null 2>&1; then
    check 'PCIe devices are enumerated' lspci
fi
if command -v aplay >/dev/null 2>&1; then
    check 'ALSA card is visible' aplay -l
fi
check 'AudioReach topology is found under the name the sound card requests' \
    check_firmware /lib/firmware/qcom/sc8280xp/SC8280XP-Radxa-Dragon-Q8B-tplg.bin
check 'the sound card is registered' check_sound_card
check 'ALSA UCM profile matches the sound card long name' check_ucm_profile
check 'FastRPC board configuration resolves to the DSP libraries' check_fastrpc_board_config
if command -v systemctl >/dev/null 2>&1; then
    check 'adsprpcd.service is serving the ADSP' check_fastrpc_daemon adsprpcd.service adsp
    check 'cdsprpcd.service is serving the CDSP' check_fastrpc_daemon cdsprpcd.service cdsp
    # Needs the remote heap in the device tree (config/kernel-patches/0001-*).
    check 'adsprpcd_audiopd.service is serving the audio PD' \
        check_fastrpc_daemon adsprpcd_audiopd.service adsp
fi
check 'the first USB-C port has a running host controller or is a USB device' check_usb_c_controller a600000
check 'the second USB-C port has a running host controller or is a USB device' check_usb_c_controller a800000
check 'both TC956x Ethernet ports have a network interface' check_tc956x_ethernet

if command -v journalctl >/dev/null 2>&1; then
    # Here-string, not a pipe: with pipefail, grep -q closing the pipe at the
    # first match would make journalctl fail and hide the very lines sought.
    # "Direct firmware load for NAME failed with error -2"
    if grep -Eiq 'firmware: failed to load|Direct firmware load for .* failed' <<<"$(journalctl -k -b --no-pager)"; then
        printf 'FAIL: kernel log contains firmware load failures\n' >&2
        failures=$((failures + 1))
    else
        printf 'ok: kernel log has no firmware load failures\n'
    fi
fi

if [[ $failures -gt 0 ]]; then
    printf '%s runtime checks failed\n' "$failures" >&2
    exit 1
fi
printf 'all runtime checks passed\n'
