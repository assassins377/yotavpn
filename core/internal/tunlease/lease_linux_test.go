package tunlease

import (
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/sagernet/netlink"
	"golang.org/x/sys/unix"
)

func TestReserved(t *testing.T) {
	for _, r := range []netlink.Rule{{Table: 100, Priority: table}, {Table: table, Priority: 1}, {Table: table, Priority: last + 1}} {
		if _, err := reserved([]netlink.Rule{r}); err == nil {
			t.Fatal("accepted a conflicting rule")
		}
	}
	rules, err := reserved([]netlink.Rule{{Table: 254, Priority: 1}, {Table: table, Priority: table}, {Priority: last}})
	if err != nil || len(rules) != 2 {
		t.Fatal(rules, err)
	}
	a, err := digest(rules)
	if err != nil {
		t.Fatal(err)
	}
	rules[0].Priority++
	b, err := digest(rules)
	if err != nil || a == b {
		t.Fatal("changed priority was not detected", err)
	}
}

func TestBootAndNamespace(t *testing.T) {
	rules := []netlink.Rule{{Table: table, Priority: table}}
	key := func(boot, ns string) string {
		hash, err := fingerprint([]byte(boot), ns, rules)
		if err != nil {
			t.Fatal(err)
		}
		return hash
	}
	saved := key("boot-a", "net:[10]")
	if saved != key("boot-a", "net:[10]") || saved == key("boot-b", "net:[10]") || saved == key("boot-a", "net:[20]") {
		t.Fatal("boot or namespace mismatch")
	}
}

func TestSessionLock(t *testing.T) {
	dir := t.TempDir()
	const mixed = `{"inbounds":[{"type":"mixed"}]}`
	if l, c, err := Prepare(dir, mixed, false); err != nil || c != mixed || l != nil {
		t.Fatal("mixed config changed")
	}
	if _, _, err := Prepare(dir, mixed, true); err == nil {
		t.Fatal("helper accepted mixed")
	}
	l, err := acquire(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	if _, err := acquire(dir); err == nil {
		t.Fatal("second TUN session accepted")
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

	if err := netlink.LinkAdd(&netlink.Dummy{LinkAttrs: netlink.LinkAttrs{Name: name}}); err != nil {
		t.Fatal(err)
	}
	link, err := netlink.LinkByName(name)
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
	stale.Priority = table + 3
	stale.Table = 100
	if err := netlink.RuleAdd(stale); err != nil {
		t.Fatal(err)
	}
	destination := &net.IPNet{IP: net.IPv4(203, 0, 113, 0), Mask: net.CIDRMask(24, 32)}
	if err := netlink.RouteAdd(&netlink.Route{
		LinkIndex: link.Attrs().Index,
		Dst:       destination,
		Table:     table,
	}); err != nil {
		t.Fatal(err)
	}

	dir := t.TempDir()
	l := &Lease{path: filepath.Join(dir, "tun-rules.v1")}
	if err := l.clean(); err == nil {
		t.Fatal("foreign interface accepted")
	}
	if _, err := netlink.LinkByName(name); err != nil {
		t.Fatal("foreign interface removed")
	}
	if err := netlink.LinkDel(link); err != nil {
		t.Fatal(err)
	}
	if err := l.clean(); err == nil {
		t.Fatal("foreign rule accepted")
	}
	if err := netlink.RuleDel(stale); err != nil {
		t.Fatal("foreign rule removed", err)
	}
	const config = `{"inbounds":[{"type":"tun","auto_route":true}]}`
	lease, c, err := Prepare(dir, config, false)
	if err != nil {
		t.Fatal(err)
	}
	defer lease.Close()
	if !strings.Contains(c, `"iproute2_rule_index":17442`) {
		t.Fatal(c)
	}
	stale.Table = table
	if err := netlink.RuleAdd(stale); err != nil {
		t.Fatal(err)
	}
	jump := netlink.NewRule()
	jump.Family = unix.AF_INET
	jump.Priority = table + 4
	jump.IifName = name
	jump.Goto = last
	if err := netlink.RuleAdd(jump); err != nil {
		t.Fatal(err)
	}
	if err := l.clean(); err == nil {
		t.Fatal("unrecorded rules accepted")
	}
	if err := l.Record(); err != nil {
		t.Fatal(err)
	}
	if err := l.clean(); err != nil {
		t.Fatal(err)
	}
	if err := l.clean(); err != nil {
		t.Fatal(err)
	}
	rules, err := current()
	if err != nil || len(rules) != 0 {
		t.Fatal(rules, err)
	}
	if err := netlink.RuleDel(keep); err != nil {
		t.Fatal("unrelated rule removed", err)
	}
}
