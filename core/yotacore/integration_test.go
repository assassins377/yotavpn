//go:build with_clash_api

package yotacore

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestCoreStartStopRestartAndBusyPort(t *testing.T) {
	stop := useCore(t)
	defer stop()

	port := freePort(t)
	clash := freePort(t)
	started := time.Now()
	if err := startMixed(t, port, clash); err != nil {
		t.Fatal(err)
	}
	t.Logf("start %s", time.Since(started))
	if Status() != StatusRunning {
		t.Fatalf("status %s", Status())
	}
	if err := clashGet(clash, "/version"); err != nil {
		t.Fatal(err)
	}
	stopped := time.Now()
	if err := Stop(); err != nil {
		t.Fatal(err)
	}
	t.Logf("stop %s", time.Since(stopped))
	if Status() != StatusStopped {
		t.Fatalf("status %s", Status())
	}
	assertPortFree(t, port)

	if err := startMixed(t, port, clash); err != nil {
		t.Fatalf("restart: %v", err)
	}
	if err := Stop(); err != nil {
		t.Fatal(err)
	}

	busy, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer busy.Close()
	busyPort := busy.Addr().(*net.TCPAddr).Port
	if err := startMixed(t, busyPort, freePort(t)); err == nil {
		t.Fatal("start on a busy port succeeded")
	}
	if err := Stop(); err != nil {
		t.Fatal(err)
	}
	if Status() == StatusRunning {
		t.Fatal("core left running after a failed start")
	}
}

func TestCoreRejectsBadConfigAndDeadServer(t *testing.T) {
	stop := useCore(t)
	defer stop()
	if err := Check("{"); err == nil {
		t.Fatal("broken json accepted")
	}
	if err := Start("{"); err == nil {
		t.Fatal("broken json started")
	}
	if err := Stop(); err != nil {
		t.Fatal(err)
	}

	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	got := make(chan struct{}, 1)
	go func() {
		conn, err := listener.Accept()
		if err == nil {
			got <- struct{}{}
			conn.Close()
		}
	}()
	proxy := freePort(t)
	closed := freePort(t)
	config := fmt.Sprintf(`{
	  "log": {"level": "error"},
	  "inbounds": [{"type": "mixed", "tag": "in", "listen": "127.0.0.1", "listen_port": %d}],
	  "outbounds": [
	    {"type": "hysteria2", "tag": "proxy", "server": "127.0.0.1", "server_port": %d, "password": "pw",
	      "tls": {"enabled": true, "server_name": "dead.example", "insecure": true}},
	    {"type": "direct", "tag": "direct"}
	  ],
	  "route": {"final": "proxy", "auto_detect_interface": true}
	}`, proxy, closed)
	if err := Start(config); err != nil {
		t.Fatal(err)
	}
	client, err := socksDial(fmt.Sprintf("127.0.0.1:%d", proxy), listener.Addr().String())
	if err == nil {
		client.Close()
		t.Fatal("dead server was reachable through the proxy")
	}
	select {
	case <-got:
		t.Fatal("traffic reached the local service directly")
	case <-time.After(300 * time.Millisecond):
	}
}

