//go:build linux

package mobile

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"net/netip"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	tun "github.com/sagernet/sing-tun"
)

type fakePlatform struct {
	mu            sync.Mutex
	monitorStarts int
	interfaces    int
	lookups       []string
	listener      *InterfaceListener
	logs          []string
	ownerCalls    int
}

func (f *fakePlatform) OpenTun(string) (int32, error) { return -1, fmt.Errorf("no tun in tests") }
func (f *fakePlatform) Protect(int32) error           { return nil }
func (f *fakePlatform) WriteLog(level, msg string) {
	f.mu.Lock()
	f.logs = append(f.logs, level+" "+msg)
	f.mu.Unlock()
}
func (f *fakePlatform) StartDefaultInterfaceMonitor(l *InterfaceListener) error {
	f.mu.Lock()
	f.monitorStarts++
	f.listener = l
	f.mu.Unlock()
	lo, _ := net.InterfaceByName("lo")
	l.UpdateDefaultInterface("lo", int32(lo.Index), false, false)
	return nil
}
func (f *fakePlatform) CloseDefaultInterfaceMonitor() error { return nil }
func (f *fakePlatform) GetInterfaces() (string, error) {
	f.mu.Lock()
	f.interfaces++
	f.mu.Unlock()
	lo, _ := net.InterfaceByName("lo")
	data, _ := json.Marshal([]InterfaceInfo{{Name: "lo", Index: lo.Index, MTU: 65536, Addresses: []string{"127.0.0.1/8"}, Type: "other", Up: true, Loopback: true}})
	return string(data), nil
}
func (f *fakePlatform) LookupHost(network, domain string) (string, error) {
	f.mu.Lock()
	f.lookups = append(f.lookups, network+" "+domain)
	f.mu.Unlock()
	if network == "ip4" {
		return "127.0.0.1\n", nil
	}
	return "", nil
}
func (f *fakePlatform) FindConnectionOwnerUid(int32, string, int32, string, int32) (int32, error) {
	f.mu.Lock()
	f.ownerCalls++
	f.mu.Unlock()
	return 10123, nil
}
func (f *fakePlatform) PackageNameByUid(int32) (string, error) {
	f.mu.Lock()
	f.ownerCalls++
	f.mu.Unlock()
	return "org.example.browser", nil
}

func freePort(t *testing.T) int {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
}

// Starts a real box through the Android code path with a fake platform and
// checks that interface monitoring, interface listing and "local" DNS all go
// through the platform (not netlink / resolv.conf).
func TestStartUsesPlatform(t *testing.T) {
	target, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer target.Close()
	go func() {
		for {
			c, err := target.Accept()
			if err != nil {
				return
			}
			c.Write([]byte("hello-from-target\n"))
			c.Close()
		}
	}()
	targetPort := target.Addr().(*net.TCPAddr).Port
	proxyPort := freePort(t)
	config := fmt.Sprintf(`{
	  "log": {"level": "debug"},
	  "dns": {"servers": [{"type": "local", "tag": "dns-local"}], "final": "dns-local"},
	  "inbounds": [{"type": "mixed", "tag": "in", "listen": "127.0.0.1", "listen_port": %d}],
	  "outbounds": [{"type": "direct", "tag": "direct"}],
	  "route": {"auto_detect_interface": true, "default_domain_resolver": "dns-local", "final": "direct"}
	}`, proxyPort)
	f := &fakePlatform{}
	if err := Start(config, f); err != nil {
		t.Fatal(err)
	}
	defer Stop()
	if Status() != "running" {
		t.Fatalf("status %s", Status())
	}

	c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", proxyPort), 3*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(5 * time.Second))
	fmt.Fprintf(c, "CONNECT fake-host.test:%d HTTP/1.1\r\nHost: fake-host.test:%d\r\n\r\n", targetPort, targetPort)
	r := bufio.NewReader(c)
	status, err := r.ReadString('\n')
	if err != nil || !strings.Contains(status, "200") {
		t.Fatalf("CONNECT failed: %q %v", status, err)
	}
	for {
		line, err := r.ReadString('\n')
		if err != nil {
			t.Fatal(err)
		}
		if line == "\r\n" {
			break
		}
	}
	got, err := r.ReadString('\n')
	if err != nil || got != "hello-from-target\n" {
		t.Fatalf("got %q %v", got, err)
	}

	f.mu.Lock()
	defer f.mu.Unlock()
	if f.ownerCalls != 0 {
		t.Errorf("connection owner lookup hit the app %d times, want 0 (Binder IPC overhead)", f.ownerCalls)
	}
	if f.monitorStarts != 1 {
		t.Errorf("platform interface monitor not used (starts=%d)", f.monitorStarts)
	}
	if f.interfaces == 0 {
		t.Error("platform GetInterfaces not used")
	}
	found := false
	for _, l := range f.lookups {
		if strings.Contains(l, "fake-host.test") {
			found = true
		}
	}
	if !found {
		t.Errorf("local DNS did not go through platform LookupHost: %v", f.lookups)
	}
}

