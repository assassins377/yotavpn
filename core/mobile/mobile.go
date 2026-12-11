//go:build !windows

package mobile

import (
	"context"
	"encoding/json"
	"net/netip"
	"syscall"

	"github.com/assassins377/yotavpn/core/yotacore"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	E "github.com/sagernet/sing/common/exceptions"
	"github.com/sagernet/sing/service"
)

// Platform is implemented in Kotlin by YotaVpnService.
type Platform interface {
	// OpenTun receives TunConfig as JSON, builds the interface with
	// VpnService.Builder and returns its file descriptor (detachFd()).
	OpenTun(configJSON string) (int32, error)
	// Protect must call VpnService.protect(fd) so core sockets bypass the tunnel.
	Protect(fd int32) error
	// WriteLog forwards sing-box log lines to the app.
	WriteLog(level string, message string)
}

// TunConfig is the JSON payload passed to Platform.OpenTun.
type TunConfig struct {
	MTU            uint32   `json:"mtu"`
	Addresses      []string `json:"addresses"`
	Routes         []string `json:"routes"`
	DNSServers     []string `json:"dns_servers"`
	IncludePackage []string `json:"include_package,omitempty"`
	ExcludePackage []string `json:"exclude_package,omitempty"`
}

// Start runs sing-box with config; p must stay alive until Stop.
func Start(config string, p Platform) error {
	if p == nil {
		return E.New("mobile: platform is nil")
	}
	yotacore.SetLogCallback(p.WriteLog)
	ctx := service.ContextWith[adapter.PlatformInterface](context.Background(), newPlatform(p))
	return yotacore.StartWithContext(ctx, config)
}

// Stop stops sing-box.
func Stop() error { return yotacore.Stop() }

// Status returns stopped | starting | running | error.
func Status() string { return yotacore.Status() }

// LastError returns the last start error.
func LastError() string { return yotacore.LastError() }

// Version returns the pinned sing-box version.
func Version() string { return yotacore.SingBoxVersion }

func buildTunConfig(options *tun.Options) (string, error) {
	ranges, err := options.BuildAutoRouteRanges(true)
	if err != nil {
		return "", err
	}
	dns, err := options.DNSServerAddress()
	if err != nil {
		return "", err
	}
	cfg := TunConfig{MTU: options.MTU, IncludePackage: options.IncludePackage, ExcludePackage: options.ExcludePackage}
	for _, p := range append(append([]netip.Prefix{}, options.Inet4Address...), options.Inet6Address...) {
		cfg.Addresses = append(cfg.Addresses, p.String())
	}
	for _, r := range ranges {
		cfg.Routes = append(cfg.Routes, r.String())
	}
	for _, a := range dns {
		cfg.DNSServers = append(cfg.DNSServers, a.String())
	}
	data, err := json.Marshal(cfg)
	return string(data), err
}

func openTun(p Platform, options *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
	cfg, err := buildTunConfig(options)
	if err != nil {
		return nil, err
	}
	fd, err := p.OpenTun(cfg)
	if err != nil {
		return nil, E.Cause(err, "open tun")
	}
	dupFd, err := syscall.Dup(int(fd))
	if err != nil {
		return nil, E.Cause(err, "dup tun fd")
	}
	options.FileDescriptor = dupFd
	return tun.New(*options)
}
