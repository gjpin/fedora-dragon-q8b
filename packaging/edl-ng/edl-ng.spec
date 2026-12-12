%global edl_ng_version 1.6.0
%{!?package_release:%global package_release 1}

%global debug_package %{nil}

Name:           edl-ng
Version:        %{edl_ng_version}
Release:        %{package_release}%{?dist}
Summary:        Tool for interacting with Qualcomm devices in Emergency Download (EDL) mode
# edl-ng and System.CommandLine are MIT, as is Vanara; LibUsbDotNet, shipped
# as a managed library next to them, is LGPL-3.0-or-later.
License:        MIT AND LGPL-3.0-or-later
URL:            https://github.com/strongtz/edl-ng
ExclusiveArch:  aarch64 x86_64

Source0:        edl-ng-%{version}.tar.gz
# Vendored NuGet packages for offline restore (generated from edl-ng deps.json)
Source1:        nuget-packages.tgz

BuildRequires:  dotnet-sdk-10.0
Requires:       dotnet-runtime-10.0
Requires:       libusb1
# Restored from the vendored NuGet archive and installed with the program.
Provides:       bundled(dotnet-LibUsbDotNet) = 3.0.167~alpha
Provides:       bundled(dotnet-System.CommandLine) = 2.0.0~beta4.22272.1
Provides:       bundled(dotnet-Vanara.PInvoke.Kernel32) = 4.2.1

%description
edl-ng is a cross-platform tool for interacting with Qualcomm devices in
Emergency Download (EDL) mode. It supports both Sahara and Firehose protocols
for tasks such as uploading programmers, managing partitions, reading and
writing raw sectors, flashing rawprogram XML files, and collecting ramdumps.

This package is built from source with the .NET 10 SDK. NuGet dependencies are
restored from the vendored package archive included in the SRPM for
offline/mock builds. The upstream project targets .NET 9.0 and is built against
.NET 10 for Fedora packaging.

%prep
%autosetup -n %{name}-%{version} -a 1

# Build with .NET 10 SDK on Fedora
sed -i 's|<TargetFramework>net9.0</TargetFramework>|<TargetFramework>net10.0</TargetFramework>|g' \
    Directory.Build.props QCEDL.CLI/QCEDL.CLI.csproj
sed -i 's|<RuntimeIdentifiers>.*</RuntimeIdentifiers>|<RuntimeIdentifiers></RuntimeIdentifiers>|g' \
    QCEDL.CLI/QCEDL.CLI.csproj

cat > NuGet.config <<'NUGET'
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
    <add key="vendored" value="./nuget-packages" />
NUGET
for d in /usr/lib64/dotnet/library-packs /usr/lib/dotnet/library-packs; do
    if [ -d "$d" ]; then
        printf '    <add key="%s" value="%s" />\n' "$(basename "$(dirname "$d")")" "$d" >> NuGet.config
    fi
done
cat >> NuGet.config <<'NUGET'
  </packageSources>
</configuration>
NUGET

%build
set -euo pipefail
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1
export DOTNET_NOLOGO=1
export DOTNET_NUGET_SIGNATURE_VERIFICATION=false
export RestoreDisableParallel=true

dotnet publish QCEDL.CLI/QCEDL.CLI.csproj \
    --configuration Release \
    --no-self-contained \
    --output publish \
    -p:PublishAot=false \
    -p:PublishSingleFile=false \
    -p:PublishTrimmed=false \
    -p:DebugType=None \
    -p:DebugSymbols=false \
    -p:TreatWarningsAsErrors=false \
    -p:EnforceCodeStyleInBuild=false \
    -p:ContinuousIntegrationBuild=true

%install
install -d %{buildroot}%{_libdir}/%{name}
cp -a publish/. %{buildroot}%{_libdir}/%{name}/
# LibUsbDotNet's package carries prebuilt libusb for Windows and macOS only.
# On Linux it loads the system libusb (Requires: libusb1), so none of them is
# used and no third-party native binary is shipped.
rm -rf %{buildroot}%{_libdir}/%{name}/runtimes
# NuGet packages are zip files without Unix permissions.
find %{buildroot}%{_libdir}/%{name} -type f ! -name %{name} -exec chmod 0644 {} +
chmod 0755 %{buildroot}%{_libdir}/%{name}/%{name}

install -d %{buildroot}%{_bindir}
ln -s %{_libdir}/%{name}/%{name} %{buildroot}%{_bindir}/%{name}

%check
test "$(./publish/%{name} --version)" = "%{version}"
# The direct-access backend the Dragon Q8B updater uses: write a block to an
# image file standing in for the SPI NOR and read it back.
head -c 8192 /dev/urandom > check-data.bin
./publish/%{name} --hostdev-as-target "$PWD/check-nor.img" --img-size 1M write-sector 3 check-data.bin
cmp -n 8192 -i 0:12288 check-data.bin check-nor.img
test "$(stat -c %%s check-nor.img)" -eq 1048576

%files
%license LICENSE
%doc README.md
%{_bindir}/%{name}
%{_libdir}/%{name}/

%changelog
* Sat Dec 12 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 1.6.0-2
- Do not ship LibUsbDotNet's prebuilt libusb for Windows and macOS.
- Name LibUsbDotNet's LGPL-3.0-or-later in the licence tag and declare the
  bundled .NET libraries.
- Check the built program and its direct-access backend at build time.

* Fri Dec 11 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 1.6.0-1
- Package edl-ng from source with vendored NuGet packages for Fedora builds.