func TestParseInterfaces(t *testing.T) {
	data := `[
	  {"name":"wlan0","index":30,"mtu":1500,"addresses":["192.168.1.23/24","fe80::1%wlan0/64","2001:db8::23/64","bad"],"type":"wifi","dns":["192.168.1.1"],"gateways":["192.168.1.1"],"metered":false,"up":true,"multicast":true},
	  {"name":"rmnet_data0","index":12,"mtu":1500,"addresses":["10.11.12.13"],"type":"cellular","metered":true,"up":true},
	  {"name":"tun0","index":40,"addresses":["172.19.0.1/30"],"type":"other","metered":true,"up":true,"p2p":true},
	  {"name":"wlan0","index":99},
	  {"name":"","index":1}
	]`
	ifs, err := parseInterfaces(data, "tun0")
	if err != nil {
		t.Fatal(err)
	}
	if len(ifs) != 3 {
		t.Fatalf("want 3 interfaces, got %d", len(ifs))
	}
	w := ifs[0]
	if w.Name != "wlan0" || w.Index != 30 || w.Type != C.InterfaceTypeWIFI || w.Expensive {
		t.Errorf("wlan0 parsed wrong: %+v", w)
	}
	if len(w.Addresses) != 3 || w.Addresses[1] != netip.MustParsePrefix("fe80::1/64") || w.Addresses[0] != netip.MustParsePrefix("192.168.1.23/24") {
		t.Errorf("wlan0 addresses: %v", w.Addresses)
	}
	if w.Flags&net.FlagUp == 0 || w.Flags&net.FlagMulticast == 0 {
		t.Errorf("wlan0 flags: %v", w.Flags)
	}
	if len(w.Gateways) != 1 || len(w.DNSServers) != 1 {
		t.Errorf("wlan0 gw/dns: %v %v", w.Gateways, w.DNSServers)
	}
	m := ifs[1]
	if m.Type != C.InterfaceTypeCellular || !m.Expensive || m.Addresses[0].Bits() != 32 {
		t.Errorf("cellular parsed wrong: %+v", m)
	}
	if ifs[2].Expensive {
		t.Error("own tun must not be marked expensive")
	}
	if _, err := parseInterfaces("not json", ""); err == nil {
		t.Error("expected error for invalid JSON")
	}
}

func TestParseAddresses(t *testing.T) {
	got := parseAddresses("1.2.3.4\n\n ::ffff:5.6.7.8 \nnope\n2001:db8::1\n")
	want := []string{"1.2.3.4", "5.6.7.8", "2001:db8::1"}
	if len(got) != len(want) {
		t.Fatalf("got %v", got)
	}
	for i := range want {
		if got[i].String() != want[i] {
			t.Errorf("%d: %s != %s", i, got[i], want[i])
		}
	}
}

func TestBuildTunConfig(t *testing.T) {
	opts := &tun.Options{
		MTU:                      9000,
		Inet4Address:             []netip.Prefix{netip.MustParsePrefix("172.19.0.1/30")},
		Inet6Address:             []netip.Prefix{netip.MustParsePrefix("fdfe:dcba:9876::1/126")},
		AutoRoute:                true,
		Inet4RouteExcludeAddress: []netip.Prefix{netip.MustParsePrefix("192.168.0.0/16")},
	}
	cfg, err := buildTunConfig(opts)
	if err != nil {
		t.Fatal(err)
	}
	if cfg.MTU != 9000 || len(cfg.Addresses) != 2 || len(cfg.Routes) == 0 || len(cfg.DNSServers) == 0 {
		t.Fatalf("bad cfg: %+v", cfg)
	}
	if cfg.DNSServers[0] != "172.19.0.2" {
		t.Errorf("dns server %v", cfg.DNSServers)
	}
	if len(cfg.ExcludeRoutes) != 1 {
		t.Errorf("exclude routes %v", cfg.ExcludeRoutes)
	}
}

// Owner lookup is disabled: no Binder IPC into the app, no error (an error or
// the sing-box fallback searcher would use netlink / spam the log), unknown uid.
func TestFindConnectionOwnerDisabled(t *testing.T) {
	f := &fakePlatform{}
	w := newPlatform(f)
	if !w.UsePlatformConnectionOwnerFinder() {
		t.Fatal("must stay true so sing-box does not fall back to the netlink process searcher")
	}
	req := &adapter.FindConnectionOwnerRequest{IpProtocol: 6, SourceAddress: "172.19.0.1", SourcePort: 40000, DestinationAddress: "93.184.216.34", DestinationPort: 443}
	owner, err := w.FindConnectionOwner(req)
	if err != nil || owner == nil || owner.UserId != -1 || len(owner.AndroidPackageNames) != 0 {
		t.Fatalf("got %+v %v", owner, err)
	}
	if f.ownerCalls != 0 {
		t.Fatalf("app called %d times", f.ownerCalls)
	}
	// The helper kept for future split tunneling still works.
	owner, err = w.lookupConnectionOwner(req)
	if err != nil || owner.UserId != 10123 || len(owner.AndroidPackageNames) != 1 {
		t.Fatalf("helper: %+v %v", owner, err)
	}
}
