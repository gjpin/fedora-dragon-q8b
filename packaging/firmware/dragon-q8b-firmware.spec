# Placeholders. scripts/build-srpms.sh writes the pinned Radxa commit and the
# version from its debian/changelog (config/dragon-q8b.env) into these lines.
%global _source_firmware_ref UNSET
%global _source_firmware_version 0
%{!?package_release:%global package_release 1}
%{!?radxa_firmware_ref:%global radxa_firmware_ref %{_source_firmware_ref}}
%{!?radxa_firmware_version:%global radxa_firmware_version %{_source_firmware_version}}

# Firmware and Hexagon DSP binaries are architecture-independent data blobs for host packaging
%global _binaries_in_noarch_packages_terminate_build 0
%global __strip /bin/true
%global __brp_strip %{nil}
%global __brp_strip_comment_note %{nil}
%global __brp_strip_static_archive %{nil}
%global __brp_ldconfig %{nil}
AutoReqProv:    no

%global q8b_tplg SC8280XP-Radxa-Dragon-Q8B-tplg.bin

Name:           dragon-q8b-firmware
Version:        %{radxa_firmware_version}
Release:        %{package_release}%{?dist}
Summary:        Radxa Dragon Q8B supplemental Qualcomm firmware
# A project-specific identifier that claims nothing: no licence from Qualcomm
# for the binaries is known (see the NOTICE). Not LicenseRef-Fedora-Firmware,
# which would assert that they are redistributable.
License:        LicenseRef-Radxa-Firmware-Unspecified
URL:            https://github.com/gjpin/fedora-dragon-q8b
BuildArch:      noarch
Requires:       qcom-firmware

Source0:        radxa-firmware-%{radxa_firmware_ref}.tar.gz
Source1:        firmware.files
Source2:        dragon-q8b-firmware.NOTICE

%description
Supplemental Dragon Q8B firmware from Radxa. Fedora's qcom-firmware package
owns generic Qualcomm blobs including LENOVO/21BX GPU ZAP reused by the Q8B
DTS. This package installs only the Q8B-specific paths listed in firmware.files.

%prep
%setup -q -c -T
tar -xf %{SOURCE0}

%install
srcdir=$(find . -type d -name radxa-firmware-sc8280xp -print -quit)
test -n "$srcdir"

# The only licence statements Radxa's repository makes, shipped under names
# that say what they are, plus this package's own provenance notice. They are
# not presented as a licence from Qualcomm for the binaries.
for upstream_file in LICENSE debian/copyright; do
    if [ ! -f "$srcdir/../$upstream_file" ]; then
        echo "Radxa firmware archive has no $upstream_file" >&2
        exit 1
    fi
done
install -Dpm0644 "$srcdir/../LICENSE" \
    %{buildroot}%{_licensedir}/%{name}/radxa-firmware.LICENSE
install -Dpm0644 "$srcdir/../debian/copyright" \
    %{buildroot}%{_licensedir}/%{name}/radxa-firmware.copyright
install -Dpm0644 %{SOURCE2} %{buildroot}%{_licensedir}/%{name}/NOTICE

rm -f q8b-firmware.files
: > q8b-firmware.files

while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
        ''|\#*) continue ;;
    esac
    optional=0
    relpath=$line
    case "$relpath" in
        optional:*)
            optional=1
            relpath=${relpath#optional:}
            ;;
    esac
    src="$srcdir/$relpath"
    if [ ! -e "$src" ]; then
        if [ "$optional" -eq 1 ]; then
            echo "optional firmware not in archive, skipping: $relpath"
            continue
        fi
        echo "firmware path listed but missing from archive: $relpath" >&2
        exit 1
    fi
    case "$relpath" in
        lib/*)
            dest="%{buildroot}%{_prefix}/$relpath"
            packaged="%{_prefix}/$relpath"
            ;;
        usr/share/*)
            dest="%{buildroot}/$relpath"
            packaged="%{_datadir}/${relpath#usr/share/}"
            ;;
        *)
            dest="%{buildroot}/$relpath"
            packaged="/$relpath"
            ;;
    esac
    if [ -d "$src" ]; then
        install -d "$dest"
        cp -a "$src"/. "$dest"/
    else
        install -Dpm0644 "$src" "$dest"
    fi
    # Pass packaged paths as printf arguments. bash printf must not see
    # an RPM macro in the format string (percent-brace is not a conversion).
    printf '%%s\n' "$packaged" >> q8b-firmware.files
    # Own the board-specific parent directories so they do not stay behind
    # after removal. /usr/lib/firmware/qcom/sc8280xp and above belong to
    # Fedora's firmware packages.
    parent=$(dirname "$packaged")
    while :; do
        case "$parent" in
            %{_datadir}/qcom|%{_datadir}/qcom/*|%{_prefix}/lib/firmware/qcom/sc8280xp/?*)
                printf '%%%%dir %%s\n' "$parent" >> q8b-firmware.files
                parent=$(dirname "$parent")
                ;;
            *) break ;;
        esac
    done
done < %{SOURCE1}
sort -u -o q8b-firmware.files q8b-firmware.files

# The sound card driver loads its AudioReach topology as
# qcom/sc8280xp/<card name>-tplg.bin. Fedora's qcom-firmware ships the Q8B
# topology only in the board directory and, unlike for the other sc8280xp
# boards, without the link from that name, so the card failed to probe with
# "tplg firmware loading ... failed -2". The link names the .xz file Fedora
# ships; the kernel tries that suffix after the plain name.
ln -s radxa/dragon-q8b/%{q8b_tplg}.xz \
    %{buildroot}%{_prefix}/lib/firmware/qcom/sc8280xp/%{q8b_tplg}.xz

%files -f q8b-firmware.files
%{_prefix}/lib/firmware/qcom/sc8280xp/%{q8b_tplg}.xz
%dir %{_licensedir}/%{name}
%license %{_licensedir}/%{name}/NOTICE
%license %{_licensedir}/%{name}/radxa-firmware.LICENSE
%license %{_licensedir}/%{name}/radxa-firmware.copyright

%changelog
* Fri Dec 11 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.2.44-6
- Link qcom/sc8280xp/SC8280XP-Radxa-Dragon-Q8B-tplg.bin.xz to the topology
  Fedora's qcom-firmware installs in the board directory. The sound card
  asks for that name and did not probe without it.

* Fri Dec 11 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.2.44-5
- Take the version from the vendored archive's debian/changelog.
- Stop presenting the Radxa repository's GPL-3 text as the licence of the
  Qualcomm binaries: ship it and debian/copyright under their own names with
  a provenance notice, and tag the package
  LicenseRef-Radxa-Firmware-Unspecified instead of claiming "Redistributable".

* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.2.41-4
- Own the board-specific firmware and DSP parent directories.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.2.41-3
- Write firmware file lists with printf %%s so RPM macros are not format strings.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.2.41-2
- Install only Q8B firmware paths from config/firmware.files.

* Fri Aug 28 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.2.41-1
- Package Radxa SC8280XP and Dragon Q8B supplemental firmware.