func TestCoreAppliesRejectDirectAndLocalRuleSet(t *testing.T) {
	stop := useCore(t)
	defer stop()
	dir := t.TempDir()
	path := filepath.Join(dir, "block.srs")
	if err := os.WriteFile(path, mustRuleSet(t, "setblock.test"), 0o600); err != nil {
		t.Fatal(err)
	}
	service, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer service.Close()
	go func() {
		for {
			conn, err := service.Accept()
			if err != nil {
				return
			}
			_, _ = conn.Write([]byte("ok"))
			conn.Close()
		}
	}()
	proxy := freePort(t)
	clash := freePort(t)
	body, err := json.Marshal(map[string]any{
		"log":      map[string]any{"level": "error"},
		"inbounds": []any{map[string]any{"type": "mixed", "tag": "in", "listen": "127.0.0.1", "listen_port": proxy}},
		"outbounds": []any{
			map[string]any{"type": "direct", "tag": "direct"},
		},
		"route": map[string]any{
			"rules": []any{
				map[string]any{"ip_cidr": []string{"203.0.113.10/32"}, "action": "reject"},
				map[string]any{"rule_set": []string{"block"}, "action": "reject"},
			},
			"final":                 "direct",
			"auto_detect_interface": true,
			"rule_set": []any{map[string]any{
				"type": "local", "tag": "block", "format": "binary", "path": filepath.ToSlash(path),
			}},
		},
		"experimental": map[string]any{
			"cache_file": map[string]any{"enabled": false},
			"clash_api":  map[string]any{"external_controller": fmt.Sprintf("127.0.0.1:%d", clash), "secret": "test-secret"},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := StartWith(t.Context(), string(body), StartOptions{WorkingDir: dir, TempDir: dir}); err != nil {
		t.Fatal(err)
	}
	if _, err := socksDial(fmt.Sprintf("127.0.0.1:%d", proxy), "203.0.113.10:80"); err == nil {
		t.Fatal("rejected address was connected")
	}
	if _, err := socksDial(fmt.Sprintf("127.0.0.1:%d", proxy), "setblock.test:80"); err == nil {
		t.Fatal("rule-set domain was connected")
	}
	conn, err := socksDial(fmt.Sprintf("127.0.0.1:%d", proxy), service.Addr().String())
	if err != nil {
		t.Fatalf("direct: %v", err)
	}
	buf := make([]byte, 2)
	_, _ = io.ReadFull(conn, buf)
	conn.Close()
	if string(buf) != "ok" {
		t.Fatalf("payload %q", buf)
	}
	if err := clashGet(clash, "/proxies/direct"); err != nil {
		t.Fatal(err)
	}
}

func TestCoreProbeSessionReleasesItsPort(t *testing.T) {
	stop := useCore(t)
	defer stop()
	clash := freePort(t)
	config := fmt.Sprintf(`{
	  "log": {"level": "error"},
	  "outbounds": [{"type": "direct", "tag": "direct"}],
	  "route": {"final": "direct"},
	  "experimental": {
	    "cache_file": {"enabled": false},
	    "clash_api": {"external_controller": "127.0.0.1:%d", "secret": "test-secret"}
	  }
	}`, clash)
	if err := Start(config); err != nil {
		t.Fatal(err)
	}
	if err := clashGet(clash, "/proxies"); err != nil {
		t.Fatal(err)
	}
	if err := Stop(); err != nil {
		t.Fatal(err)
	}
	assertPortFree(t, clash)
}

func TestCoreStartStopCycles(t *testing.T) {
	stop := useCore(t)
	defer stop()
	const cycles = 100
	started := time.Now()
	for i := 0; i < cycles; i++ {
		port := freePort(t)
		if err := startMixed(t, port, freePort(t)); err != nil {
			t.Fatalf("cycle %d start: %v", i, err)
		}
		if err := Stop(); err != nil {
			t.Fatalf("cycle %d stop: %v", i, err)
		}
	}
	t.Logf("%d start/stop cycles in %s", cycles, time.Since(started))
}

func useCore(t *testing.T) func() {
	t.Helper()
	if err := Stop(); err != nil {
		t.Fatal(err)
	}
	return func() {
		if err := Stop(); err != nil {
			t.Errorf("cleanup stop: %v", err)
		}
	}
}

func startMixed(t *testing.T, proxy, clash int) error {
	t.Helper()
	config := fmt.Sprintf(`{
	  "log": {"level": "error"},
	  "inbounds": [{"type": "mixed", "tag": "in", "listen": "127.0.0.1", "listen_port": %d}],
	  "outbounds": [{"type": "direct", "tag": "direct"}],
	  "route": {"final": "direct", "auto_detect_interface": true},
	  "experimental": {
	    "cache_file": {"enabled": false},
	    "clash_api": {"external_controller": "127.0.0.1:%d", "secret": "test-secret"}
	  }
	}`, proxy, clash)
	return Start(config)
}

func freePort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	ln.Close()
	return port
}

func assertPortFree(t *testing.T, port int) {
	t.Helper()
	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		t.Fatalf("port %d still busy: %v", port, err)
	}
	ln.Close()
}

func clashGet(port int, path string) error {
	req, err := http.NewRequest(http.MethodGet, fmt.Sprintf("http://127.0.0.1:%d%s", port, path), nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer test-secret")
	client := http.Client{Timeout: 3 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("clash %s: %s %s", path, resp.Status, bytes.TrimSpace(body))
	}
	return nil
}

func socksDial(proxy, dest string) (net.Conn, error) {
	conn, err := net.DialTimeout("tcp", proxy, 2*time.Second)
	if err != nil {
		return nil, err
	}
	conn.SetDeadline(time.Now().Add(2 * time.Second))
	if _, err = conn.Write([]byte{5, 1, 0}); err != nil {
		conn.Close()
		return nil, err
	}
	greeting := make([]byte, 2)
	if _, err = io.ReadFull(conn, greeting); err != nil {
		conn.Close()
		return nil, err
	}
	if greeting[0] != 5 || greeting[1] != 0 {
		conn.Close()
		return nil, fmt.Errorf("socks greeting %v", greeting)
	}
	host, portText, err := net.SplitHostPort(dest)
	if err != nil {
		conn.Close()
		return nil, err
	}
	port, err := parsePort(portText)
	if err != nil {
		conn.Close()
		return nil, err
	}
	req := []byte{5, 1, 0}
	if ip := net.ParseIP(host); ip != nil && ip.To4() != nil {
		req = append(req, 1)
		req = append(req, ip.To4()...)
	} else {
		if len(host) > 255 {
			conn.Close()
			return nil, fmt.Errorf("host too long")
		}
		req = append(req, 3, byte(len(host)))
		req = append(req, host...)
	}
	req = append(req, byte(port>>8), byte(port))
	if _, err = conn.Write(req); err != nil {
		conn.Close()
		return nil, err
	}
	hdr := make([]byte, 4)
	if _, err = io.ReadFull(conn, hdr); err != nil {
		conn.Close()
		return nil, err
	}
	var extra int
	switch hdr[3] {
	case 1:
		extra = 6
	case 4:
		extra = 18
	case 3:
		lenBuf := make([]byte, 1)
		if _, err = io.ReadFull(conn, lenBuf); err != nil {
			conn.Close()
			return nil, err
		}
		extra = int(lenBuf[0]) + 2
	default:
		conn.Close()
		return nil, fmt.Errorf("socks atyp %d", hdr[3])
	}
	if _, err = io.ReadFull(conn, make([]byte, extra)); err != nil {
		conn.Close()
		return nil, err
	}
	if hdr[1] != 0 {
		conn.Close()
		return nil, fmt.Errorf("socks status %d", hdr[1])
	}
	return conn, nil
}

func parsePort(text string) (int, error) {
	var port int
	for _, ch := range text {
		if ch < '0' || ch > '9' {
			return 0, fmt.Errorf("port %s", text)
		}
		port = port*10 + int(ch-'0')
	}
	if port < 1 || port > 65535 {
		return 0, fmt.Errorf("port %s", text)
	}
	return port, nil
}
