//go:build linux

package mobile

import (
	"context"
	"net/netip"
	"strings"

	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/dns/transport/local"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	E "github.com/sagernet/sing/common/exceptions"
	"github.com/sagernet/sing/service"

	mDNS "github.com/miekg/dns"
)

// platformDNS replaces the "local" DNS transport on Android: it resolves
// through the app (underlying network), like libbox's platformTransport.
type platformDNS struct {
	dns.TransportAdapter
	p                 Platform
	preferredResolver *local.PreferredDomainResolver
	networkManager    adapter.NetworkManager
}

func newPlatformDNS(ctx context.Context, logger log.ContextLogger, p Platform, tag string, options option.LocalDNSServerOptions) (*platformDNS, error) {
	preferred, err := local.NewPreferredDomainResolver(ctx, logger, options)
	if err != nil {
		return nil, err
	}
	return &platformDNS{
		TransportAdapter:  dns.NewTransportAdapterWithLocalOptions(C.DNSTypeLocal, tag, options),
		p:                 p,
		preferredResolver: preferred,
		networkManager:    service.FromContext[adapter.NetworkManager](ctx),
	}, nil
}

func (t *platformDNS) Start(stage adapter.StartStage, _ *adapter.Scope) error {
	t.preferredResolver.Start(stage)
	return nil
}

func (t *platformDNS) Reset() {}

func (t *platformDNS) PreferredDomain(domain string) bool {
	return t.preferredResolver.PreferredDomain(domain)
}

func (t *platformDNS) Environment() []string {
	if t.networkManager == nil {
		return nil
	}
	if iface := t.networkManager.DefaultNetworkInterface(); iface != nil {
		return iface.DNSServers
	}
	return nil
}

func parseAddresses(result string) []netip.Addr {
	var out []netip.Addr
	for _, line := range strings.Split(result, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if ip, err := netip.ParseAddr(line); err == nil {
			out = append(out, ip.Unmap())
		}
	}
	return out
}

func (t *platformDNS) Exchange(ctx context.Context, message *mDNS.Msg) (*mDNS.Msg, error) {
	if resp := t.preferredResolver.Lookup(message); resp != nil {
		return resp, nil
	}
	question := message.Question[0]
	var network string
	switch question.Qtype {
	case mDNS.TypeA:
		network = "ip4"
	case mDNS.TypeAAAA:
		network = "ip6"
	default:
		return nil, E.New("platform DNS: only A/AAAA queries are supported")
	}
	type result struct {
		addrs []netip.Addr
		err   error
	}
	done := make(chan result, 1)
	go func() {
		s, err := t.p.LookupHost(network, strings.TrimSuffix(question.Name, "."))
		done <- result{parseAddresses(s), err}
	}()
	select {
	case r := <-done:
		if r.err != nil {
			return nil, r.err
		}
		var addrs []netip.Addr
		for _, a := range r.addrs {
			if (network == "ip4") == a.Is4() {
				addrs = append(addrs, a)
			}
		}
		return dns.FixedResponse(message.Id, question, addrs, C.DefaultDNSTTL), nil
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

func (t *platformDNS) ExchangeAsync(ctx context.Context, message *mDNS.Msg, callback func(*mDNS.Msg, error)) {
	go func() { callback(t.Exchange(ctx, message)) }()
}
