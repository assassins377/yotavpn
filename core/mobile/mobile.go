//go:build linux

package mobile

import (
	"context"
	"encoding/json"
	"net/netip"
	"os"
	"path/filepath"
	"syscall"

	"github.com/assassins377/yotavpn/core/yotacore"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	E "github.com/sagernet/sing/common/exceptions"
	"github.com/sagernet/sing/service"
)

// Platform is implemented in Kotlin by YotaVpnService.
type Platform interface {
	// OpenTun receives TunConfig as JSON, builds the interface with
	// VpnService.Builder and returns its file descriptor.
	OpenTun(configJSON string) (int32, error)
	// Protect must call VpnService.protect(fd) so core sockets bypass the tunnel.
	Protect(fd int32) error
	// WriteLog forwards sing-box log lines to the app.
	WriteLog(level string, message string)
	// StartDefaultInterfaceMonitor registers a ConnectivityManager default
	// network callback and reports every change to listener (synchronously
	// once before returning if a network is available).
	StartDefaultInterfaceMonitor(listener *InterfaceListener) error
	CloseDefaultInterfaceMonitor() error
	// GetInterfaces returns a JSON array of InterfaceInfo.
	GetInterfaces() (string, error)
	// LookupHost resolves domain on the underlying network. network is
	// "ip4" or "ip6"; result is newline-separated IP addresses.
	LookupHost(network string, domain string) (string, error)
	// FindConnectionOwnerUid returns the owner uid of a connection
	// (ConnectivityManager.getConnectionOwnerUid) or an error.
	FindConnectionOwnerUid(ipProtocol int32, sourceAddress string, sourcePort int32, destinationAddress string, destinationPort int32) (int32, error)
	// PackageNameByUid returns the package name(s) of uid, newline separated.
	PackageNameByUid(uid int32) (string, error)
}

// TunConfig is the JSON payload passed to Platform.OpenTun.
type TunConfig struct {
	MTU            uint32   `json:"mtu"`
	Addresses      []string `json:"addresses"`
	Routes         []string `json:"routes"`
	ExcludeRoutes  []string `json:"exclude_routes,omitempty"`
	DNSServers     []string `json:"dns_servers"`
	IncludePackage []string `json:"include_package,omitempty"`
	ExcludePackage []string `json:"exclude_package,omitempty"`
}

var current *platform

// Start runs sing-box with config; p must stay alive until Stop.
func Start(config string, p Platform) error {
	if p == nil {
		return E.New("mobile: platform is nil")
	}
	yotacore.SetLogCallback(p.WriteLog)
	pl := newPlatform(p)
	ctx := service.ContextWith[adapter.PlatformInterface](context.Background(), pl)
	work, tmp := setupPaths()
	if work == "" {
		// Defensive fallback for callers that forgot Setup: the process temp
		// dir is writable even on Android, unlike "/" (the default cwd).
		tmpDir := filepath.Join(os.TempDir(), "yotavpn")
		if err := Setup(tmpDir, tmpDir, filepath.Join(tmpDir, "tmp")); err != nil {
			return E.Cause(err, "mobile: Setup not called and temp dir fallback failed")
		}
		work, tmp = setupPaths()
	}
	err := yotacore.StartWith(ctx, config, yotacore.StartOptions{
		WorkingDir: work,
		TempDir:    tmp,
		RegisterDNS: func(registry *dns.TransportRegistry) {
			dns.RegisterTransport[option.LocalDNSServerOptions](registry, C.DNSTypeLocal,
				func(ctx context.Context, logger log.ContextLogger, tag string, options option.LocalDNSServerOptions) (adapter.DNSTransport, error) {
					return newPlatformDNS(ctx, logger, p, tag, options)
				})
		},
	})
	if err == nil {
		current = pl
	}
	return err
}

// Stop stops sing-box.
func Stop() error {
	current = nil
	return yotacore.Stop()
}

// Status returns stopped | starting | running | error.
func Status() string { return yotacore.Status() }

// DiagnosticsPort returns the active loopback Clash API's port, or zero.
func DiagnosticsPort() int32 { return yotacore.DiagnosticsPort() }

// LastError returns the last start error.
func LastError() string { return yotacore.LastError() }

// Version returns the pinned sing-box version.
func Version() string { return yotacore.CurrentCoreBuild().DisplayVersion() }

func buildTunConfig(options *tun.Options) (TunConfig, error) {
	ranges, err := options.BuildAutoRouteRanges(true)
	if err != nil {
		return TunConfig{}, err
	}
	dnsServers, err := options.DNSServerAddress()
	if err != nil {
		return TunConfig{}, err
	}
	cfg := TunConfig{MTU: options.MTU, IncludePackage: options.IncludePackage, ExcludePackage: options.ExcludePackage}
	for _, p := range append(append([]netip.Prefix{}, options.Inet4Address...), options.Inet6Address...) {
		cfg.Addresses = append(cfg.Addresses, p.String())
	}
	for _, r := range ranges {
		cfg.Routes = append(cfg.Routes, r.String())
	}
	for _, r := range append(append([]netip.Prefix{}, options.Inet4RouteExcludeAddress...), options.Inet6RouteExcludeAddress...) {
		cfg.ExcludeRoutes = append(cfg.ExcludeRoutes, r.String())
	}
	for _, a := range dnsServers {
		cfg.DNSServers = append(cfg.DNSServers, a.String())
	}
	return cfg, nil
}

func (w *platform) openTun(options *tun.Options) (tun.Tun, error) {
	cfg, err := buildTunConfig(options)
	if err != nil {
		return nil, err
	}
	data, err := json.Marshal(cfg)
	if err != nil {
		return nil, err
	}
	fd, err := w.p.OpenTun(string(data))
	if err != nil {
		return nil, E.Cause(err, "open tun")
	}
	name, err := getTunnelName(fd)
	if err != nil {
		return nil, E.Cause(err, "query tun name")
	}
	options.Name = name
	if options.InterfaceMonitor != nil {
		options.InterfaceMonitor.RegisterMyInterface(name)
	}
	dupFd, err := syscall.Dup(int(fd))
	if err != nil {
		return nil, E.Cause(err, "dup tun fd")
	}
	options.FileDescriptor = dupFd
	device, err := tun.New(*options)
	if err != nil {
		// New takes the descriptor only when it returns a device.
		_ = syscall.Close(dupFd)
		return nil, err
	}
	return device, nil
}
