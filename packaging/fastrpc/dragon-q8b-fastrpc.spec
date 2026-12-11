%{!?package_release:%global package_release 1}

Name:           dragon-q8b-fastrpc
# Must stay above 1.0.6, the version of the old fastrpc.spec subpackage.
Version:        1.2.0
Release:        %{package_release}%{?dist}
Summary:        Dragon Q8B board configuration for Fedora's FastRPC runtime
License:        MIT
URL:            https://github.com/gjpin/fedora-dragon-q8b
BuildArch:      noarch

Source0:        dragon-q8b.yaml

# The runtime, listener daemons, udev rules, and fastrpc group come from
# Fedora's fastrpc packages; this project no longer rebuilds them.
Requires:       fastrpc
Requires:       fastrpc-services
Requires:       dragon-q8b-firmware

%description
Tells Fedora's FastRPC runtime (fastrpc and fastrpc-services) where the Radxa
Dragon Q8B DSP shells and libraries from dragon-q8b-firmware are. Fedora's
fastrpc looks boards up by device-tree model in
/usr/share/hexagon-dsp/conf.d/*.yaml, so the entry works for the adsprpcd and
cdsprpcd services as well as for programs started from a shell, and each DSP
gets its own directory. No ADSP_LIBRARY_PATH or DSP_LIBRARY_PATH is needed.

%prep

%build

%install
install -Dpm0644 %{SOURCE0} %{buildroot}%{_datadir}/hexagon-dsp/conf.d/dragon-q8b.yaml
# Fedora's fastrpc resolves DSP_LIBRARY_PATH below /usr/share/hexagon-dsp;
# dragon-q8b-firmware keeps Radxa's layout under /usr/share/qcom.
install -d %{buildroot}%{_datadir}/hexagon-dsp/sc8280xp/radxa
ln -s ../../../qcom/sc8280xp/radxa/dragon-q8b \
    %{buildroot}%{_datadir}/hexagon-dsp/sc8280xp/radxa/dragon-q8b

%post
# The daemons read the board configuration when they start.
if [ -d /run/systemd/system ]; then
    /usr/bin/systemctl try-restart adsprpcd.service adsprpcd_audiopd.service \
        cdsprpcd.service >/dev/null 2>&1 || :
fi

%files
%dir %{_datadir}/hexagon-dsp
%dir %{_datadir}/hexagon-dsp/conf.d
%{_datadir}/hexagon-dsp/conf.d/dragon-q8b.yaml
%dir %{_datadir}/hexagon-dsp/sc8280xp
%dir %{_datadir}/hexagon-dsp/sc8280xp/radxa
%{_datadir}/hexagon-dsp/sc8280xp/radxa/dragon-q8b

%changelog
* Fri Dec 11 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 1.2.0-1
- Register the board in /usr/share/hexagon-dsp/conf.d instead of exporting
  ADSP_LIBRARY_PATH/DSP_LIBRARY_PATH from /etc/profile.d. The profile script
  never reached the adsprpcd/cdsprpcd services, made every DSP search the
  CDSP directory first, and its DSP_LIBRARY_PATH hid the QNN skel directory.

* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 1.1.0-1
- Use Fedora's fastrpc and fastrpc-services instead of a COPR rebuild of
  FastRPC 1.0.6, which conflicted with Fedora's newer fastrpc on upgrade.
