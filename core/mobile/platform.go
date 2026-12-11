//go:build !windows

package mobile

import (
	"context"
	"net/netip"
	"os"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/logger"
)

// platform is a minimal adapter.PlatformInterface for Android.
//
// TODO(android): sing-tun's netlink-based default interface monitor is
// restricted on Android 11+. For production, implement
// UsePlatformDefaultInterfaceMonitor/CreateDefaultInterfaceMonitor and
// NetworkInterfaces via ConnectivityManager callbacks, exactly like
// sing-box experimental/libbox (service.go, monitor.go) does.
type platform struct {
	p      Platform
	myAddr []netip.Addr
}

var _ adapter.PlatformInterface = (*platform)(nil)

func newPlatform(p Platform) *platform { return &platform{p: p} }

func (w *platform) Initialize(adapter.NetworkManager) error     { return nil }
func (w *platform) UsePlatformAutoDetectInterfaceControl() bool { return true }
func (w *platform) AutoDetectInterfaceControl(fd int) error     { return w.p.Protect(int32(fd)) }
func (w *platform) UsePlatformInterface() bool                  { return true }
func (w *platform) OpenInterface(options *tun.Options, po option.TunPlatformOptions) (tun.Tun, error) {
	t, err := openTun(w.p, options, po)
	if err == nil {
		w.myAddr = nil
		for _, pr := range append(append([]netip.Prefix{}, options.Inet4Address...), options.Inet6Address...) {
			w.myAddr = append(w.myAddr, pr.Addr())
		}
	}
	return t, err
}
func (w *platform) ProcessPlatformOptions(option.TunPlatformOptions) error { return nil }
func (w *platform) UsePlatformDefaultInterfaceMonitor() bool               { return false }
func (w *platform) CreateDefaultInterfaceMonitor(logger.Logger) tun.DefaultInterfaceMonitor {
	return nil
}
func (w *platform) UsePlatformNetworkInterfaces() bool { return false }
func (w *platform) NetworkInterfaces() ([]adapter.NetworkInterface, error) {
	return nil, os.ErrInvalid
}
func (w *platform) UnderNetworkExtension() bool              { return false }
func (w *platform) UnderAppStore() bool                      { return false }
func (w *platform) NetworkExtensionIncludeAllNetworks() bool { return false }
func (w *platform) ClearDNSCache()                           {}
func (w *platform) RequestPermissionForWIFIState() error     { return nil }
func (w *platform) UsePlatformWIFIMonitor() bool             { return false }
func (w *platform) ReadWIFIState(context.Context) adapter.WIFIState {
	return adapter.WIFIState{}
}
func (w *platform) UsePlatformConnectionOwnerFinder() bool { return false }
func (w *platform) FindConnectionOwner(*adapter.FindConnectionOwnerRequest) (*adapter.ConnectionOwner, error) {
	return nil, os.ErrInvalid
}
func (w *platform) UsePlatformNotification() bool                             { return false }
func (w *platform) SendNotification(*adapter.Notification) error              { return nil }
func (w *platform) CancelNotification(string, int32) error                    { return nil }
func (w *platform) MyInterfaceAddress() []netip.Addr                          { return w.myAddr }
func (w *platform) UsePlatformNeighborResolver() bool                         { return false }
func (w *platform) StartNeighborMonitor(adapter.NeighborUpdateListener) error { return os.ErrInvalid }
func (w *platform) CloseNeighborMonitor(adapter.NeighborUpdateListener) error { return nil }
func (w *platform) UsePlatformShell() bool                                    { return false }
func (w *platform) CheckPlatformShell() error                                 { return os.ErrInvalid }
func (w *platform) OpenShellSession(*adapter.PlatformUser, string, []string, string, int32, int32) (adapter.ShellSession, error) {
	return nil, os.ErrInvalid
}
func (w *platform) LookupUser(string) (*adapter.PlatformUser, error) { return nil, os.ErrInvalid }
func (w *platform) LookupSFTPServer() (string, error)                { return "", os.ErrInvalid }
func (w *platform) ReadSystemSSHHostKey() ([]byte, error)            { return nil, os.ErrInvalid }
func (w *platform) TailscaleHostname() string                        { return "" }
func (w *platform) UsePlatformBridge() bool                          { return false }
func (w *platform) CreateBridge(adapter.BridgeOptions) (adapter.BridgeSession, error) {
	return nil, os.ErrInvalid
}
