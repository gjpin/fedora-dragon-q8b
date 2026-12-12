%{!?package_release:%global package_release 1}
%{!?_presetdir:%global _presetdir %{_prefix}/lib/systemd/system-preset}
%{!?_udevrulesdir:%global _udevrulesdir %{_prefix}/lib/udev/rules.d}

Name:           dragon-q8b-boot
Version:        0.1.0
Release:        %{package_release}%{?dist}
Summary:        Fedora boot and initramfs integration for Radxa Dragon Q8B
License:        MIT
URL:            https://github.com/gjpin/fedora-dragon-q8b
BuildArch:      noarch
Requires:       dracut
Requires:       dtc
Requires:       systemd
Requires:       grubby
BuildRequires:  systemd-rpm-macros
Requires(post): systemd
Requires(preun): systemd
Requires(postun): systemd

Source0:        dragon-q8b-bt-address
Source1:        dragon-q8b-bt.conf
Source2:        40-dragon-q8b.conf
Source3:        dragon-q8b-refresh-boot
Source4:        dragon-q8b-bt.service
Source5:        dragon-q8b-thermal
Source6:        dragon-q8b-thermal.conf
Source7:        50-dragon-q8b.install
Source8:        91-dragon-q8b.install
Source9:        cmdline.tokens
Source10:       dragon-q8b-thermal.service
Source11:       85-dragon-q8b-thermal.rules
Source12:       50-dragon-q8b.preset
Source13:       dragon-q8b-cmdline
Source14:       96-dragon-q8b.install

%description
Installs Dragon Q8B kernel-install hooks, append-only kernel command-line
tokens, Qualcomm firmware initramfs policy, Bluetooth address setup, and
thermal governor configuration. Kernel packages rebuild initramfs; this RPM
does not call dracut.

%prep

%build

%install
install -Dpm0755 %{SOURCE0} %{buildroot}%{_libexecdir}/dragon-q8b-bt-address
install -Dpm0644 %{SOURCE1} %{buildroot}%{_sysconfdir}/dragon-q8b/bluetooth.conf
install -Dpm0644 %{SOURCE2} %{buildroot}%{_sysconfdir}/dracut.conf.d/40-dragon-q8b.conf
install -Dpm0755 %{SOURCE3} %{buildroot}%{_libexecdir}/dragon-q8b-refresh-boot
install -Dpm0644 %{SOURCE4} %{buildroot}%{_unitdir}/dragon-q8b-bt.service
install -Dpm0755 %{SOURCE5} %{buildroot}%{_libexecdir}/dragon-q8b-thermal
install -d %{buildroot}%{_bindir}
ln -s ../libexec/dragon-q8b-thermal %{buildroot}%{_bindir}/dragon-q8b-thermal
install -Dpm0644 %{SOURCE6} %{buildroot}%{_sysconfdir}/dragon-q8b/thermal.conf
install -Dpm0755 %{SOURCE7} %{buildroot}%{_prefix}/lib/kernel/install.d/50-dragon-q8b.install
install -Dpm0755 %{SOURCE8} %{buildroot}%{_prefix}/lib/kernel/install.d/91-dragon-q8b.install
install -Dpm0644 %{SOURCE9} %{buildroot}%{_prefix}/lib/dragon-q8b/cmdline.tokens
install -Dpm0644 %{SOURCE10} %{buildroot}%{_unitdir}/dragon-q8b-thermal.service
install -Dpm0644 %{SOURCE11} %{buildroot}%{_udevrulesdir}/85-dragon-q8b-thermal.rules
install -Dpm0644 %{SOURCE12} %{buildroot}%{_presetdir}/50-dragon-q8b.preset
install -Dpm0755 %{SOURCE13} %{buildroot}%{_libexecdir}/dragon-q8b-cmdline
install -Dpm0755 %{SOURCE14} %{buildroot}%{_prefix}/lib/kernel/install.d/96-dragon-q8b.install
install -d %{buildroot}%{_sharedstatedir}/dragon-q8b

%post
%systemd_post dragon-q8b-bt.service dragon-q8b-thermal.service
%udev_rules_update
if [ -x %{_libexecdir}/dragon-q8b-cmdline ]; then
    %{_libexecdir}/dragon-q8b-cmdline apply || :
fi
if [ -x %{_libexecdir}/dragon-q8b-refresh-boot ]; then
    %{_libexecdir}/dragon-q8b-refresh-boot --best-effort || :
fi

