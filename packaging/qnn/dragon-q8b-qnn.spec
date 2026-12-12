%{!?package_release:%global package_release 1}
%{!?_unitdir:%global _unitdir %{_prefix}/lib/systemd/system}

Name:           dragon-q8b-qnn
Version:        0.4.0
Release:        %{package_release}%{?dist}
Summary:        Qualcomm QAIRT/QNN installer and validator for Radxa Dragon Q8B
License:        MIT
URL:            https://github.com/gjpin/fedora-dragon-q8b
BuildArch:      noarch
BuildRequires:  systemd-rpm-macros
Requires:       bash
Requires:       coreutils
Requires:       curl
Requires:       glibc
Requires:       unzip
Requires:       util-linux
Requires:       systemd
# 1.2.0 registers the board's DSP directories with FastRPC; this package no
# longer puts them in ADSP_LIBRARY_PATH itself.
Requires:       dragon-q8b-fastrpc >= 1.2.0
Requires:       dragon-q8b-firmware
Requires(post): systemd
Requires(preun): systemd
Requires(postun): systemd

Source0:        dragon-q8b-qnn-sync
Source1:        dragon-q8b-qnn.sh
Source2:        dragon-q8b-qnn.conf
Source4:        dragon-q8b-qnn-local.conf
Source5:        dragon-q8b-qnn-upgrade.service

%description
Provides Fedora integration that downloads the official Qualcomm AI Runtime
(QAIRT/QNN) Community Edition directly from Qualcomm after explicit license
acceptance, verifies its pinned checksum, installs the SC8280XP HTP v68 runtime,
and validates NPU access. The proprietary SDK is not contained in this RPM.
Packaged pins follow Qualcomm Software Center; after the first license accept,
later pin updates install silently when LICENSE.pdf is unchanged.

%prep

%build

%install
install -Dpm0755 %{SOURCE0} %{buildroot}%{_libexecdir}/dragon-q8b-qnn-sync
install -d %{buildroot}%{_bindir}
ln -s ../libexec/dragon-q8b-qnn-sync %{buildroot}%{_bindir}/dragon-q8b-qnn
install -Dpm0644 %{SOURCE1} %{buildroot}%{_sysconfdir}/profile.d/dragon-q8b-qnn.sh
install -Dpm0644 %{SOURCE2} %{buildroot}%{_prefix}/lib/dragon-q8b/qnn.conf
install -Dpm0644 %{SOURCE4} %{buildroot}%{_sysconfdir}/dragon-q8b/qnn.conf
install -Dpm0644 %{SOURCE5} %{buildroot}%{_unitdir}/dragon-q8b-qnn-upgrade.service

%post
%systemd_post dragon-q8b-qnn-upgrade.service
if [ "$1" -ge 1 ] && [ -e /var/lib/dragon-q8b-qnn/accepted-license-sha256 ]; then
    /usr/bin/systemctl start --no-block dragon-q8b-qnn-upgrade.service >/dev/null 2>&1 || :
fi

%posttrans
# Earlier releases put the SDK's library directory on the system-wide library
# path with /etc/ld.so.conf.d/dragon-q8b-qnn.conf. The file is gone from the
# package; drop its entries from the linker cache as well.
/usr/sbin/ldconfig >/dev/null 2>&1 || :

%preun
%systemd_preun dragon-q8b-qnn-upgrade.service

%postun
%systemd_postun dragon-q8b-qnn-upgrade.service

%files
%dir %{_prefix}/lib/dragon-q8b
%{_prefix}/lib/dragon-q8b/qnn.conf
%dir %{_sysconfdir}/dragon-q8b
%config(noreplace) %{_sysconfdir}/dragon-q8b/qnn.conf
%config %{_sysconfdir}/profile.d/dragon-q8b-qnn.sh
%{_bindir}/dragon-q8b-qnn
%{_libexecdir}/dragon-q8b-qnn-sync
%{_unitdir}/dragon-q8b-qnn-upgrade.service

%changelog
* Fri Dec 11 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.4.0-1
- Stop adding the SDK's library directory to the system-wide library path;
  "dragon-q8b-qnn exec PROGRAM" sets it for SDK programs only.
- Add the QNN skel directory to DSP_LIBRARY_PATH as well when that variable
  is set, because FastRPC then ignores ADSP_LIBRARY_PATH.
- Retry the background SDK refresh when the download fails.

* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.3.0-2
- Serialize installs with a lock, remove superseded SDK releases after a new
  one is active, and write the ld.so drop-in atomically.
- Mark the files under /etc as config and own /etc/dragon-q8b.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.3.0-1
- Follow Software Center Community Edition pins; silent refresh after first license accept.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.2.0-1
- Install the pinned official QAIRT SDK after explicit license acceptance.

* Sat Aug 29 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-1
- Initial QNN runtime synchronization service and timer.
