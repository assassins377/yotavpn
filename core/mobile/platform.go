//go:build linux

package mobile

import (
	"context"
	"net/netip"
	"os"
	"strings"
	"sync"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/logger"
)

// platform implements adapter.PlatformInterface for Android without netlink.
type platform struct {
	p       Platform
	access  sync.Mutex
	nm      adapter.NetworkManager
	myTun   string
	myAddr  []netip.Addr
	monitor *defaultInterfaceMonitor
}

var _ adapter.PlatformInterface = (*platform)(nil)

func newPlatform(p Platform) *platform { return &platform{p: p} }

func (w *platform) networkManager() adapter.NetworkManager {
	w.access.Lock()
	defer w.access.Unlock()
	return w.nm
}

func (w *platform) setNetworkFlags(bool, bool) {}

func (w *platform) Initialize(nm adapter.NetworkManager) error {
	w.access.Lock()
	w.nm = nm
	w.access.Unlock()
	return nil
}

func (w *platform) UsePlatformAutoDetectInterfaceControl() bool { return true }
func (w *platform) AutoDetectInterfaceControl(fd int) error     { return w.p.Protect(int32(fd)) }

func (w *platform) UsePlatformInterface() bool { return true }
func (w *platform) OpenInterface(options *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
	if len(options.IncludeUID) > 0 || len(options.ExcludeUID) > 0 {
		return nil, os.ErrInvalid
	}
	t, err := w.openTun(options)
	if err != nil {
		return nil, err
	}
	w.access.Lock()
	w.myTun = options.Name
	w.myAddr = nil
	for _, pr := range append(append([]netip.Prefix{}, options.Inet4Address...), options.Inet6Address...) {
		w.myAddr = append(w.myAddr, pr.Addr())
	}
	w.access.Unlock()
	return t, nil
}
func (w *platform) ProcessPlatformOptions(option.TunPlatformOptions) error { return nil }

func (w *platform) UsePlatformDefaultInterfaceMonitor() bool { return true }
func (w *platform) CreateDefaultInterfaceMonitor(l logger.Logger) tun.DefaultInterfaceMonitor {
	m := &defaultInterfaceMonitor{w: w, logger: l}
	w.access.Lock()
	w.monitor = m
	w.access.Unlock()
	return m
}

func (w *platform) UsePlatformNetworkInterfaces() bool { return true }
func (w *platform) NetworkInterfaces() ([]adapter.NetworkInterface, error) {
	data, err := w.p.GetInterfaces()
	if err != nil {
		return nil, err
	}
	w.access.Lock()
	myTun := w.myTun
	w.access.Unlock()
	return parseInterfaces(data, myTun)
}

func (w *platform) UnderNetworkExtension() bool              { return false }
func (w *platform) UnderAppStore() bool                      { return false }
func (w *platform) NetworkExtensionIncludeAllNetworks() bool { return false }
func (w *platform) ClearDNSCache()                           {}
func (w *platform) RequestPermissionForWIFIState() error     { return nil }
func (w *platform) UsePlatformWIFIMonitor() bool             { return true }
func (w *platform) ReadWIFIState(context.Context) adapter.WIFIState {
	return adapter.WIFIState{}
}

// ownerLookupEnabled turns on per-connection owner lookup through Android
// (ConnectivityManager.getConnectionOwnerUid + PackageManager). It is needed
// only for per-app routing rules, which the app does not have yet. Every
// lookup is a Binder IPC (up to ~24 ms with many packages), done for each
// connection and DNS packet, so it is off. The helpers stay for future split
// tunneling.
const ownerLookupEnabled = false

// UsePlatformConnectionOwnerFinder stays true on purpose: sing-box on Android
// (needFindProcess is always set when a platform interface exists) would
// otherwise fall back to its own process searcher, which uses netlink
// sock_diag - forbidden for apps. FindConnectionOwner returns immediately
// instead of calling into the app while ownerLookupEnabled is false.
func (w *platform) UsePlatformConnectionOwnerFinder() bool { return true }
func (w *platform) FindConnectionOwner(r *adapter.FindConnectionOwnerRequest) (*adapter.ConnectionOwner, error) {
	if !ownerLookupEnabled {
		// UserId -1 = unknown: no Binder call, no "found ..." log line, no error.
		return &adapter.ConnectionOwner{UserId: -1}, nil
	}
	return w.lookupConnectionOwner(r)
}

func (w *platform) lookupConnectionOwner(r *adapter.FindConnectionOwnerRequest) (*adapter.ConnectionOwner, error) {
	uid, err := w.p.FindConnectionOwnerUid(r.IpProtocol, r.SourceAddress, r.SourcePort, r.DestinationAddress, r.DestinationPort)
	if err != nil {
		return nil, err
	}
	owner := &adapter.ConnectionOwner{UserId: uid}
	if names, err := w.p.PackageNameByUid(uid); err == nil && names != "" {
		for _, n := range strings.Split(names, "\n") {
			if n = strings.TrimSpace(n); n != "" {
				owner.AndroidPackageNames = append(owner.AndroidPackageNames, n)
			}
		}
	}
	return owner, nil
}

func (w *platform) UsePlatformNotification() bool                { return false }
func (w *platform) SendNotification(*adapter.Notification) error { return nil }
func (w *platform) CancelNotification(string, int32) error       { return nil }
func (w *platform) MyInterfaceAddress() []netip.Addr {
	w.access.Lock()
	defer w.access.Unlock()
	return w.myAddr
}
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
