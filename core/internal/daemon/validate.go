package daemon

import (
	"context"
	"fmt"
	"net"
	"net/netip"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/assassins377/yotavpn/core/yotacore"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/json/badoption"
)

// Validate parses a sing-box config and applies the loopback/tun whitelist.
// It does not call yotacore.Check and does not keep the config.
func Validate(configJSON, workDir string) error {
	opts, err := yotacore.ParseConfig(context.Background(), configJSON)
	if err != nil {
		return err
	}
	for _, in := range opts.Inbounds {
		if err := checkInbound(in.Type, in.Options); err != nil {
			return err
		}
	}
	for _, ep := range opts.Endpoints {
		if err := checkListen("endpoint", ep.Options, false); err != nil {
			return err
		}
	}
	if opts.Experimental != nil {
		if err := checkExperimental(opts.Experimental, workDir); err != nil {
			return err
		}
	}
	return nil
}

func checkInbound(kind string, options any) error {
	if kind == "tun" {
		netns, ok := tunNetNS(options)
		if !ok {
			return fmt.Errorf("inbound tun не разобран")
		}
		if netns != "" {
			return fmt.Errorf("inbound tun использует чужой netns")
		}
		return nil
	}
	return checkListen("inbound", options, true)
}

func tunNetNS(options any) (string, bool) {
	switch v := options.(type) {
	case *option.TunInboundOptions:
		return v.NetNs, true
	case option.TunInboundOptions:
		return v.NetNs, true
	default:
		return "", false
	}
}

// requireListen is true for non-tun inbounds: a value we cannot inspect is rejected.
// Endpoints are checked only when they expose ListenOptions.
func checkListen(what string, options any, requireListen bool) error {
	wrapper, ok := options.(option.ListenOptionsWrapper)
	if !ok {
		if requireListen {
			return fmt.Errorf("%s нельзя проверить, разрешён только tun или loopback", what)
		}
		return nil
	}
	listen := wrapper.TakeListenOptions()
	if listen.NetNs != "" {
		return fmt.Errorf("%s использует чужой netns", what)
	}
	if !loopbackAddr(listen.Listen) {
		return fmt.Errorf("%s слушает не loopback", what)
	}
	return nil
}

func loopbackAddr(addr *badoption.Addr) bool {
	if addr == nil {
		return false
	}
	ip := netip.Addr(*addr)
	return ip == netip.MustParseAddr("127.0.0.1") || ip == netip.MustParseAddr("::1")
}

func checkExperimental(exp *option.ExperimentalOptions, workDir string) error {
	if exp.ClashAPI != nil && !loopbackHostPort(exp.ClashAPI.ExternalController) {
		return fmt.Errorf("Clash API слушает не loopback")
	}
	if exp.V2RayAPI != nil && exp.V2RayAPI.Listen != "" && !loopbackHostPort(exp.V2RayAPI.Listen) {
		return fmt.Errorf("V2Ray API слушает не loopback")
	}
	if exp.Debug != nil && exp.Debug.Listen != "" && !loopbackHostPort(exp.Debug.Listen) {
		return fmt.Errorf("debug-порт слушает не loopback")
	}
	if exp.CacheFile != nil && !cachePathAllowed(workDir, exp.CacheFile.Path) {
		return fmt.Errorf("cache_file.path выходит за рабочий каталог демона")
	}
	return nil
}

func loopbackHostPort(value string) bool {
	host, port, err := net.SplitHostPort(value)
	if err != nil {
		return false
	}
	n, err := strconv.Atoi(port)
	if err != nil || n < 0 || n > 65535 {
		return false
	}
	ip, err := netip.ParseAddr(host)
	if err != nil {
		return false
	}
	return ip == netip.MustParseAddr("127.0.0.1") || ip == netip.MustParseAddr("::1")
}

func cachePathAllowed(workDir, path string) bool {
	if path == "" {
		return true
	}
	if strings.ContainsRune(path, 0) {
		return false
	}
	root, err := filepath.Abs(workDir)
	if err != nil || workDir == "" {
		return false
	}
	target := path
	if !filepath.IsAbs(target) {
		target = filepath.Join(root, target)
	}
	target, err = filepath.Abs(target)
	if err != nil {
		return false
	}
	rel, err := filepath.Rel(root, target)
	if err != nil {
		return false
	}
	return rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
}
