%global _source_edk2_ref 48835fa3de36ea80597cf39e7a41a9ddf9648f52
%global _source_edk2_version 0.1.0-9
%{!?package_release:%global package_release 1}
%{!?edk2_qualcomm_ref:%global edk2_qualcomm_ref %{_source_edk2_ref}}
%{!?edk2_qualcomm_version:%global edk2_qualcomm_version %{_source_edk2_version}}

# EDK2 firmware images are prebuilt blobs for SPI NOR.
%global debug_package %{nil}
%global _binaries_in_noarch_packages_terminate_build 0
%global __strip /bin/true
%global __brp_strip %{nil}
%global __brp_strip_comment_note %{nil}
%global __brp_strip_static_archive %{nil}
AutoReqProv:    no

Name:           dragon-q8b-edk2
Version:        0.1.0.9
Release:        %{package_release}%{?dist}
Summary:        Radxa EDK2 SPI NOR firmware and update tool for Dragon Q8B
License:        GPL-2.0-only AND BSD-2-Clause-Patent
URL:            https://github.com/gjpin/fedora-dragon-q8b
BuildArch:      noarch
Requires:       bash
Requires:       coreutils
Requires:       diffutils
Requires:       edl-ng

Source0:        edk2-qualcomm-%{edk2_qualcomm_ref}.tar.gz
# Armbian's radxa-edk2-spinor extension provides the updater function.
Source1:        radxa-edk2-spinor.sh

%description
Prebuilt Radxa EDK II firmware images for the Qualcomm SC8280XP-based Radxa
Dragon Q8B and the SPI NOR update tool from Armbian's radxa-edk2-spinor
extension. The NOR is owned by TrustZone and is written through the
qcom_scm_storage MTD device with edl-ng; the tool backs up the current
contents, writes from a scratch copy and verifies every image before it
returns success.

%prep
%setup -q -c -T
tar -xf %{SOURCE0}

%build
# Extract Armbian's write_uboot_platform_mtd() verbatim and wrap it as a
# standalone command. It discovers the qcom_scm_storage MTD by name, saves a
# timestamped backup, copies images to a scratch dir (patch0.xml rewrites the
# GPT in place), flashes with edl-ng, and reads every image back.
{
    printf '%%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' ''
    sed -n '/^function write_uboot_platform_mtd/,/^}/p' '%{SOURCE1}'
    cat <<'WRAPPER'

firmware_dir=/usr/lib/edk2/radxa/radxa-dragon-q8b

usage() {
    cat <<'EOF'
Usage: dragon-q8b-edk2-update <action>

Actions:
  update_spinor            Back up, write and verify EDK2 SPI NOR firmware
  backup_spinor [FILE]     Back up the current SPI NOR contents
  help                     Show this help

The SPI NOR device is discovered by its qcom_scm_storage MTD name.
EOF
}

discover_mtd() {
    local sysdev
    for sysdev in /sys/class/mtd/mtd*; do
        [[ "${sysdev}" =~ /mtd[0-9]+$ && "$(cat "${sysdev}/name" 2>/dev/null)" == "qcom_scm_storage" ]] || continue
        printf '/dev/%%s\n' "${sysdev##*/}"
        return 0
    done
    return 1
}

action=${1:-help}
shift || true
case "$action" in
    update_spinor)
        write_uboot_platform_mtd "$firmware_dir" "" /dev/stderr ""
        ;;
    backup_spinor)
        mtd=$(discover_mtd) || {
            echo "SPI NOR not available: no qcom_scm_storage MTD device" >&2
            exit 1
        }
        output=${1:-/var/backups/spinor-$(date +%%Y%%m%%d-%%H%%M%%S).bin}
        mkdir -p "$(dirname "$output")"
        dd if="$mtd" of="$output" bs=64k status=none
        echo "Saved current SPI NOR contents to $output"
        ;;
    help|-h|--help)
        usage
        ;;
    *)
        echo "Unsupported action: '$action'" >&2
        usage >&2
        exit 1
        ;;
esac
WRAPPER
} > dragon-q8b-edk2-update
chmod 0755 dragon-q8b-edk2-update

%install
srcdir=$(find . -maxdepth 1 -type d -name 'edk2-qualcomm-*' -print -quit)
test -n "$srcdir"
test -f "$srcdir/LICENSE"
test -d "$srcdir/src/sc8280xp"
test -f "$srcdir/src/sc8280xp/rawprogram0.xml"
test -f "$srcdir/src/sc8280xp/patch0.xml"

install -d %{buildroot}%{_prefix}/lib/edk2/radxa
cp -a "$srcdir/src/sc8280xp" %{buildroot}%{_prefix}/lib/edk2/radxa/sc8280xp
ln -s sc8280xp %{buildroot}%{_prefix}/lib/edk2/radxa/radxa-dragon-q8b

install -Dpm0755 dragon-q8b-edk2-update %{buildroot}%{_bindir}/dragon-q8b-edk2-update

install -Dpm0644 "$srcdir/LICENSE" %{buildroot}%{_licensedir}/%{name}/LICENSE

%files
%license %{_licensedir}/%{name}/LICENSE
%{_bindir}/dragon-q8b-edk2-update
%{_prefix}/lib/edk2/radxa/sc8280xp
%{_prefix}/lib/edk2/radxa/radxa-dragon-q8b

%changelog
* Fri Dec 11 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0.9-3
- Use the SPI NOR update routine from Armbian's radxa-edk2-spinor extension:
  discover the qcom_scm_storage MTD, back up before writing, and verify every
  image after flashing.

* Fri Nov 20 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0.9-2
- Handle missing action arguments and print usage in the firmware update tool.

* Wed Nov 18 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0.9-1
- Add Radxa EDK2 SPI NOR firmware and update tool for Dragon Q8B.
