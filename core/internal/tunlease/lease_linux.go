// Package tunlease coordinates the daemon and standalone Linux TUN helper.
package tunlease

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"syscall"

	"github.com/sagernet/netlink"
)

const name = "yotavpn0"
const table = 17442
const last = table + 10 // sing-tun reserves eleven consecutive priorities.

var conflict = errors.New("Linux TUN: интерфейс yotavpn0, таблица 17442 или приоритеты 17442–17452 заняты. Проверьте правила маршрутизации")

type Lease struct {
	lock net.Listener
	path string
}

func (l *Lease) Close() {
	if l != nil {
		l.lock.Close()
	}
}

func acquire(dir string) (*Lease, error) {
	lock, err := net.Listen("unix", "@io.yotavpn.yotavpn.tun")
	if err != nil {
		return nil, fmt.Errorf("не удалось зарезервировать сеанс Linux TUN: %w", err)
	}
	return &Lease{lock, filepath.Join(dir, "tun-rules.v1")}, nil
}

// Recover runs before the first IPC request. Never change firewall state.
func Recover(dir string) error {
	if _, err := os.Stat(filepath.Join(dir, "tun-rules.v1")); os.IsNotExist(err) {
		return nil
	}
	l, err := acquire(dir)
	if err != nil {
		return err
	}
	defer l.Close()
	return l.clean()
}

func Prepare(dir, config string, required bool) (*Lease, string, error) {
	var root map[string]json.RawMessage
	var in []map[string]json.RawMessage
	if json.Unmarshal([]byte(config), &root) != nil || json.Unmarshal(root["inbounds"], &in) != nil || len(in) != 1 || string(in[0]["type"]) != `"tun"` {
		if required {
			return nil, "", errors.New("для запуска Linux TUN нужен один вход типа tun")
		}
		return nil, config, nil
	}
	if !required && string(in[0]["auto_route"]) != "true" {
		return nil, config, nil
	}
	in[0]["interface_name"] = json.RawMessage(`"yotavpn0"`)
	for _, k := range []string{"iproute2_table_index", "iproute2_rule_index"} {
		in[0][k] = json.RawMessage(fmt.Sprint(table))
	}
	encoded, err := json.Marshal(in)
	if err != nil {
		return nil, "", err
	}
	root["inbounds"] = encoded
	out, err := json.Marshal(root)
	if err != nil {
		return nil, "", err
	}
	l, err := acquire(dir)
	if err != nil {
		return nil, "", err
	}
	if err = l.clean(); err != nil {
		l.Close()
		return nil, "", err
	}
	return l, string(out), nil
}

func reserved(all []netlink.Rule) ([]netlink.Rule, error) {
	var rules []netlink.Rule
	for _, r := range all {
		if r.Priority < table || r.Priority > last {
			if r.Table == table {
				return nil, conflict
			}
			continue
		}
		if r.Table > 0 && r.Table != table && r.Table != syscall.RT_TABLE_MAIN {
			return nil, conflict
		}
		rules = append(rules, r)
	}
	return rules, nil
}

func current() ([]netlink.Rule, error) {
	all, err := netlink.RuleList(netlink.FAMILY_ALL)
	if err != nil {
		return nil, err
	}
	return reserved(all)
}

func digest(rules []netlink.Rule) (string, error) {
	boot, err := os.ReadFile("/proc/sys/kernel/random/boot_id")
	if err != nil {
		return "", err
	}
	ns, err := os.Readlink("/proc/self/ns/net")
	if err != nil {
		return "", err
	}
	return fingerprint(boot, ns, rules)
}

func fingerprint(boot []byte, ns string, rules []netlink.Rule) (string, error) {
	data, err := json.Marshal(rules)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%x", sha256.Sum256(append(append([]byte(string(boot)), ns...), data...))), nil
}