%preun
%systemd_preun dragon-q8b-bt.service dragon-q8b-thermal.service
if [ "$1" -eq 0 ] && [ -x %{_libexecdir}/dragon-q8b-cmdline ]; then
    %{_libexecdir}/dragon-q8b-cmdline remove || :
fi

%postun
%systemd_postun_with_restart dragon-q8b-bt.service dragon-q8b-thermal.service
%udev_rules_update

%files
%dir %{_sysconfdir}/dragon-q8b
%config(noreplace) %{_sysconfdir}/dragon-q8b/bluetooth.conf
%config(noreplace) %{_sysconfdir}/dragon-q8b/thermal.conf
%config(noreplace) %{_sysconfdir}/dracut.conf.d/40-dragon-q8b.conf
%{_bindir}/dragon-q8b-thermal
%{_unitdir}/dragon-q8b-bt.service
%{_unitdir}/dragon-q8b-thermal.service
%{_libexecdir}/dragon-q8b-bt-address
%{_libexecdir}/dragon-q8b-refresh-boot
%{_libexecdir}/dragon-q8b-thermal
%{_libexecdir}/dragon-q8b-cmdline
%{_prefix}/lib/kernel/install.d/50-dragon-q8b.install
%{_prefix}/lib/kernel/install.d/91-dragon-q8b.install
%{_prefix}/lib/kernel/install.d/96-dragon-q8b.install
%dir %{_prefix}/lib/dragon-q8b
%{_prefix}/lib/dragon-q8b/cmdline.tokens
%{_udevrulesdir}/85-dragon-q8b-thermal.rules
# Tokens dragon-q8b-cmdline added and may therefore remove again.
%dir %{_sharedstatedir}/dragon-q8b
%ghost %attr(0644,root,root) %{_sharedstatedir}/dragon-q8b/cmdline-owned
%{_presetdir}/50-dragon-q8b.preset

%changelog
* Fri Dec 11 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-8
- Put the BLS devicetree line right after initrd. Fedora's GRUB stops reading
  an entry at its first blank line, and the line used to be appended below the
  blank line kernel-install leaves, so every Q8B kernel booted the firmware's
  built-in device tree.
- Mark the installed Q8B DTB with /chosen/radxa,dtb-fixup-applied so Radxa's
  UEFI Device Tree Auto Fixup leaves it alone instead of adding the x13s
  compatible, shrinking the PCIe windows and deleting the QPS615 Ethernet nodes.

* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-7
- Move the default-boot-entry guard to 96-dragon-q8b.install. Fedora's
  95-set-boot-entry.install is what makes a new kernel the default, so the
  guard never fired from the 91 plugin. It now restores the previous default
  only when that was a Q8B kernel.
- Keep board cmdline tokens in GRUB_CMDLINE_LINUX as well, so grub2-mkconfig
  no longer strips them from every boot entry.
- Force the real UFS platform module (ufshcd_pltfrm) into the initramfs; the
  unknown name ufshcd_platform also kept sdhci_msm from being forced.
- Write the BLS devicetree path with the same prefix as the entry's linux
  path, so it also resolves when /boot is not a separate partition.
- Default to the step_wise thermal governor, the one Fedora kernels provide,
  drop the tmpfiles rule that wrote the missing power_allocator governor at
  every boot, and apply the configured governor to late thermal zones.
- Set a Bluetooth address only on controllers that have none.
- Own /etc/dragon-q8b, /usr/lib/dragon-q8b and /var/lib/dragon-q8b.

* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-6
- Keep a kernel with the Q8B DTB as the default boot entry when a stock Fedora
  kernel (no Q8B DTB) is installed; stock kernels remain as fallback entries.
- Merge overlays into a temp file and rename it into place; a failed strict
  merge no longer deletes the DTB a boot entry points at.
- Edit BLS entries directly instead of grubby, which created
  /etc/kernel/cmdline and rewrote /etc/default/grub.
- Include Fedora's compressed (.xz) firmware names in the initramfs list.

* Tue Sep 01 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-5
- Clean up thermal management to reflect autonomous ADSP firmware fan control.

* Mon Aug 31 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-4
- Rewrite /etc/kernel/cmdline atomically and remove only tokens this package added.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-3
- Append clk_ignore_unused with grubby/BLS instead of a cmdline.d drop-in.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-2
- Replace posttrans dracut with kernel-install, cmdline.d, and thermal oneshot.

* Fri Aug 28 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-1
- Initial Fedora boot and initramfs integration with thermal management.
