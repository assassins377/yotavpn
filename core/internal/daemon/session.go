package daemon

import (
	"encoding/json"
	"strings"
	"sync"

	"github.com/assassins377/yotavpn/core/yotacore"
)

const (
	StateStopped  = "stopped"
	StateStarting = "starting"
	StateRunning  = "running"
	StateStopping = "stopping"
	StateError    = "error"

	codeInvalidConfig = "invalid_config"
	codeStartFailed   = "start_failed"
	codeStopFailed    = "stop_failed"
	codeOverloaded    = "overloaded"

	maxQueuedOps = 8
)

// Snapshot is the daemon session state published to clients.
type Snapshot struct {
	State     string
	Port      int
	LastError string
}

// Wire returns the status object from the IPC spec. The port is present only
// while running, and lastError only when it is non-empty.
func (s Snapshot) Wire() map[string]any {
	out := map[string]any{"state": s.State}
	if s.State == StateRunning && s.Port >= 1 && s.Port <= 65535 {
		out["diagnosticsPort"] = s.Port
	}
	if s.LastError != "" {
		out["lastError"] = s.LastError
	}
	return out
}

// Error is a protocol failure returned by Start and Stop.
type Error struct {
	Code    string
	Message string
}

func (e *Error) Error() string {
	if e == nil {
		return ""
	}
	return e.Message
}

type operationKind int

const (
	opStart operationKind = iota
	opStop
)

type operation struct {
	kind   operationKind
	config string
	done   chan result
}

type result struct {
	snap Snapshot
	err  *Error
}

// Session serializes start/stop and pushes status and log events.
// A nil engine uses yotacore. One session per process: the log callback is global.
type Session struct {
	workDir string
	engine  Engine

	mu      sync.Mutex
	state   string
	port    int
	lastErr string
	busy    bool
	pending []operation
	subs    map[chan Event]func()
}

// Event is one pushed notification. Exactly one of Status and Log is set.
type Event struct {
	Status *Snapshot
	Log    *LogLine
}

// LogLine is a cleaned sing-box log record.
type LogLine struct {
	Level   string
	Message string
}

// New prepares a session. workDir is the only directory sing-box may use for cache files.
// A nil engine binds yotacore.
func New(workDir string, engine Engine) *Session {
	if engine == nil {
		engine = &yotaEngine{}
	}
	s := &Session{
		workDir: workDir,
		engine:  engine,
		state:   StateStopped,
		subs:    make(map[chan Event]func()),
	}
	yotacore.SetLogCallback(s.onLog)
	return s
}

// Shutdown stops the core, if it is running, and detaches the log callback.
func (s *Session) Shutdown() {
	_, _ = s.Stop()
	yotacore.SetLogCallback(nil)
}

// Snapshot returns the current state without waiting for the start/stop queue.
func (s *Session) Snapshot() Snapshot {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.snapLocked()
}

func (s *Session) snapLocked() Snapshot {
	return Snapshot{State: s.state, Port: s.port, LastError: s.lastErr}
}

// Subscribe registers for status and log events. onOverflow is called when the
// subscriber does not keep up; the subscription is then removed.
func (s *Session) Subscribe(onOverflow func()) (<-chan Event, func()) {
	ch := make(chan Event, 32)
	s.mu.Lock()
	s.subs[ch] = onOverflow
	s.mu.Unlock()
	return ch, func() { s.removeSub(ch) }
}

func (s *Session) removeSub(ch chan Event) {
	s.mu.Lock()
	delete(s.subs, ch)
	s.mu.Unlock()
}

// Start validates config before touching a running session, then stops and starts.
func (s *Session) Start(configJSON string) (Snapshot, *Error) {
	return s.enqueue(operation{kind: opStart, config: configJSON, done: make(chan result, 1)})
}

// Stop stops the session. A second stop while already stopped succeeds.
func (s *Session) Stop() (Snapshot, *Error) {
	return s.enqueue(operation{kind: opStop, done: make(chan result, 1)})
}

func (s *Session) enqueue(op operation) (Snapshot, *Error) {
	s.mu.Lock()
	depth := len(s.pending)
	if s.busy {
		depth++
	}
	if depth >= maxQueuedOps {
		snap := s.snapLocked()
		s.mu.Unlock()
		return snap, &Error{Code: codeOverloaded, Message: "Очередь подключения переполнена."}
	}
	if !s.busy {
		s.busy = true
		s.mu.Unlock()
		go s.loop(op)
	} else {
		s.pending = append(s.pending, op)
		s.mu.Unlock()
	}
	res := <-op.done
	op.config = ""
	return res.snap, res.err
}

