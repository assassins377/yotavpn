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
Requires(pre):  shadow-utils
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
install -Dm0700 lib/yotavpn-tun "%{buildroot}%{_libexecdir}/yotavpn/yotavpn-tun"
rm "%{buildroot}%{_libdir}/yotavpn/lib/yotavpn-tun"
cp -a share/icons/. "%{buildroot}%{_datadir}/icons/"
ln -s "%{_libdir}/yotavpn/yotavpn" "%{buildroot}%{_bindir}/yotavpn"
sed 's|@YOTAVPN_DESKTOP_EXEC@|%{_bindir}/yotavpn|' "%{SOURCE1}" \
  > "%{buildroot}%{_datadir}/applications/io.yotavpn.yotavpn.desktop"
: > "%{_builddir}/yotavpn-daemon.files"
if [ -f yotavpnd ]; then
  rm -f "%{buildroot}%{_libdir}/yotavpn/yotavpnd"
  install -D -m 0755 yotavpnd "%{buildroot}%{_libexecdir}/yotavpn/yotavpnd"
  ln -s "%{_libexecdir}/yotavpn/yotavpnd" "%{buildroot}%{_bindir}/yotavpnd"
  echo '%attr(0755,root,root) %caps(cap_net_admin,cap_net_raw=ep) %{_libexecdir}/yotavpn/yotavpnd' >> "%{_builddir}/yotavpn-daemon.files"
  echo "%{_bindir}/yotavpnd" >> "%{_builddir}/yotavpn-daemon.files"
fi
if [ -f yotavpn.service ] && [ -f yotavpn.socket ]; then
  install -D -m 0644 yotavpn.service "%{buildroot}/usr/lib/systemd/user/yotavpn.service"
  install -D -m 0644 yotavpn.socket "%{buildroot}/usr/lib/systemd/user/yotavpn.socket"
  echo "/usr/lib/systemd/user/yotavpn.service" >> "%{_builddir}/yotavpn-daemon.files"
  echo "/usr/lib/systemd/user/yotavpn.socket" >> "%{_builddir}/yotavpn-daemon.files"
fi

%pre
getent group yotavpn >/dev/null || groupadd -r yotavpn

%files -f %{_builddir}/yotavpn-daemon.files
%license LICENSE
%{_bindir}/yotavpn
%{_libdir}/yotavpn
%dir %{_libexecdir}/yotavpn
%attr(0750,root,yotavpn) %caps(cap_net_admin=ep) %{_libexecdir}/yotavpn/yotavpn-tun
%{_datadir}/applications/io.yotavpn.yotavpn.desktop
%{_datadir}/icons/hicolor/*/apps/io.yotavpn.yotavpn.png
