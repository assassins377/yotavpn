//go:build linux

package mobile

import (
	"sync"

	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/control"
	E "github.com/sagernet/sing/common/exceptions"
	"github.com/sagernet/sing/common/logger"
	"github.com/sagernet/sing/common/x/list"
)

// InterfaceListener is handed to Kotlin; it reports default network changes
// (Wi-Fi <-> mobile data) coming from ConnectivityManager.
type InterfaceListener struct {
	m *defaultInterfaceMonitor
}

// UpdateDefaultInterface: index -1 means "no network".
func (l *InterfaceListener) UpdateDefaultInterface(name string, index int32, isExpensive bool, isConstrained bool) {
	if l.m != nil {
		l.m.update(name, index, isExpensive, isConstrained)
	}
}

var _ tun.DefaultInterfaceMonitor = (*defaultInterfaceMonitor)(nil)

// defaultInterfaceMonitor mirrors libbox's platformDefaultInterfaceMonitor.
type defaultInterfaceMonitor struct {
	w           *platform
	logger      logger.Logger
	access      sync.Mutex
	callbacks   list.List[tun.DefaultInterfaceUpdateCallback]
	myIfaces    []string
	current     *control.Interface
	initialized bool
	listener    *InterfaceListener
}

func (m *defaultInterfaceMonitor) Start() error {
	m.listener = &InterfaceListener{m: m}
	return m.w.p.StartDefaultInterfaceMonitor(m.listener)
}

func (m *defaultInterfaceMonitor) Close() error {
	if m.listener != nil {
		m.listener.m = nil
	}
	return m.w.p.CloseDefaultInterfaceMonitor()
}

func (m *defaultInterfaceMonitor) DefaultInterface() *control.Interface {
	m.access.Lock()
	defer m.access.Unlock()
	return m.current
}

func (m *defaultInterfaceMonitor) OverrideAndroidVPN() bool { return false }
func (m *defaultInterfaceMonitor) AndroidVPNEnabled() bool  { return false }

func (m *defaultInterfaceMonitor) RegisterCallback(cb tun.DefaultInterfaceUpdateCallback) *list.Element[tun.DefaultInterfaceUpdateCallback] {
	m.access.Lock()
	defer m.access.Unlock()
	return m.callbacks.PushBack(cb)
}

func (m *defaultInterfaceMonitor) UnregisterCallback(e *list.Element[tun.DefaultInterfaceUpdateCallback]) {
	m.access.Lock()
	defer m.access.Unlock()
	m.callbacks.Remove(e)
}

func (m *defaultInterfaceMonitor) RegisterMyInterface(name string) {
	m.access.Lock()
	defer m.access.Unlock()
	m.myIfaces = append(m.myIfaces, name)
}

func (m *defaultInterfaceMonitor) MyInterfaces() []string {
	m.access.Lock()
	defer m.access.Unlock()
	return append([]string(nil), m.myIfaces...)
}

func (m *defaultInterfaceMonitor) update(name string, index int32, isExpensive, isConstrained bool) {
	m.w.setNetworkFlags(isExpensive, isConstrained)
	nm := m.w.networkManager()
	if nm != nil {
		if err := nm.UpdateInterfaces(); err != nil {
			m.logger.Error(E.Cause(err, "update interfaces"))
		}
	}
	m.access.Lock()
	if index < 0 {
		m.current = nil
		m.initialized = true
		cbs := m.callbacks.Array()
		m.access.Unlock()
		m.logger.Info("default network lost")
		for _, cb := range cbs {
			cb(nil, 0)
		}
		return
	}
	var next *control.Interface
	if nm != nil {
		if iface, err := nm.InterfaceFinder().ByIndex(int(index)); err == nil {
			next = iface
		}
	}
	if next == nil {
		next = &control.Interface{Index: int(index), Name: name}
	}
	old := m.current
	m.current = next
	if m.initialized && old != nil && old.Name == next.Name && old.Index == next.Index {
		m.access.Unlock()
		return
	}
	m.initialized = true
	cbs := m.callbacks.Array()
	m.access.Unlock()
	for _, cb := range cbs {
		cb(next, 0)
	}
}
