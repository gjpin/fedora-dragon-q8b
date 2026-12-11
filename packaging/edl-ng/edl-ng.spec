%global edl_ng_version 1.6.0
%{!?package_release:%global package_release 1}

%global debug_package %{nil}

Name:           edl-ng
Version:        %{edl_ng_version}
Release:        %{package_release}%{?dist}
Summary:        Tool for interacting with Qualcomm devices in Emergency Download (EDL) mode
License:        MIT
URL:            https://github.com/strongtz/edl-ng
ExclusiveArch:  aarch64 x86_64

Source0:        edl-ng-%{version}.tar.gz
# Vendored NuGet packages for offline restore (generated from edl-ng deps.json)
Source1:        nuget-packages.tgz

BuildRequires:  dotnet-sdk-10.0
Requires:       dotnet-runtime-10.0
Requires:       libusb1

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

install -d %{buildroot}%{_bindir}
ln -s %{_libdir}/%{name}/%{name} %{buildroot}%{_bindir}/%{name}

%files
%license LICENSE
%doc README.md
%{_bindir}/%{name}
%{_libdir}/%{name}/

%changelog
* Fri Dec 11 2026 Dragon Q8B Maintainers <maintainers@example.invalid> - 1.6.0-1
- Package edl-ng from source with vendored NuGet packages for Fedora builds.
