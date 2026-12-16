package daemon

import (
	"sync"
	"testing"
	"time"
)

const validMixed = `{
  "log": {"level": "error"},
  "inbounds": [{"type": "mixed", "tag": "in", "listen": "127.0.0.1", "listen_port": 1}],
  "outbounds": [{"type": "direct", "tag": "direct"}]
}`

type scriptEngine struct {
	mu      sync.Mutex
	startFn func(dir, cfg string) (int, error)
	stopFn  func() error
	starts  int
	stops   int
}

func (e *scriptEngine) Start(dir, cfg string) (int, error) {
	e.mu.Lock()
	e.starts++
	fn := e.startFn
	e.mu.Unlock()
	if fn == nil {
		return 1, nil
	}
	return fn(dir, cfg)
}

func (e *scriptEngine) Stop() error {
	e.mu.Lock()
	e.stops++
	fn := e.stopFn
	e.mu.Unlock()
	if fn == nil {
		return nil
	}
	return fn()
}

func (e *scriptEngine) counts() (int, int) {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.starts, e.stops
}

func TestStartStopQueue(t *testing.T) {
	entered := make(chan struct{})
	release := make(chan struct{})
	var once sync.Once
	engine := &scriptEngine{
		startFn: func(string, string) (int, error) {
			once.Do(func() { close(entered) })
			<-release
			return 9, nil
		},
	}
	session := New(t.TempDir(), engine)
	defer session.Shutdown()

	go func() { _, _ = session.Start(validMixed) }()
	select {
	case <-entered:
	case <-time.After(20 * time.Second):
		t.Fatal("start did not reach the engine")
	}
	stopped := make(chan struct{})
	go func() {
		_, _ = session.Stop()
		close(stopped)
	}()
	select {
	case <-stopped:
		t.Fatal("stop finished while start was still running")
	case <-time.After(150 * time.Millisecond):
	}
	close(release)
	select {
	case <-stopped:
	case <-time.After(20 * time.Second):
		t.Fatal("stop did not finish")
	}
	starts, stops := engine.counts()
	if starts != 1 || stops != 1 {
		t.Fatalf("starts %d stops %d", starts, stops)
	}
	if session.Snapshot().State != StateStopped {
		t.Fatal(session.Snapshot().State)
	}
}

func TestInvalidConfigKeepsRunningSession(t *testing.T) {
	engine := &scriptEngine{startFn: func(string, string) (int, error) { return 7, nil }}
	session := New(t.TempDir(), engine)
	defer session.Shutdown()
	if _, err := session.Start(validMixed); err != nil {
		t.Fatal(err)
	}
	if session.Snapshot().State != StateRunning || session.Snapshot().Port != 7 {
		t.Fatal(session.Snapshot())
	}
	_, err := session.Start(`{"inbounds":[{"type":"mixed","tag":"in","listen":"0.0.0.0","listen_port":1}],"outbounds":[{"type":"direct","tag":"direct"}]}`)
	if err == nil || err.Code != codeInvalidConfig {
		t.Fatal(err)
	}
	starts, stops := engine.counts()
	if starts != 1 || stops != 0 {
		t.Fatalf("starts %d stops %d", starts, stops)
	}
	if session.Snapshot().State != StateRunning {
		t.Fatal(session.Snapshot().State)
	}
}

func TestQueueOverflow(t *testing.T) {
	release := make(chan struct{})
	engine := &scriptEngine{startFn: func(string, string) (int, error) {
		<-release
		return 1, nil
	}}
	session := New(t.TempDir(), engine)
	defer session.Shutdown()
	defer close(release)
	var wg sync.WaitGroup
	for i := 0; i < maxQueuedOps; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, _ = session.Start(validMixed)
		}()
	}
	deadline := time.Now().Add(20 * time.Second)
	for session.queueDepth() < maxQueuedOps && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	if session.queueDepth() < maxQueuedOps {
		t.Fatalf("depth %d", session.queueDepth())
	}
	_, err := session.Start(validMixed)
	if err == nil || err.Code != codeOverloaded {
		t.Fatal(err)
	}
}

func TestCheckRejectsBrokenConfig(t *testing.T) {
	engine := &scriptEngine{}
	session := New(t.TempDir(), engine)
	defer session.Shutdown()
	_, err := session.Start(`{"inbounds":[{"type":"not-a-real-inbound","tag":"in"}],"outbounds":[{"type":"direct","tag":"direct"}]}`)
	if err == nil || err.Code != codeInvalidConfig {
		t.Fatal(err)
	}
	if starts, _ := engine.counts(); starts != 0 {
		t.Fatal(starts)
	}
}
