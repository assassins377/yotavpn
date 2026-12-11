package mobile

import (
	"encoding/json"
	"net"
	"net/netip"
	"strings"

	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing/common/control"
)

// InterfaceInfo is one element of the JSON returned by Platform.GetInterfaces.
type InterfaceInfo struct {
	Name      string   `json:"name"`
	Index     int      `json:"index"`
	MTU       int      `json:"mtu"`
	Addresses []string `json:"addresses"`
	Type      string   `json:"type"` // wifi | cellular | ethernet | other
	DNS       []string `json:"dns"`
	Gateways  []string `json:"gateways"`
	Metered   bool     `json:"metered"`
	Up        bool     `json:"up"`
	Loopback  bool     `json:"loopback"`
	Multicast bool     `json:"multicast"`
	P2P       bool     `json:"p2p"`
}

func interfaceType(s string) C.InterfaceType {
	switch strings.ToLower(s) {
	case "wifi":
		return C.InterfaceTypeWIFI
	case "cellular":
		return C.InterfaceTypeCellular
	case "ethernet":
		return C.InterfaceTypeEthernet
	default:
		return C.InterfaceTypeOther
	}
}

// parseInterfaces converts the platform JSON into sing-box network interfaces.
// Invalid addresses are skipped; duplicate names keep the first entry.
func parseInterfaces(data string, myTunName string) ([]adapter.NetworkInterface, error) {
	var infos []InterfaceInfo
	if err := json.Unmarshal([]byte(data), &infos); err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	var out []adapter.NetworkInterface
	for _, in := range infos {
		if in.Name == "" || seen[in.Name] {
			continue
		}
		seen[in.Name] = true
		var flags net.Flags
		if in.Up {
			flags |= net.FlagUp | net.FlagRunning
		}
		if in.Loopback {
			flags |= net.FlagLoopback
		}
		if in.Multicast {
			flags |= net.FlagMulticast
		}
		if in.P2P {
			flags |= net.FlagPointToPoint
		}
		var addrs []netip.Prefix
		for _, a := range in.Addresses {
			// Drop IPv6 zone ("fe80::1%wlan0/64"), it is not valid in a prefix.
			if i := strings.IndexByte(a, '%'); i >= 0 {
				if j := strings.IndexByte(a[i:], '/'); j >= 0 {
					a = a[:i] + a[i+j:]
				} else {
					a = a[:i]
				}
			}
			if p, err := netip.ParsePrefix(a); err == nil {
				addrs = append(addrs, p)
			} else if ip, err := netip.ParseAddr(a); err == nil {
				addrs = append(addrs, netip.PrefixFrom(ip, ip.BitLen()))
			}
		}
		var gws []netip.Addr
		for _, g := range in.Gateways {
			if ip, err := netip.ParseAddr(g); err == nil {
				gws = append(gws, ip.Unmap().WithZone(""))
			}
		}
		out = append(out, adapter.NetworkInterface{
			Interface: control.Interface{
				Index:     in.Index,
				MTU:       in.MTU,
				Name:      in.Name,
				Flags:     flags,
				Addresses: addrs,
			},
			Type:       interfaceType(in.Type),
			DNSServers: in.DNS,
			Gateways:   gws,
			Expensive:  in.Metered && in.Name != myTunName,
		})
	}
	return out, nil
}