func (s *Session) loop(op operation) {
	for {
		op.done <- s.execute(op)
		op.config = ""
		s.mu.Lock()
		if len(s.pending) == 0 {
			s.busy = false
			s.mu.Unlock()
			return
		}
		op = s.pending[0]
		s.pending = s.pending[1:]
		s.mu.Unlock()
	}
}

func (s *Session) execute(op operation) result {
	switch op.kind {
	case opStart:
		snap, err := s.doStart(op.config)
		return result{snap: snap, err: err}
	default:
		snap, err := s.doStop()
		return result{snap: snap, err: err}
	}
}

func (s *Session) doStart(config string) (Snapshot, *Error) {
	if err := Validate(config, s.workDir); err != nil {
		return s.Snapshot(), &Error{Code: codeInvalidConfig, Message: err.Error()}
	}
	if err := yotacore.Check(config); err != nil {
		return s.Snapshot(), &Error{Code: codeInvalidConfig, Message: err.Error()}
	}
	if s.Snapshot().State == StateRunning {
		s.set(StateStopping, 0, "")
		if err := s.engine.Stop(); err != nil {
			s.set(StateStopped, 0, err.Error())
		}
	}
	s.set(StateStarting, 0, "")
	port, err := s.engine.Start(s.workDir, config)
	if err != nil {
		s.set(StateError, 0, err.Error())
		return s.Snapshot(), &Error{Code: codeStartFailed, Message: err.Error()}
	}
	if port < 1 || port > 65535 {
		port = 0
	}
	s.set(StateRunning, port, "")
	return s.Snapshot(), nil
}

func (s *Session) doStop() (Snapshot, *Error) {
	if s.Snapshot().State == StateStopped {
		return s.Snapshot(), nil
	}
	s.set(StateStopping, 0, "")
	if err := s.engine.Stop(); err != nil {
		s.set(StateStopped, 0, err.Error())
		return s.Snapshot(), &Error{Code: codeStopFailed, Message: err.Error()}
	}
	s.set(StateStopped, 0, "")
	return s.Snapshot(), nil
}

func (s *Session) set(state string, port int, last string) {
	s.mu.Lock()
	if s.state == state && s.port == port && s.lastErr == last {
		s.mu.Unlock()
		return
	}
	s.state = state
	s.port = port
	s.lastErr = last
	snap := s.snapLocked()
	type dest struct {
		ch chan Event
		fn func()
	}
	subs := make([]dest, 0, len(s.subs))
	for ch, fn := range s.subs {
		subs = append(subs, dest{ch, fn})
	}
	s.mu.Unlock()
	ev := Event{Status: &snap}
	for _, sub := range subs {
		select {
		case sub.ch <- ev:
		default:
			s.removeSub(sub.ch)
			if sub.fn != nil {
				sub.fn()
			}
		}
	}
}

func (s *Session) onLog(level, message string) {
	message = strings.ReplaceAll(message, "\n", " ")
	message = strings.ReplaceAll(message, "\r", " ")
	if level == "" {
		level = "info"
	}
	line := LogLine{Level: level, Message: message}
	s.mu.Lock()
	type dest struct {
		ch chan Event
		fn func()
	}
	subs := make([]dest, 0, len(s.subs))
	for ch, fn := range s.subs {
		subs = append(subs, dest{ch, fn})
	}
	s.mu.Unlock()
	ev := Event{Log: &line}
	for _, sub := range subs {
		select {
		case sub.ch <- ev:
		default:
			s.removeSub(sub.ch)
			if sub.fn != nil {
				sub.fn()
			}
		}
	}
}

// MarshalEvent encodes one pushed event as a single NDJSON line, including the newline.
func MarshalEvent(ev Event) ([]byte, error) {
	var payload any
	switch {
	case ev.Status != nil:
		payload = struct {
			Event string         `json:"event"`
			Data  map[string]any `json:"data"`
		}{Event: "status", Data: ev.Status.Wire()}
	case ev.Log != nil:
		payload = struct {
			Event string `json:"event"`
			Data  struct {
				Level   string `json:"level"`
				Message string `json:"message"`
			} `json:"data"`
		}{Event: "log", Data: struct {
			Level   string `json:"level"`
			Message string `json:"message"`
		}{Level: ev.Log.Level, Message: ev.Log.Message}}
	default:
		return nil, nil
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	return append(body, '\n'), nil
}

// queueDepth reports the running operation plus the ones waiting behind it.
func (s *Session) queueDepth() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	n := len(s.pending)
	if s.busy {
		n++
	}
	return n
}
