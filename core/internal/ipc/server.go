package ipc

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"net"
	"runtime"
	"sync"
	"time"

	"github.com/assassins377/yotavpn/core/internal/daemon"
	"github.com/assassins377/yotavpn/core/yotacore"
)

const (
	codeHandshake     = "handshake_required"
	codeProtoMismatch = "proto_mismatch"
	codeInvalid       = "invalid_request"
	codeUnknown       = "unknown_method"
	codeOverloaded    = "overloaded"

	maxInFlight = 8
)

// Status is the snapshot the server returns to a client.
type Status struct {
	State           string
	DiagnosticsPort int
	LastError       string
}

func (s Status) wire() map[string]any {
	return daemon.Snapshot{State: s.State, Port: s.DiagnosticsPort, LastError: s.LastError}.Wire()
}

// RPCError is a coded protocol failure.
type RPCError struct {
	Code    string
	Message string
}

// Controller is the session behind the IPC server.
type Controller interface {
	Snapshot() Status
	Start(configJSON string) (Status, *RPCError)
	Stop() (Status, *RPCError)
	Subscribe(onOverflow func()) (<-chan daemon.Event, func())
}

// Server speaks the NDJSON protocol on accepted connections.
type Server struct {
	Control      Controller
	HelloTimeout time.Duration
}

// Serve accepts connections until the listener fails. At most four are served
// at once; the rest are closed without being read.
func (s *Server) Serve(ctx context.Context, ln net.Listener) error {
	sem := make(chan struct{}, 4)
	for {
		conn, err := ln.Accept()
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			return err
		}
		select {
		case sem <- struct{}{}:
			go func() {
				defer func() { <-sem }()
				s.ServeConn(ctx, conn)
			}()
		default:
			conn.Close()
		}
	}
}

// ServeConn handles one client until the connection closes.
func (s *Server) ServeConn(ctx context.Context, conn net.Conn) {
	connCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer conn.Close()
	go func() {
		select {
		case <-ctx.Done():
			conn.Close()
		case <-connCtx.Done():
		}
	}()

	timeout := s.HelloTimeout
	if timeout <= 0 {
		timeout = 5 * time.Second
	}
	helloTimer := time.AfterFunc(timeout, func() { conn.Close() })
	defer helloTimer.Stop()

	out := make(chan []byte, 32)
	go writeLoop(connCtx, conn, out)
	send := func(p []byte) {
		if len(p) == 0 {
			return
		}
		select {
		case <-connCtx.Done():
		case out <- p:
		default:
			cancel()
			conn.Close()
		}
	}

	var (
		mu       sync.Mutex
		inflight = map[uint64]struct{}{}
		hello    bool
		unsub    func()
	)
	defer func() {
		if unsub != nil {
			unsub()
		}
	}()

	reader := bufio.NewReader(conn)
	for {
		frame, err := ReadFrame(reader)
		if err != nil {
			return
		}
		req, err := parseRequest(frame)
		if err != nil {
			return
		}
		if req.method == "" || req.badID {
			if req.badID {
				send(errorLine(nil, codeInvalid, "Некорректный id запроса."))
			} else {
				send(errorLine(&req.id, codeInvalid, "Некорректный запрос."))
			}
			continue
		}

		mu.Lock()
		if _, exists := inflight[req.id]; exists {
			mu.Unlock()
			send(errorLine(&req.id, codeInvalid, "Повторный id."))
			continue
		}
		if len(inflight) >= maxInFlight {
			mu.Unlock()
			send(errorLine(&req.id, codeOverloaded, "Слишком много запросов."))
			continue
		}
		inflight[req.id] = struct{}{}
		mu.Unlock()

		finish := func() {
			mu.Lock()
			delete(inflight, req.id)
			mu.Unlock()
		}

		if req.method == "hello" {
			body, ok := s.hello(req)
			send(body)
			finish()
			if ok {
				helloTimer.Stop()
				mu.Lock()
				first := !hello
				hello = true
				mu.Unlock()
				if first {
					events, cancelSub := s.Control.Subscribe(func() {
						cancel()
						conn.Close()
					})
					unsub = cancelSub
					send(statusLine(s.Control.Snapshot()))
					go func() {
						for {
							select {
							case <-connCtx.Done():
								return
							case ev, ok := <-events:
								if !ok {
									return
								}
								line, err := daemon.MarshalEvent(ev)
								if err != nil || len(line) == 0 {
									continue
								}
								send(line)
							}
						}
					}()
				}
			}
			continue
		}

		mu.Lock()
		ready := hello
		mu.Unlock()
		if !ready {
			send(errorLine(&req.id, codeHandshake, "Сначала вызовите hello."))
			finish()
			continue
		}

		go func() {
			defer finish()
			send(s.dispatch(req))
		}()
	}
}

