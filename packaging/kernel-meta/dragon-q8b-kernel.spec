# Placeholders. scripts/build-srpms.sh writes the version and release of the
# kernel prepared in the same run into these two lines and fails without it.
%global kernel_need_version 0
%global kernel_need_release 0
%{!?package_release:%global package_release 1}

Name:           dragon-q8b-kernel
Version:        0.1.0
Release:        %{package_release}%{?dist}
Summary:        Fedora kernel dependency for Radxa Dragon Q8B
License:        MIT
URL:            https://github.com/gjpin/fedora-dragon-q8b
BuildArch:      noarch

Requires:       kernel-core%{?_isa} = %{kernel_need_version}-%{kernel_need_release}
Requires:       kernel-modules-core%{?_isa} = %{kernel_need_version}-%{kernel_need_release}
Requires:       kernel-modules%{?_isa} = %{kernel_need_version}-%{kernel_need_release}
Recommends:     kernel-devel%{?_isa} = %{kernel_need_version}-%{kernel_need_release}

Source0:        dragon-q8b-kernel.protected

%description
Pins the Dragon Q8B support bundle to the matching Fedora kernel rebuild while
leaving older stock and custom kernels installed for rollback.

It is also listed in /etc/dnf/protected.d. dnf keeps only installonly_limit
kernels and never removes the running one, so while the board runs a stock
kernel a routine "dnf upgrade" could otherwise push the Q8B kernel out of
that limit and remove it together with this package and the whole support
bundle. With the protection dnf refuses that transaction instead.

%prep

%build

%install
install -Dpm0644 %{SOURCE0} %{buildroot}%{_sysconfdir}/dnf/protected.d/dragon-q8b-kernel.conf

%files
%config(noreplace) %{_sysconfdir}/dnf/protected.d/dragon-q8b-kernel.conf

%changelog
* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-4
- Protect this package in dnf so the kernel retention limit cannot silently
  remove the Q8B kernel and the support bundle while a stock kernel is running.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-3
- Require a prepared kernel.spec so standalone meta builds cannot pin a stale NVR.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-2
- Recommend kernel-devel at the pinned NVR instead of requiring it.

* Fri Aug 28 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-1
- Add exact custom-kernel dependency meta-package.
