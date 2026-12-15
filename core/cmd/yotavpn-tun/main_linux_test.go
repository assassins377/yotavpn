package main

import (
	"net"
	"os"
	"runtime"
	"testing"

	"github.com/sagernet/netlink"
	"golang.org/x/sys/unix"
)

func TestOwnsTunRule(t *testing.T) {
	if !ownsTunRule(routeTable, 1) {
		t.Fatal("table 17442 belongs to the helper")
	}
	if !ownsTunRule(1, rulePriority) || !ownsTunRule(1, lastRulePriority) {
		t.Fatal("priorities 17442 through 17452 belong to the helper")
	}
	if ownsTunRule(1, rulePriority-1) || ownsTunRule(1, lastRulePriority+1) {
		t.Fatal("priorities outside 17442 through 17452 are left alone")
	}
}

func TestClearStaleRoutesInNewNamespace(t *testing.T) {
	if os.Geteuid() != 0 {
		t.Skip("needs CAP_NET_ADMIN")
	}
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	original, err := unix.Open("/proc/self/ns/net", unix.O_RDONLY|unix.O_CLOEXEC, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer unix.Close(original)
	if err := unix.Unshare(unix.CLONE_NEWNET); err != nil {
		t.Skip(err)
	}
	defer func() {
		if err := unix.Setns(original, unix.CLONE_NEWNET); err != nil {
			t.Errorf("restore network namespace: %v", err)
		}
	}()

	if err := netlink.LinkAdd(&netlink.Dummy{LinkAttrs: netlink.LinkAttrs{Name: interfaceName}}); err != nil {
		t.Fatal(err)
	}
	link, err := netlink.LinkByName(interfaceName)
	if err != nil {
		t.Fatal(err)
	}
	if err := netlink.LinkSetUp(link); err != nil {
		t.Fatal(err)
	}
	keep := netlink.NewRule()
	keep.Family = unix.AF_INET
	keep.Priority = 100
	keep.Table = 254
	if err := netlink.RuleAdd(keep); err != nil {
		t.Fatal(err)
	}
	stale := netlink.NewRule()
	stale.Family = unix.AF_INET
	stale.Priority = rulePriority + 3
	stale.Table = 100
	if err := netlink.RuleAdd(stale); err != nil {
		t.Fatal(err)
	}
	destination := &net.IPNet{IP: net.IPv4(203, 0, 113, 0), Mask: net.CIDRMask(24, 32)}
	if err := netlink.RouteAdd(&netlink.Route{
		LinkIndex: link.Attrs().Index,
		Dst:       destination,
		Table:     routeTable,
	}); err != nil {
		t.Fatal(err)
	}

	if err := clearStaleRoutes(); err != nil {
		t.Fatal(err)
	}
	if _, err := netlink.LinkByName(interfaceName); err == nil {
		t.Fatal("yotavpn0 is still present")
	}
	rules, err := netlink.RuleList(netlink.FAMILY_ALL)
	if err != nil {
		t.Fatal(err)
	}
	kept := false
	for _, rule := range rules {
		if ownsTunRule(rule.Table, rule.Priority) {
			t.Fatalf("stale rule remains: table %d priority %d", rule.Table, rule.Priority)
		}
		if rule.Priority == 100 && rule.Table == 254 {
			kept = true
		}
	}
	if !kept {
		t.Fatal("unrelated rule was removed")
	}
	routes, err := netlink.RouteListFiltered(netlink.FAMILY_ALL, &netlink.Route{Table: routeTable}, netlink.RT_FILTER_TABLE)
	if err != nil {
		t.Fatal(err)
	}
	if len(routes) != 0 {
		t.Fatalf("table %d still has %d routes", routeTable, len(routes))
	}
	if err := checkRoutes(); err != nil {
		t.Fatal(err)
	}
}
