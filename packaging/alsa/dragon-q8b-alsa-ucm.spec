# Placeholder. scripts/build-srpms.sh writes the pinned Radxa release tag
# (config/dragon-q8b.env) into this line.
%global alsa_ucm_version UNSET
%{!?package_release:%global package_release 1}
%{!?_unitdir:%global _unitdir %{_prefix}/lib/systemd/system}
%{!?_udevrulesdir:%global _udevrulesdir %{_prefix}/lib/udev/rules.d}
%global ucm_confd %{_datadir}/alsa/ucm2/conf.d/sc8280xp
%global ucm_profile RadxaComputerCo.Ltd.-RadxaDragonQ8B.conf

Name:           dragon-q8b-alsa-ucm
Version:        1.0.0
Release:        %{package_release}%{?dist}
Summary:        Radxa Dragon Q8B ALSA UCM overlay
License:        BSD-3-Clause
URL:            https://github.com/gjpin/fedora-dragon-q8b
BuildArch:      noarch
Requires:       alsa-ucm
Requires:       systemd
BuildRequires:  patch
BuildRequires:  tar
BuildRequires:  systemd-rpm-macros

Source0:        alsa-ucm-conf-%{alsa_ucm_version}.tar.gz
Source1:        RadxaComputerCo.Ltd.-RadxaDragonQ8B.conf
Source2:        dragon-q8b-ucm-link
Source3:        dragon-q8b-ucm-link.service
Source4:        85-dragon-q8b-ucm.rules

%description
Installs the Radxa Dragon Q8B Qualcomm SC8280XP UCM profiles next to
Fedora's alsa-ucm tree in /usr/share/alsa/ucm2, the only location alsa-lib
searches. Fedora's SoC sc8280xp.conf is not replaced; the board profile is
found through conf.d/sc8280xp/<sound card long name>.conf. That name comes
from the firmware's DMI strings, so the likely names are packaged and
dragon-q8b-ucm-link adds a symlink for the actual one when the sound card
registers.

%prep
%setup -q -n alsa-ucm-conf-%{alsa_ucm_version}
# Q8B profiles live as debian-quilt patches on top of the alsa-project submodule.
patch -p1 < debian/patches/radxa/0004-ucm2-Qualcomm-add-Radxa-Dragon-Q8B.patch
patch -p1 < debian/patches/radxa/0007-ucm2-Qualcomm-radxa-dragon-q8b-Use-the-CLS_AB_HIFI-w.patch

%install
ucm_root=src/ucm2/Qualcomm/sc8280xp
test -f "$ucm_root/Dragon-Q8B-HiFi.conf"
test -f "$ucm_root/Radxa-Dragon-Q8B.conf"
install -Dpm0644 "$ucm_root/Dragon-Q8B-HiFi.conf" \
    %{buildroot}%{_datadir}/alsa/ucm2/Qualcomm/sc8280xp/Dragon-Q8B-HiFi.conf
install -Dpm0644 "$ucm_root/Radxa-Dragon-Q8B.conf" \
    %{buildroot}%{_datadir}/alsa/ucm2/Qualcomm/sc8280xp/Radxa-Dragon-Q8B.conf
# conf.d lookup by sound card long name: <vendor>-<product>[-<version>][-<board>]
# with the DMI strings reduced to letters, digits, "." and "_". Radxa's own
# UCM matches board vendor "Radxa Computer Co., Ltd." or "Radxa Computer
# (Shenzhen) Co., Ltd." and product "Radxa Dragon Q8B"; without DMI the long
# name is the card name from the device tree.
install -Dpm0644 %{SOURCE1} %{buildroot}%{ucm_confd}/%{ucm_profile}
for alias in \
    RadxaComputerCo.Ltd.-RadxaDragonQ8B-1.0.conf \
    RadxaComputerShenzhenCo.Ltd.-RadxaDragonQ8B.conf \
    RadxaComputerShenzhenCo.Ltd.-RadxaDragonQ8B-1.0.conf \
    SC8280XP-Radxa-Dragon-Q8B.conf; do
    ln -s %{ucm_profile} "%{buildroot}%{ucm_confd}/$alias"
done
install -Dpm0755 %{SOURCE2} %{buildroot}%{_libexecdir}/dragon-q8b-ucm-link
install -Dpm0644 %{SOURCE3} %{buildroot}%{_unitdir}/dragon-q8b-ucm-link.service
install -Dpm0644 %{SOURCE4} %{buildroot}%{_udevrulesdir}/85-dragon-q8b-ucm.rules

%post
%udev_rules_update
# The card may already be registered (package installed on a running board).
%{_libexecdir}/dragon-q8b-ucm-link || :

%preun
if [ "$1" -eq 0 ]; then
    # Symlinks dragon-q8b-ucm-link created at runtime are not in the RPM
    # database; remove them. The packaged aliases are left for rpm.
    for link in %{ucm_confd}/*.conf; do
        [ -L "$link" ] || continue
        [ "$(readlink "$link")" = "%{ucm_profile}" ] || continue
        case "${link##*/}" in
            RadxaComputerCo.Ltd.-RadxaDragonQ8B-1.0.conf|\
            RadxaComputerShenzhenCo.Ltd.-RadxaDragonQ8B.conf|\
            RadxaComputerShenzhenCo.Ltd.-RadxaDragonQ8B-1.0.conf|\
            SC8280XP-Radxa-Dragon-Q8B.conf) ;;
            *) rm -f "$link" ;;
        esac
    done
fi

%postun
%udev_rules_update

%files
%license LICENSE
%{_datadir}/alsa/ucm2/Qualcomm/sc8280xp/Dragon-Q8B-HiFi.conf
%{_datadir}/alsa/ucm2/Qualcomm/sc8280xp/Radxa-Dragon-Q8B.conf
%{ucm_confd}/%{ucm_profile}
%{ucm_confd}/RadxaComputerCo.Ltd.-RadxaDragonQ8B-1.0.conf
%{ucm_confd}/RadxaComputerShenzhenCo.Ltd.-RadxaDragonQ8B.conf
%{ucm_confd}/RadxaComputerShenzhenCo.Ltd.-RadxaDragonQ8B-1.0.conf
%{ucm_confd}/SC8280XP-Radxa-Dragon-Q8B.conf
%{_libexecdir}/dragon-q8b-ucm-link
%{_unitdir}/dragon-q8b-ucm-link.service
%{_udevrulesdir}/85-dragon-q8b-ucm.rules

%changelog
* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 1.0.0-4
- Stop depending on one guessed DMI file name: ship the profile under the
  likely sound card long names and link it to the actual one at runtime.

* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 1.0.0-3
- Install under /usr/share/alsa/ucm2. alsa-lib never reads /etc/alsa/ucm2,
  so the previous layout left the board without an audio profile.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 1.0.0-2
- Vendor ALSA UCM from the Radxa git tag and install a conf.d DMI match.

* Fri Aug 28 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 1.0.0-1
- Add Radxa Dragon Q8B ALSA UCM overlay.
