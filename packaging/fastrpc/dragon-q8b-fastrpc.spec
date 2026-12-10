%{!?package_release:%global package_release 1}

Name:           dragon-q8b-fastrpc
# Must stay above 1.0.6, the version of the old fastrpc.spec subpackage.
Version:        1.1.0
Release:        %{package_release}%{?dist}
Summary:        Dragon Q8B DSP search paths for Fedora's FastRPC runtime
License:        MIT
URL:            https://github.com/gjpin/fedora-dragon-q8b
BuildArch:      noarch

Source0:        dragon-q8b-fastrpc.sh

# The runtime, listener daemons, udev rules, and fastrpc group come from
# Fedora's fastrpc packages; this project no longer rebuilds them.
Requires:       fastrpc
Requires:       fastrpc-services
Requires:       dragon-q8b-firmware

%description
Board-specific ADSP_LIBRARY_PATH / DSP_LIBRARY_PATH for the Radxa Dragon Q8B
DSP libraries shipped by dragon-q8b-firmware. The FastRPC runtime itself is
Fedora's fastrpc and fastrpc-services.

%prep

%build

%install
install -Dpm0644 %{SOURCE0} %{buildroot}%{_sysconfdir}/profile.d/dragon-q8b-fastrpc.sh

%files
%config(noreplace) %{_sysconfdir}/profile.d/dragon-q8b-fastrpc.sh

%changelog
* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 1.1.0-1
- Use Fedora's fastrpc and fastrpc-services instead of a COPR rebuild of
  FastRPC 1.0.6, which conflicted with Fedora's newer fastrpc on upgrade.