func (s *Server) hello(req request) ([]byte, bool) {
	var params struct {
		Proto *int `json:"proto"`
	}
	if len(req.params) > 0 && string(req.params) != "null" {
		if err := json.Unmarshal(req.params, &params); err != nil {
			return errorLine(&req.id, codeInvalid, "Некорректный запрос."), false
		}
	}
	if params.Proto == nil || *params.Proto != 1 {
		return errorLine(&req.id, codeProtoMismatch, "Нужен протокол версии 1."), false
	}
	snap := s.Control.Snapshot()
	result := snap.wire()
	result["proto"] = 1
	result["daemon"] = daemon.Version
	addCoreVersion(result)
	result["platform"] = runtime.GOOS
	result["capabilities"] = []string{"tun", "resources"}
	return resultLine(req.id, result), true
}

func addCoreVersion(result map[string]any) {
	build := yotacore.CurrentCoreBuild()
	result["core"] = yotacore.SingBoxVersion
	result["coreFork"] = build.Fork
	result["coreExperimental"] = build.Experimental
}

func (s *Server) dispatch(req request) []byte {
	switch req.method {
	case "start":
		return s.start(req)
	case "stop":
		snap, err := s.Control.Stop()
		if err != nil {
			return errorLine(&req.id, err.Code, err.Message)
		}
		return resultLine(req.id, map[string]any{"state": snap.State})
	case "resources":
		return resultLine(req.id, processResources())
	case "status":
		return resultLine(req.id, s.Control.Snapshot().wire())
	case "version":
		result := map[string]any{"daemon": daemon.Version, "protocol": 1}
		addCoreVersion(result)
		return resultLine(req.id, result)
	default:
		return errorLine(&req.id, codeUnknown, "Неизвестный метод.")
	}
}

func (s *Server) start(req request) []byte {
	var params struct {
		Config json.RawMessage `json:"config"`
		Mode   *string         `json:"mode"`
	}
	if len(req.params) == 0 || string(req.params) == "null" {
		return errorLine(&req.id, codeInvalid, "Некорректный запрос.")
	}
	if err := json.Unmarshal(req.params, &params); err != nil {
		return errorLine(&req.id, codeInvalid, "Некорректный запрос.")
	}
	mode := "connect"
	if params.Mode != nil {
		mode = *params.Mode
	}
	if mode != "connect" && mode != "reconnect" {
		return errorLine(&req.id, codeInvalid, "Неизвестный режим запуска.")
	}
	raw := bytes.TrimSpace(params.Config)
	if len(raw) == 0 || raw[0] != '{' {
		return errorLine(&req.id, codeInvalid, "Конфиг должен быть объектом.")
	}
	snap, err := s.Control.Start(string(raw))
	if err != nil {
		return errorLine(&req.id, err.Code, err.Message)
	}
	return resultLine(req.id, snap.wire())
}

func writeLoop(ctx context.Context, conn net.Conn, out <-chan []byte) {
	writer := bufio.NewWriter(conn)
	for {
		select {
		case <-ctx.Done():
			return
		case p := <-out:
			if _, err := writer.Write(p); err != nil {
				return
			}
			if err := writer.Flush(); err != nil {
				return
			}
		}
	}
}

func resultLine(id uint64, result any) []byte {
	body, err := json.Marshal(struct {
		ID     uint64 `json:"id"`
		Result any    `json:"result"`
	}{ID: id, Result: result})
	if err != nil {
		return errorLine(&id, "internal", "Внутренняя ошибка демона.")
	}
	return append(body, '\n')
}

func statusLine(snap Status) []byte {
	body, err := daemon.MarshalEvent(daemon.Event{Status: &daemon.Snapshot{
		State: snap.State, Port: snap.DiagnosticsPort, LastError: snap.LastError,
	}})
	if err != nil {
		return nil
	}
	return body
}

func errorLine(id *uint64, code, message string) []byte {
	payload := struct {
		ID    *uint64 `json:"id"`
		Error struct {
			Code    string `json:"code"`
			Message string `json:"message"`
		} `json:"error"`
	}{ID: id}
	payload.Error.Code = code
	payload.Error.Message = message
	body, err := json.Marshal(payload)
	if err != nil {
		return []byte("{\"id\":null,\"error\":{\"code\":\"internal\",\"message\":\"Внутренняя ошибка демона.\"}}\n")
	}
	return append(body, '\n')
}

// coreVersion is set from yotacore without importing it twice in hello text.
