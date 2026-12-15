// yotavpn-tun runs one Linux TUN session with CAP_NET_ADMIN under the
// desktop user's UID. The desktop sends a single JSON request over stdin.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"sync"
	"syscall"

	"github.com/assassins377/yotavpn/core/yotacore"
	"github.com/sagernet/netlink"
	"golang.org/x/sys/unix"
)

const (
	protocolVersion = 1
	interfaceName   = "yotavpn0"
	routeTable      = 17442
	rulePriority    = 17442
	// sing-tun v0.9.7 clears priorities [start, start+10] during Start and Close.
	lastRulePriority = rulePriority + 10
)

type request struct {
	Version int             `json:"version"`
	Config  json.RawMessage `json:"config"`
}

type event struct {
	Type    string `json:"type"`
	Version int    `json:"version,omitempty"`
	Port    int32  `json:"port"`
	Level   string `json:"level,omitempty"`
	Message string `json:"message,omitempty"`
}

func main() {
	// If Flutter disappears, a log to a broken stdout must not kill the
	// process before sing-box has removed its policy routes.
	signal.Ignore(syscall.SIGPIPE)
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	encoder := json.NewEncoder(os.Stdout)
	var output sync.Mutex
	send := func(msg event) {
		output.Lock()
		defer output.Unlock()
		if err := encoder.Encode(msg); err != nil {
			cancel()
		}
	}
	if err := run(ctx, cancel, os.Stdin, send); err != nil {
		send(event{Type: "error", Message: err.Error()})
		os.Exit(1)
	}
}

func run(ctx context.Context, cancel context.CancelFunc, stdin io.Reader, send func(event)) error {
	var req request
	if err := json.NewDecoder(stdin).Decode(&req); err != nil {
		if errors.Is(err, io.EOF) {
			return nil
		}
		return fmt.Errorf("не удалось прочитать настройки Linux TUN: %w", err)
	}
	if req.Version != protocolVersion {
		return errors.New("версия компонента Linux TUN несовместима, переустановите его из той же сборки YotaVPN")
	}
	go func() {
		_, _ = io.Copy(io.Discard, stdin)
		cancel()
	}()
	if err := checkPermissions(); err != nil {
		return err
	}
	// An abstract Unix socket is scoped to the network namespace. It prevents
	// a second YotaVPN user/session from taking over the existing TUN routes.
	lock, err := net.Listen("unix", "@io.yotavpn.yotavpn.tun")
	if err != nil {
		if errors.Is(err, syscall.EADDRINUSE) {
			return errors.New("другой сеанс YotaVPN уже использует Linux TUN")
		}
		return fmt.Errorf("не удалось зарезервировать сеанс Linux TUN: %w", err)
	}
	defer lock.Close()

	config, err := withLinuxRouting(req.Config)
	if err != nil {
		return err
	}
	// The abstract socket above is the only live session. Rules left by a
	// killed helper would otherwise make the next start refuse to run.
	if err := clearStaleRoutes(); err != nil {
		return err
	}
	if err := checkRoutes(); err != nil {
		return err
	}
	cache, err := os.UserCacheDir()
	if err != nil {
		return fmt.Errorf("не удалось определить каталог кэша Linux TUN: %w", err)
	}
	cache = filepath.Join(cache, "yotavpn", "tun")
	if err := os.MkdirAll(cache, 0700); err != nil {
		return fmt.Errorf("не удалось создать каталог кэша Linux TUN: %w", err)
	}
	if ctx.Err() != nil {
		return nil
	}
	yotacore.SetLogCallback(func(level, message string) {
		send(event{Type: "log", Level: level, Message: message})
	})
	if err := yotacore.StartWith(ctx, string(config), yotacore.StartOptions{WorkingDir: cache}); err != nil {
		if ctx.Err() != nil {
			return nil
		}
		return fmt.Errorf("не удалось подключить Linux TUN: %w", err)
	}
	if ctx.Err() == nil {
		send(event{Type: "ready", Version: protocolVersion, Port: yotacore.DiagnosticsPort()})
		<-ctx.Done()
	}
	if err := yotacore.Stop(); err != nil {
		return fmt.Errorf("не удалось остановить Linux TUN: %w", err)
	}
	return nil
}

