%global debug_package %{nil}
%global __os_install_post %{nil}

Name:           yotavpn
Version:        %{yotavpn_version}
Release:        1%{?dist}
Summary:        Cross-platform VPN client based on sing-box
License:        GPL-3.0-only
URL:            https://github.com/assassins377/yotavpn
Source0:        yotavpn-%{version}-linux-x64.tar.gz
Source1:        io.yotavpn.yotavpn.desktop.in
Source2:        LICENSE
BuildArch:      x86_64
AutoReqProv:    no
Requires:       glibc >= 2.39, gtk3, libsecret, libstdc++, xz-libs
Requires:       libglvnd-egl, libglvnd-gles, libglvnd-glx, gsettings-desktop-schemas
Recommends:     gnome-keyring

%description
YotaVPN is a VPN client with a Flutter interface and a built-in sing-box core.

%prep
%autosetup -n yotavpn
cp "%{SOURCE2}" LICENSE

%install
install -d "%{buildroot}%{_libdir}/yotavpn" "%{buildroot}%{_bindir}" \
  "%{buildroot}%{_datadir}/applications" "%{buildroot}%{_datadir}/icons"
cp -a . "%{buildroot}%{_libdir}/yotavpn/"
cp -a share/icons/. "%{buildroot}%{_datadir}/icons/"
ln -s "%{_libdir}/yotavpn/yotavpn" "%{buildroot}%{_bindir}/yotavpn"
sed 's|@YOTAVPN_DESKTOP_EXEC@|%{_bindir}/yotavpn|' "%{SOURCE1}" \
  > "%{buildroot}%{_datadir}/applications/io.yotavpn.yotavpn.desktop"

%files
%license LICENSE
%{_bindir}/yotavpn
%{_libdir}/yotavpn
%{_datadir}/applications/io.yotavpn.yotavpn.desktop
%{_datadir}/icons/hicolor/*/apps/io.yotavpn.yotavpn.png
