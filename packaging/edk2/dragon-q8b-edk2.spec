# Placeholders. scripts/build-srpms.sh writes the pinned Radxa commit and its
# release tag (config/dragon-q8b.env) into these lines.
%global _source_edk2_ref UNSET
%global _source_edk2_version 0
%{!?package_release:%global package_release 1}
%{!?edk2_qualcomm_ref:%global edk2_qualcomm_ref %{_source_edk2_ref}}
%{!?edk2_qualcomm_version:%global edk2_qualcomm_version %{_source_edk2_version}}
# Radxa's release tags look like 0.1.0-9; an RPM version cannot contain "-".
%global edk2_rpm_version %(printf '%%s' '%{edk2_qualcomm_version}' | tr '-' '.')

# EDK2 firmware images are prebuilt blobs for SPI NOR.
%global debug_package %{nil}
%global _binaries_in_noarch_packages_terminate_build 0
%global __strip /bin/true
%global __brp_strip %{nil}
%global __brp_strip_comment_note %{nil}
%global __brp_strip_static_archive %{nil}
AutoReqProv:    no

Name:           dragon-q8b-edk2
Version:        %{edk2_rpm_version}
Release:        %{package_release}%{?dist}
Summary:        Radxa EDK2 SPI NOR firmware and update tool for Dragon Q8B
# The firmware images: a project-specific identifier that claims nothing, as
# in dragon-q8b-firmware (see the NOTICE). The write routine is Armbian's
# (GPL-2.0-only), the command around it belongs to this repository (MIT).
License:        LicenseRef-Radxa-Firmware-Unspecified AND GPL-2.0-only AND MIT
URL:            https://github.com/gjpin/fedora-dragon-q8b
BuildArch:      noarch
Requires:       bash
Requires:       coreutils
Requires:       diffutils
Requires:       grep
Requires:       sed
# partx, for restore_spinor
Requires:       util-linux-core
Requires:       edl-ng

Source0:        edk2-qualcomm-%{edk2_qualcomm_ref}.tar.gz
# Armbian's radxa-edk2-spinor extension provides the write routine.
Source1:        radxa-edk2-spinor.sh
Source2:        dragon-q8b-edk2-update
Source3:        dragon-q8b-edk2.NOTICE

%description
Prebuilt Radxa EDK II firmware images for the Qualcomm SC8280XP-based Radxa
Dragon Q8B and a command that writes them to the board's SPI NOR from the
running system. The NOR is owned by TrustZone and is written through the
qcom_scm_storage MTD device with edl-ng, using the routine from Armbian's
radxa-edk2-spinor extension: it backs up the current contents, writes from a
scratch copy and reads every image back before it reports success.

Installing or upgrading this package never writes firmware. That only happens
when dragon-q8b-edk2-update update_spinor is run.

%prep
%setup -q -c -T
tar -xf %{SOURCE0}

%build
# Armbian's write_uboot_platform_mtd(), unchanged. It finds the
# qcom_scm_storage MTD by name, saves a timestamped backup, copies the images
# to a scratch directory (patch0.xml rewrites the GPT image in place), writes
# with edl-ng and reads every image back.
{
    printf '%%s\n' \
        '# write_uboot_platform_mtd() from extensions/radxa-edk2-spinor.sh of the' \
        '# Armbian build framework (https://github.com/armbian/build), unchanged.' \
        '# SPDX-License-Identifier: GPL-2.0-only' \
        '# Sourced by dragon-q8b-edk2-update.' \
        ''
    sed -n '/^function write_uboot_platform_mtd() {$/,/^}$/p' '%{SOURCE1}'
} > edk2-spinor.sh
# An upstream rewrite that this extraction no longer matches must fail the
# build, not ship a command without its write routine.
grep -q '^function write_uboot_platform_mtd() {$' edk2-spinor.sh
grep -q 'edl-ng --hostdev-as-target' edk2-spinor.sh
test "$(tail -n1 edk2-spinor.sh)" = '}'
bash -n edk2-spinor.sh
printf '%%s (radxa-pkg/edk2-qualcomm %%s)\n' \
    '%{edk2_qualcomm_version}' '%{edk2_qualcomm_ref}' > edk2-version

%install
srcdir=$(find . -maxdepth 1 -type d -name 'edk2-qualcomm-*' -print -quit)
test -n "$srcdir"
test -d "$srcdir/src/sc8280xp"
test -f "$srcdir/src/sc8280xp/rawprogram0.xml"
test -f "$srcdir/src/sc8280xp/patch0.xml"

install -d %{buildroot}%{_prefix}/lib/edk2/radxa
cp -a "$srcdir/src/sc8280xp" %{buildroot}%{_prefix}/lib/edk2/radxa/sc8280xp
find %{buildroot}%{_prefix}/lib/edk2/radxa/sc8280xp -type d -exec chmod 0755 {} +
find %{buildroot}%{_prefix}/lib/edk2/radxa/sc8280xp -type f -exec chmod 0644 {} +
ln -s sc8280xp %{buildroot}%{_prefix}/lib/edk2/radxa/radxa-dragon-q8b