func checkPermissions() error {
	header := unix.CapUserHeader{Version: unix.LINUX_CAPABILITY_VERSION_3}
	var caps [2]unix.CapUserData
	if err := unix.Capget(&header, &caps[0]); err != nil {
		return fmt.Errorf("не удалось проверить права Linux TUN: %w", err)
	}
	if caps[0].Effective&(1<<unix.CAP_NET_ADMIN) == 0 {
		return errors.New("у компонента Linux TUN отсутствует CAP_NET_ADMIN, см. настройку Linux TUN в README")
	}
	tun, err := os.OpenFile("/dev/net/tun", os.O_RDWR, 0)
	if err != nil {
		return fmt.Errorf("устройство /dev/net/tun недоступно: %w", err)
	}
	return tun.Close()
}

func withLinuxRouting(raw json.RawMessage) ([]byte, error) {
	var config map[string]json.RawMessage
	if err := json.Unmarshal(raw, &config); err != nil {
		return nil, fmt.Errorf("не удалось разобрать конфигурацию Linux TUN: %w", err)
	}
	var inbounds []map[string]json.RawMessage
	if err := json.Unmarshal(config["inbounds"], &inbounds); err != nil ||
		len(inbounds) != 1 || string(inbounds[0]["type"]) != `"tun"` {
		return nil, errors.New("для запуска Linux TUN нужен один вход типа tun")
	}
	inbound := inbounds[0]
	inbound["interface_name"] = json.RawMessage(fmt.Sprintf("%q", interfaceName))
	inbound["iproute2_table_index"] = json.RawMessage(fmt.Sprint(routeTable))
	inbound["iproute2_rule_index"] = json.RawMessage(fmt.Sprint(rulePriority))
	encoded, err := json.Marshal(inbounds)
	if err != nil {
		return nil, err
	}
	config["inbounds"] = encoded
	return json.Marshal(config)
}

func ownsTunRule(table, priority int) bool {
	return table == routeTable || (priority >= rulePriority && priority <= lastRulePriority)
}

func clearStaleRoutes() error {
	if link, err := netlink.LinkByName(interfaceName); err == nil {
		if err := netlink.LinkDel(link); err != nil && !errors.Is(err, syscall.ENOENT) {
			return fmt.Errorf("не удалось удалить интерфейс %s: %w", interfaceName, err)
		}
	}
	rules, err := netlink.RuleList(netlink.FAMILY_ALL)
	if err != nil {
		return fmt.Errorf("не удалось проверить правила маршрутизации Linux TUN: %w", err)
	}
	for _, rule := range rules {
		if !ownsTunRule(rule.Table, rule.Priority) {
			continue
		}
		if err := netlink.RuleDel(&rule); err != nil && !errors.Is(err, syscall.ENOENT) {
			return fmt.Errorf("не удалось удалить старое правило Linux TUN: %w", err)
		}
	}
	routes, err := netlink.RouteListFiltered(netlink.FAMILY_ALL, &netlink.Route{Table: routeTable}, netlink.RT_FILTER_TABLE)
	if err != nil {
		return fmt.Errorf("не удалось проверить таблицу маршрутизации Linux TUN: %w", err)
	}
	for _, route := range routes {
		if err := netlink.RouteDel(&route); err != nil && !errors.Is(err, syscall.ENOENT) {
			return fmt.Errorf("не удалось удалить старый маршрут Linux TUN: %w", err)
		}
	}
	return nil
}

func checkRoutes() error {
	if _, err := net.InterfaceByName(interfaceName); err == nil {
		return fmt.Errorf("сетевой интерфейс %s уже используется", interfaceName)
	}
	rules, err := netlink.RuleList(netlink.FAMILY_ALL)
	if err != nil {
		return fmt.Errorf("не удалось проверить правила маршрутизации Linux TUN: %w", err)
	}
	for _, rule := range rules {
		if ownsTunRule(rule.Table, rule.Priority) {
			return fmt.Errorf("правила или таблица маршрутизации Linux TUN (%d) уже используются", routeTable)
		}
	}
	routes, err := netlink.RouteListFiltered(netlink.FAMILY_ALL, &netlink.Route{Table: routeTable}, netlink.RT_FILTER_TABLE)
	if err != nil {
		return fmt.Errorf("не удалось проверить таблицу маршрутизации Linux TUN: %w", err)
	}
	if len(routes) != 0 {
		return fmt.Errorf("таблица маршрутизации Linux TUN (%d) уже используется", routeTable)
	}
	return nil
}
