// Package mobile is the gomobile-bindable Android API of the Yotavpn core.
//
// Build: make android  (gomobile bind -target=android -javapkg=io.yotavpn.core)
// Kotlin then sees io.yotavpn.core.mobile.Mobile and the Platform interface.
//
// Reference implementation of a complete platform layer is sing-box's own
// libbox (experimental/libbox, built by cmd/internal/build_libbox). This
// package is intentionally much smaller: VpnService builds the TUN from the
// options JSON and protects sockets; everything else uses sing-box defaults.
package mobile
