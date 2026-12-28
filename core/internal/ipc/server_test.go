package ipc

import (
	"bufio"
	"encoding/json"
	"net"
	"runtime"
	"sync"
	"testing"
	"time"

	"github.com/assassins377/yotavpn/core/internal/daemon"
)

type fakeControl struct {
	mu      sync.Mutex
	status  Status
	start   func(string) (Status, *RPCError)
	stop    func() (Status, *RPCError)
	events  chan daemon.Event
	release chan struct{}
}

func (f *fakeControl) Snapshot() Status {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.status
}

func (f *fakeControl) Start(config string) (Status, *RPCError) {
	if f.release != nil {
		<-f.release
	}
	if f.start != nil {
		return f.start(config)
	}
	f.mu.Lock()
	f.status = Status{State: "running", DiagnosticsPort: 9}
	f.mu.Unlock()
	return f.status, nil
}

func (f *fakeControl) Stop() (Status, *RPCError) {
	if f.stop != nil {
		return f.stop()
	}
	f.mu.Lock()
	f.status = Status{State: "stopped"}
	f.mu.Unlock()
	return f.status, nil
}

func (f *fakeControl) Subscribe(func()) (<-chan daemon.Event, func()) {
	if f.events == nil {
		f.events = make(chan daemon.Event, 4)
	}
	return f.events, func() {}
}

func TestHelloAndPush(t *testing.T) {
	ctrl := &fakeControl{status: Status{State: "stopped"}, events: make(chan daemon.Event, 4)}
	left, right := net.Pipe()
	defer left.Close()
	peer := newPeer(t, left)
	go (&Server{Control: ctrl}).ServeConn(t.Context(), right)

	peer.write(`{"id":2,"method":"status"}`)
	resp := peer.read()
	if resp["error"].(map[string]any)["code"] != "handshake_required" {
		t.Fatal(resp)
	}
	peer.write(`{"id":1,"method":"hello","params":{"proto":1}}`)
	hello := peer.read()
	result := hello["result"].(map[string]any)
	if result["proto"].(float64) != 1 || result["state"] != "stopped" {
		t.Fatal(hello)
	}
	caps := result["capabilities"].([]any)
	if len(caps) != 2 || caps[0] != "tun" || caps[1] != "resources" {
		t.Fatal(caps)
	}
	status := peer.read()
	if status["event"] != "status" {
		t.Fatal(status)
	}
	peer.write(`{"id":4,"method":"resources"}`)
	metrics := peer.read()["result"].(map[string]any)
	for key, value := range metrics {
		number, ok := value.(float64)
		if (key != "cpuUs" && key != "rssBytes") || !ok || number < 0 {
			t.Fatal(metrics)
		}
	}
	if runtime.GOOS == "linux" || runtime.GOOS == "windows" {
		if metrics["cpuUs"] == nil || metrics["rssBytes"] == nil || metrics["rssBytes"].(float64) <= 0 {
			t.Fatal(metrics)
		}
	}
	peer.write(`{"id":3,"method":"version"}`)
	version := peer.read()["result"].(map[string]any)
	for _, key := range []string{"core", "coreFork", "coreExperimental"} {
		if result[key] == nil || version[key] != result[key] {
			t.Fatalf("inconsistent %s: %v / %v", key, result, version)
		}
	}
	ctrl.events <- daemon.Event{Log: &daemon.LogLine{Level: "warn", Message: "line"}}
	logLine := peer.read()
	if logLine["event"] != "log" {
		t.Fatal(logLine)
	}
}

func TestDuplicateID(t *testing.T) {
	release := make(chan struct{})
	defer close(release)
	ctrl := &fakeControl{status: Status{State: "stopped"}, release: release}
	left, right := net.Pipe()
	defer left.Close()
	peer := newPeer(t, left)
	go (&Server{Control: ctrl, HelloTimeout: time.Hour}).ServeConn(t.Context(), right)
	peer.write(`{"id":1,"method":"hello","params":{"proto":1}}`)
	peer.read()
	peer.read()
	peer.write(`{"id":7,"method":"start","params":{"config":{"log":{}},"mode":"reconnect"}}`)
	peer.write(`{"id":7,"method":"status"}`)
	msg := peer.read()
	errObj, ok := msg["error"].(map[string]any)
	if !ok || errObj["code"] != "invalid_request" {
		t.Fatal(msg)
	}
}

type chanListener struct {
	ch   chan net.Conn
	done chan struct{}
}

func (l *chanListener) Accept() (net.Conn, error) {
	select {
	case conn := <-l.ch:
		return conn, nil
	case <-l.done:
		return nil, net.ErrClosed
	}
}
func (l *chanListener) Close() error   { close(l.done); return nil }
func (l *chanListener) Addr() net.Addr { return pipeAddr("mem") }

type pipeAddr string

func (a pipeAddr) Network() string { return "mem" }
func (a pipeAddr) String() string  { return string(a) }

func TestFifthConnectionClosed(t *testing.T) {
	ln := &chanListener{ch: make(chan net.Conn), done: make(chan struct{})}
	ctx := t.Context()
	go (&Server{Control: &fakeControl{status: Status{State: "stopped"}}}).Serve(ctx, ln)
	var clients []net.Conn
	for i := 0; i < 5; i++ {
		client, server := net.Pipe()
		clients = append(clients, client)
		ln.ch <- server
		time.Sleep(20 * time.Millisecond)
	}
	t.Cleanup(func() {
		for _, c := range clients {
			c.Close()
		}
		ln.Close()
	})
	_ = clients[4].SetReadDeadline(time.Now().Add(time.Second))
	buf := make([]byte, 1)
	if _, err := clients[4].Read(buf); err == nil {
		t.Fatal("fifth connection stayed open")
	}
}

type peer struct {
	t *testing.T
	c net.Conn
	r *bufio.Reader
}

func newPeer(t *testing.T, conn net.Conn) *peer {
	return &peer{t: t, c: conn, r: bufio.NewReader(conn)}
}

func (p *peer) write(line string) {
	p.t.Helper()
	if _, err := p.c.Write([]byte(line + "\n")); err != nil {
		p.t.Fatal(err)
	}
}

func (p *peer) read() map[string]any {
	p.t.Helper()
	_ = p.c.SetReadDeadline(time.Now().Add(5 * time.Second))
	frame, err := ReadFrame(p.r)
	if err != nil {
		p.t.Fatal(err)
	}
	var msg map[string]any
	if err := json.Unmarshal(frame, &msg); err != nil {
		p.t.Fatal(err, string(frame))
	}
	return msg
}
