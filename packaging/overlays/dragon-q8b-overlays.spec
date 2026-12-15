# Placeholder. scripts/build-srpms.sh writes the pinned Radxa overlays commit
# (config/dragon-q8b.env) into this line.
%global overlays_ref UNSET
%{!?package_release:%global package_release 1}
%{!?radxa_overlays_ref:%global radxa_overlays_ref %{overlays_ref}}

Name:           dragon-q8b-overlays
Version:        0.1.0
Release:        %{package_release}%{?dist}
Summary:        Radxa Dragon Q8B device-tree overlays
License:        BSD-3-Clause
URL:            https://github.com/gjpin/fedora-dragon-q8b
BuildArch:      noarch
BuildRequires:  dtc
BuildRequires:  gcc
BuildRequires:  kernel-devel
Requires:       dtc
Requires:       dragon-q8b-boot

Source0:        radxa-overlays-%{radxa_overlays_ref}.tar.gz
Source1:        overlays.list
Source2:        dragon-q8b-overlay
Source3:        overlays.conf
# Overlays written for this package (the local: entries of overlays.list).
Source10:       sc8280xp-radxa-dragon-q8b-no-ufs.dtso
Source11:       sc8280xp-radxa-dragon-q8b-usb-otg.dtso

%description
Device-tree overlays for the Dragon Q8B expansion headers and optional FPC
PCIe connector, one that turns the UFS slot off on boards without a UFS
module, and one that lets the USB-C ports act as USB devices. The base Q8B
device tree is shipped by the custom kernel; the kernel gate checks that
every overlay applies to it.
Enable overlays with dragon-q8b-overlay.

%prep
%setup -q -c -T
tar -xf %{SOURCE0}
cp %{SOURCE1} overlays.list
cp %{SOURCE10} .
cp %{SOURCE11} .

%build
overlay_dir=$(find . -type d -path '*/arch/arm64/boot/dts/qcom/overlays' -print -quit)
test -n "$overlay_dir"
mkdir -p built
dt_include=$(find /usr/src/kernels -type d -path '*/include/dt-bindings' -print -quit 2>/dev/null || :)
test -n "$dt_include"
dt_include=${dt_include%/dt-bindings}
while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
        ''|\#*) continue ;;
    esac
    name=$line
    src=
    case "$name" in
        local:*)
            name=${name#local:}
            src="./${name}.dtso"
            ;;
        *)
            src="$overlay_dir/${name}.dtso"
            ;;
    esac
    test -f "$src"
    cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp -I "$dt_include" \
        "$src" > "built/${name}.dts"
    dtc -@ -I dts -O dtb -o "built/${name}.dtbo" "built/${name}.dts"
done < overlays.list

%install
install -d %{buildroot}%{_datadir}/dragon-q8b/overlays
install -m0644 built/*.dtbo %{buildroot}%{_datadir}/dragon-q8b/overlays/
install -Dpm0755 %{SOURCE2} %{buildroot}%{_sbindir}/dragon-q8b-overlay
install -Dpm0644 %{SOURCE3} %{buildroot}%{_sysconfdir}/dragon-q8b/overlays.conf

cat > %{buildroot}%{_datadir}/dragon-q8b/overlays/README <<'EOF'
These overlays target compatible = "radxa,dragon-q8b".
Enable them with dragon-q8b-overlay (enable|disable|list), then reboot.
The kernel-install plugin merges enabled overlays into the Q8B DTB with
fdtoverlay. Do not enable mutually exclusive SPI/ENC28J60 and SPI/spidev
overlays on the same controller.

sc8280xp-radxa-dragon-q8b-no-ufs is for boards without a UFS module: it
disables the UFS controller and PHY. Without it the UFS probe fails on every
boot ("link startup failed"). Do not enable it when a UFS module is fitted.

sc8280xp-radxa-dragon-q8b-usb-otg sets both USB-C controllers to OTG with a
USB role switch. The role follows what is plugged in, as the ADSP's UCSI
reports it: a USB device when a host computer is attached, a host otherwise.
/sys/class/usb_role/a600000.usb-role-switch/role (first port) and
a800000.usb-role-switch/role (second port) show the role, and writing host or
device sets it until the next attach or detach on that port.
EOF

%files
%dir %{_sysconfdir}/dragon-q8b
%config(noreplace) %{_sysconfdir}/dragon-q8b/overlays.conf
%{_sbindir}/dragon-q8b-overlay
%dir %{_datadir}/dragon-q8b
%{_datadir}/dragon-q8b/overlays/

%changelog
* Tue Dec 15 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-11
- Add the sc8280xp-radxa-dragon-q8b-usb-otg overlay: both USB-C ports switch
  between USB host and device as UCSI reports what is attached, and stay
  hosts while nothing is.

* Tue Dec 15 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-10
- Correct what the no-ufs overlay is for: the second USB-C port failures came
  from a USB-C PHY restart, fixed in the Q8B kernel.

* Fri Dec 11 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-9
- Add the sc8280xp-radxa-dragon-q8b-no-ufs overlay for boards without a UFS
  module, where the failing UFS probe otherwise breaks the second USB-C port
  on most boots.

* Fri Dec 11 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-8
- dragon-q8b-overlay refuses a short name that matches several overlays
  instead of silently picking the first one.

* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-7
- Own /etc/dragon-q8b and /usr/share/dragon-q8b.

* Thu Dec 10 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-6
- Re-merge every kernel's DTB after restoring overlays.conf on a failed change.

* Tue Sep 01 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-5
- Remove obsolete pwm-fan overlay; active fan control is handled by ADSP firmware.

* Mon Aug 31 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-4
- Restore overlays.conf when a strict DTB refresh does not merge.
- Model the 6845B Q20 inversion and pulled-high idle/shutdown fail-safe intent.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-3
- Drive the 6845B fan from schematic GPIO119 via pwm-gpio.

* Sun Aug 30 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-2
- Compile overlays from config/overlays.list and add the 6845B pwm-fan overlay.

* Fri Aug 28 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 0.1.0-1
- Add Q8B expansion-header and FPC PCIe overlays.
