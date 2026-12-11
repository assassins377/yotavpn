// Package mobile is the gomobile-bindable Android API of the Yotavpn core.
//
// Build: make android  (gomobile bind -target=android -javapkg=io.yotavpn.core)
// Kotlin then sees io.yotavpn.core.mobile.Mobile and the Platform interface.
//
// Android (non-root) forbids netlink sockets for apps, so everything that
// sing-box would normally learn via netlink is provided by the app through
// Platform, mirroring sing-box's own experimental/libbox used by the official
// sing-box-for-android client:
//
//   - default interface changes: ConnectivityManager network callback
//     -> InterfaceListener.UpdateDefaultInterface
//   - interface list: GetInterfaces (ConnectivityManager + java.net.NetworkInterface)
//   - socket protection: Protect -> VpnService.protect
//   - TUN: OpenTun -> VpnService.Builder (routes/addresses set by Android, not netlink)
//   - "local" DNS: LookupHost on the underlying (non-VPN) network,
//     because /etc/resolv.conf does not exist on Android
//   - connection owner: ConnectivityManager.getConnectionOwnerUid (Android 10+)
package mobile