func (l *Lease) Record() error {
	if l == nil {
		return nil
	}
	rules, err := current()
	if err != nil {
		return err
	}
	if len(rules) == 0 {
		return nil
	}
	hash, err := digest(rules)
	if err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(l.path), ".tun-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.WriteString(hash)
	if e := f.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), l.path)
}

func (l *Lease) clean() error {
	// Nonpersistent TUN links and their routes disappear with the final fd.
	// A surviving device or route may belong to a different application.
	links, err := net.Interfaces()
	if err != nil {
		return err
	}
	for _, link := range links {
		if link.Name == name {
			return conflict
		}
	}
	routes, err := netlink.RouteListFiltered(netlink.FAMILY_ALL, &netlink.Route{Table: table}, netlink.RT_FILTER_TABLE)
	if err != nil {
		return err
	}
	if len(routes) != 0 {
		return conflict
	}
	rules, err := current()
	if err != nil {
		return err
	}
	if len(rules) > 0 {
		hasTable, hasJump := false, false
		for _, r := range rules {
			hasTable = hasTable || r.Table == table
			hasJump = hasJump || r.IifName == name && r.Goto == last
		}
		if !hasTable || !hasJump {
			return conflict
		}
		hash, err := digest(rules)
		if err != nil {
			return err
		}
		info, err := os.Lstat(l.path)
		if err != nil || !info.Mode().IsRegular() || info.Size() != 64 {
			return conflict
		}
		saved, err := os.ReadFile(l.path)
		if err != nil || string(saved) != hash {
			return conflict
		}
		// As in sing-tun, delete by family and priority (including goto and nop).
		for _, r := range rules {
			del := netlink.NewRule()
			del.Family, del.Priority = r.Family, r.Priority
			if err := netlink.RuleDel(del); err != nil {
				return err
			}
		}
		left, err := current()
		if err != nil {
			return err
		}
		if len(left) != 0 {
			return conflict
		}
	}
	if err := os.Remove(l.path); err != nil && !os.IsNotExist(err) {
		return err
	}
	return nil
}

// StateDir is the persistent directory for the daemon's rule fingerprint. It is
// the helper's cache directory, so both owners share one fingerprint. Unlike
// the runtime directory it survives logout, which matters when the daemon was
// killed and left policy rules behind.
func StateDir(legacy string) (string, error) {
	cache, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	dir := filepath.Join(cache, "yotavpn", "tun")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	if err := adoptLegacy(legacy, dir); err != nil {
		return "", err
	}
	return dir, nil
}

// adoptLegacy moves a fingerprint written by v0.1.28 into the runtime directory.
// An existing persistent fingerprint wins, and a legacy symlink is ignored.
func adoptLegacy(legacy, dir string) error {
	if legacy == "" || filepath.Clean(legacy) == filepath.Clean(dir) {
		return nil
	}
	dst := filepath.Join(dir, "tun-rules.v1")
	if _, err := os.Lstat(dst); err == nil || !os.IsNotExist(err) {
		return nil
	}
	src := filepath.Join(legacy, "tun-rules.v1")
	info, err := os.Lstat(src)
	if err != nil || !info.Mode().IsRegular() {
		return nil
	}
	if err := os.Rename(src, dst); err == nil || os.IsNotExist(err) {
		return nil
	}
	data, err := os.ReadFile(src)
	if err != nil {
		return nil
	}
	if err := os.WriteFile(dst, data, 0o600); err != nil {
		return err
	}
	_ = os.Remove(src)
	return nil
}

// LegacyRuntimeDir is the daemon IPC directory in $XDG_RUNTIME_DIR, where
// v0.1.28 stored the daemon fingerprint.
func LegacyRuntimeDir() string {
	if dir := os.Getenv("XDG_RUNTIME_DIR"); dir != "" {
		return filepath.Join(dir, "yotavpn")
	}
	return filepath.Join("/run/user", strconv.Itoa(os.Getuid()), "yotavpn")
}