install -Dpm0755 %{SOURCE2} %{buildroot}%{_bindir}/dragon-q8b-edk2-update
install -Dpm0644 edk2-spinor.sh %{buildroot}%{_prefix}/lib/dragon-q8b/edk2-spinor.sh
install -Dpm0644 edk2-version %{buildroot}%{_prefix}/lib/dragon-q8b/edk2-version

# The only licence statements Radxa's repository makes, shipped under names
# that say what they are, plus this package's own provenance notice. They are
# not presented as a licence from Qualcomm for the binaries.
for upstream_file in LICENSE debian/copyright; do
    if [ ! -f "$srcdir/$upstream_file" ]; then
        echo "Radxa EDK2 archive has no $upstream_file" >&2
        exit 1
    fi
done
install -Dpm0644 "$srcdir/LICENSE" \
    %{buildroot}%{_licensedir}/%{name}/edk2-qualcomm.LICENSE
install -Dpm0644 "$srcdir/debian/copyright" \
    %{buildroot}%{_licensedir}/%{name}/edk2-qualcomm.copyright
install -Dpm0644 %{SOURCE3} %{buildroot}%{_licensedir}/%{name}/NOTICE

%check
# Every image rawprogram0.xml programs is in the package and fits its
# partition; edl-ng skips a missing file without failing.
fw=%{buildroot}%{_prefix}/lib/edk2/radxa/sc8280xp
images=0
while read -r entry; do
    file=$(printf '%%s\n' "$entry" | sed -n 's/.* filename="\([^"]*\)".*/\1/p')
    sectors=$(printf '%%s\n' "$entry" | sed -n 's/.* num_partition_sectors="\([0-9]*\)".*/\1/p')
    [ -n "$file" ] || continue
    test -s "$fw/$file"
    test -n "$sectors"
    test "$(stat -c %%s "$fw/$file")" -le "$((sectors * 4096))"
    images=$((images + 1))
done <<EOF
$(grep -o '<program [^>]*' "$fw/rawprogram0.xml")
EOF
test "$images" -gt 0
# dragon-q8b-edk2-update tells a downgrade by the build time in the XBL image.
# A release that no longer carries one must not go unnoticed.
xbl=$(grep -o '<program [^>]*' "$fw/rawprogram0.xml" | grep ' label="XBL"' | \
    sed -n 's/.* filename="\([^"]*\)".*/\1/p')
test -n "$xbl"
LC_ALL=C grep -a -q 'OEM_IMAGE_UUID_STRING=Q_SENTINEL_{[0-9A-Fa-f-]*}_[0-9]\{8\}_[0-9]\{4\}' "$fw/$xbl"
# The command finds its write routine and refuses to write on another board.
bash -n %{buildroot}%{_bindir}/dragon-q8b-edk2-update
DRAGON_Q8B_EDK2_SPINOR_LIB=%{buildroot}%{_prefix}/lib/dragon-q8b/edk2-spinor.sh \
    bash -c 'source "$DRAGON_Q8B_EDK2_SPINOR_LIB" && [ "$(type -t write_uboot_platform_mtd)" = function ]'
%{buildroot}%{_bindir}/dragon-q8b-edk2-update help >/dev/null

%files
%dir %{_licensedir}/%{name}
%license %{_licensedir}/%{name}/NOTICE
%license %{_licensedir}/%{name}/edk2-qualcomm.LICENSE
%license %{_licensedir}/%{name}/edk2-qualcomm.copyright
%{_bindir}/dragon-q8b-edk2-update
%dir %{_prefix}/lib/dragon-q8b
%{_prefix}/lib/dragon-q8b/edk2-spinor.sh
%{_prefix}/lib/dragon-q8b/edk2-version
%dir %{_prefix}/lib/edk2
%dir %{_prefix}/lib/edk2/radxa
%{_prefix}/lib/edk2/radxa/sc8280xp
%{_prefix}/lib/edk2/radxa/radxa-dragon-q8b

%changelog
* Sat Dec 12 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0.9-1
- Package Radxa's prebuilt EDK II firmware for the Dragon Q8B and
  dragon-q8b-edk2-update, which writes it to the SPI NOR with the routine
  from Armbian's radxa-edk2-spinor extension.
- update_spinor only runs on a Dragon Q8B, cannot be stopped half way by a
  lost terminal, logs to /var/log and keeps its backups readable by root only.
- status compares the packaged images with the SPI NOR without writing.
- update_spinor does not replace a newer firmware without --allow-downgrade.
- restore_spinor undoes an update: it writes every partition update_spinor
  writes back from a backup and verifies them. TrustZone refuses writes to
  the rest of the SPI NOR.
