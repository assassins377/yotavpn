package yotacore

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/transport/v2rayxhttp"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/common/tls"
)

const secretMarker = "xhttp-secret-marker-9f3a"

func TestForkAcceptsCurrentProtocolsAndXHTTP(t *testing.T) {
	uuid := "11111111-2222-3333-4444-555555555555"
	cases := map[string]string{
		"vless-tcp":              vless(uuid, ""),
		"vless-ws":               vless(uuid, `"transport":{"type":"ws","path":"/ws","headers":{"Host":"example.com"}}`),
		"vless-grpc":             vless(uuid, `"transport":{"type":"grpc","service_name":"svc"}`),
		"vless-http":             vless(uuid, `"transport":{"type":"http","host":["example.com"],"path":"/"}`),
		"vless-httpupgrade":      vless(uuid, `"transport":{"type":"httpupgrade","host":"example.com","path":"/"}`),
		"vless-xhttp-auto":       vless(uuid, `"transport":{"type":"xhttp","path":"/xh","mode":"auto"}`),
		"vless-xhttp-packet":     vless(uuid, `"tls":{"enabled":true,"server_name":"example.com"},"transport":{"type":"xhttp","path":"/xh","mode":"packet-up","host":"cdn.example.com","x_padding_bytes":"100-200","sc_max_each_post_bytes":"1000000","sc_min_posts_interval_ms":"30"}`),
		"vless-xhttp-stream-up":  vless(uuid, `"tls":{"enabled":true,"server_name":"example.com"},"transport":{"type":"xhttp","mode":"stream-up"}`),
		"vless-xhttp-stream-one": vless(uuid, `"tls":{"enabled":true,"server_name":"example.com"},"transport":{"type":"xhttp","mode":"stream-one"}`),
		"vmess": `{
			"type":"vmess","tag":"proxy","server":"example.com","server_port":443,
			"uuid":"` + uuid + `","security":"auto","alter_id":0
		}`,
		"trojan": `{
			"type":"trojan","tag":"proxy","server":"example.com","server_port":443,
			"password":"` + secretMarker + `",
			"tls":{"enabled":true,"server_name":"example.com"}
		}`,
		"shadowsocks": `{
			"type":"shadowsocks","tag":"proxy","server":"example.com","server_port":443,
			"method":"aes-128-gcm","password":"` + secretMarker + `"
		}`,
		"hysteria2": `{
			"type":"hysteria2","tag":"proxy","server":"example.com","server_port":443,
			"password":"` + secretMarker + `",
			"tls":{"enabled":true,"server_name":"example.com"}
		}`,
		"tuic": `{
			"type":"tuic","tag":"proxy","server":"example.com","server_port":443,
			"uuid":"` + uuid + `","password":"` + secretMarker + `",
			"tls":{"enabled":true,"server_name":"example.com"}
		}`,
	}
	for name, outbound := range cases {
		t.Run(name, func(t *testing.T) {
			if err := Check(boxDoc(outbound)); err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestForkRejectsUnsupportedXHTTP(t *testing.T) {
	uuid := "11111111-2222-3333-4444-555555555555"
	cases := map[string]string{
		"unknown-mode":     vless(uuid, `"transport":{"type":"xhttp","mode":"kcp"}`),
		"http3":            vless(uuid, `"tls":{"enabled":true,"server_name":"example.com","alpn":["h3"]},"transport":{"type":"xhttp","mode":"auto"}`),
		"stream-one-clear": vless(uuid, `"transport":{"type":"xhttp","mode":"stream-one"}`),
		"bad-padding":      vless(uuid, `"transport":{"type":"xhttp","x_padding_bytes":"later"}`),
	}
	for name, outbound := range cases {
		t.Run(name, func(t *testing.T) {
			if err := Check(boxDoc(outbound)); err == nil {
				t.Fatal("document accepted")
			}
		})
	}
}

func TestXHTTPClientRoundTripAndRejectedOptions(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.Contains(r.URL.RawQuery, secretMarker) || strings.Contains(r.Header.Get("Referer"), secretMarker) {
			t.Errorf("secret reached the server")
		}
		if r.Method == http.MethodGet {
			_, _ = io.WriteString(w, "down-ok")
			return
		}
		body, _ := io.ReadAll(io.LimitReader(r.Body, 64))
		if string(body) != "up-ok" {
			t.Errorf("upload %q", body)
		}
		w.WriteHeader(http.StatusOK)
	}))
	defer server.Close()

	client, err := v2rayxhttp.NewClient(
		context.Background(),
		N.SystemDialer,
		M.ParseSocksaddr(server.Listener.Addr().String()),
		option.V2RayXHTTPOptions{Path: "/xh", Mode: "packet-up"},
		nil,
	)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	conn, err := client.DialContext(ctx)
	if err != nil {
		t.Fatal(err)
	}
	buf := make([]byte, 7)
	if _, err = io.ReadFull(conn, buf); err != nil {
		t.Fatal(err)
	}
	if string(buf) != "down-ok" {
		t.Fatalf("download %q", buf)
	}
	if _, err = io.WriteString(conn, "up-ok"); err != nil {
		t.Fatal(err)
	}
	if err = conn.Close(); err != nil {
		t.Fatal(err)
	}

	if _, err = v2rayxhttp.NewClient(context.Background(), N.SystemDialer, M.ParseSocksaddr("example.com:443"), option.V2RayXHTTPOptions{Mode: "kcp"}, nil); err == nil {
		t.Fatal("unknown mode accepted")
	}
	h3 := protoTLS{protos: []string{"h3"}}
	if _, err = v2rayxhttp.NewClient(context.Background(), N.SystemDialer, M.ParseSocksaddr("example.com:443"), option.V2RayXHTTPOptions{Mode: "auto"}, h3); err == nil {
		t.Fatal("http3 accepted")
	}
	if _, err = v2rayxhttp.NewClient(context.Background(), N.SystemDialer, M.ParseSocksaddr("example.com:443"), option.V2RayXHTTPOptions{Mode: "stream-one"}, nil); err == nil {
		t.Fatal("cleartext stream-one accepted")
	}
}

// singBoxReplaceIsPublished reports the module selected by go.mod.
// A workspace or filesystem replace is the local lifecycle fix, not the
// published tag. The path itself is not logged.
func singBoxReplaceIsPublished() bool {
	info, ok := debug.ReadBuildInfo()
	if !ok {
		return true
	}
	for _, dep := range info.Deps {
		if dep.Path != singBoxModule {
			continue
		}
		if dep.Version == "(devel)" {
			return false
		}
		if dep.Replace == nil {
			return true
		}
		return dep.Replace.Path == forkModule
	}
	return true
}

// TestXHTTPCallerCancelLeavesDialBlocked records the published tag:
// cancel and Close leave the dial blocked. A local replace of the lifecycle
// fix must abort both instead.
func TestXHTTPCallerCancelLeavesDialBlocked(t *testing.T) {
	hold := make(chan struct{})
	var once sync.Once
	release := func() { once.Do(func() { close(hold) }) }
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		<-hold
	}))
	t.Cleanup(server.Close)
	t.Cleanup(release)

	client, err := v2rayxhttp.NewClient(
		context.Background(),
		N.SystemDialer,
		M.ParseSocksaddr(server.Listener.Addr().String()),
		option.V2RayXHTTPOptions{Path: "/", Mode: "packet-up"},
		nil,
	)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		_, dialErr := client.DialContext(ctx)
		done <- dialErr
	}()
	time.Sleep(150 * time.Millisecond)
	cancel()
	if singBoxReplaceIsPublished() {
		select {
		case err = <-done:
			t.Fatalf("caller cancel aborted the dial: %v", err)
		case <-time.After(400 * time.Millisecond):
		}
		client.Close()
		select {
		case err = <-done:
			t.Fatalf("Close aborted the in-flight dial: %v", err)
		case <-time.After(400 * time.Millisecond):
		}
	} else {
		select {
		case err = <-done:
			if err == nil {
				t.Fatal("dial succeeded after cancel")
			}
		case <-time.After(time.Second):
			t.Fatal("cancel left the dial blocked")
		}
		ctx2, cancel2 := context.WithCancel(context.Background())
		defer cancel2()
		done2 := make(chan error, 1)
		go func() {
			_, dialErr := client.DialContext(ctx2)
			done2 <- dialErr
		}()
		time.Sleep(50 * time.Millisecond)
		if err = client.Close(); err != nil {
			t.Fatal(err)
		}
		select {
		case err = <-done2:
			if err == nil {
				t.Fatal("dial succeeded after Close")
			}
		case <-time.After(time.Second):
			t.Fatal("Close left the dial blocked")
		}
		return
	}
	release()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("dial stayed blocked after the server handler returned")
	}
}

func TestXHTTPStartStopRestartCancelAndLogs(t *testing.T) {
	stop := useCore(t)
	defer stop()
	var logMu sync.Mutex
	var lines []string
	SetLogCallback(func(level, message string) {
		logMu.Lock()
		lines = append(lines, level+":"+message)
		logMu.Unlock()
	})
	defer SetLogCallback(nil)

	port := freePort(t)
	logPath := filepath.Join(t.TempDir(), "core.log")
	config := fmt.Sprintf(`{
	  "log": {"level": "debug", "output": %q},
	  "inbounds": [{"type": "mixed", "tag": "in", "listen": "127.0.0.1", "listen_port": %d}],
	  "outbounds": [{
	    "type": "trojan", "tag": "proxy", "server": "example.com", "server_port": 443,
	    "password": "%s",
	    "tls": {"enabled": true, "server_name": "example.com"},
	    "transport": {"type": "xhttp", "path": "/xh", "mode": "packet-up"}
	  }]
	}`, logPath, port, secretMarker)

	started := time.Now()
	if err := Start(config); err != nil {
		t.Fatal(err)
	}
	startElapsed := time.Since(started)
	runtime.GC()
	var mem runtime.MemStats
	runtime.ReadMemStats(&mem)
	t.Logf("xhttp start %s heapAlloc %d heapSys %d", startElapsed, mem.Alloc, mem.Sys)
	if Status() != StatusRunning {
		t.Fatalf("status %s", Status())
	}
	stopped := time.Now()
	if err := Stop(); err != nil {
		t.Fatal(err)
	}
	t.Logf("xhttp stop %s", time.Since(stopped))
	if Status() != StatusStopped {
		t.Fatalf("status %s", Status())
	}
	logMu.Lock()
	joined := strings.Join(lines, "\n")
	logMu.Unlock()
	if written, err := os.ReadFile(logPath); err == nil {
		joined += "\n" + string(written)
	}
	if strings.Contains(joined, secretMarker) {
		t.Fatalf("secret marker reached the log:\n%s", joined)
	}

	if err := Start(config); err != nil {
		t.Fatalf("restart: %v", err)
	}
	if err := Stop(); err != nil {
		t.Fatal(err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	err := StartWithContext(ctx, config)
	if Status() == StatusRunning {
		t.Fatal("cancelled context left the core running")
	}
	if err == nil {
		t.Fatal("start with a cancelled context succeeded")
	}
	if err = Stop(); err != nil {
		t.Fatal(err)
	}
}

func vless(uuid, extra string) string {
	body := `"type":"vless","tag":"proxy","server":"example.com","server_port":443,"uuid":"` + uuid + `"`
	if extra != "" {
		body += "," + extra
	}
	return "{" + body + "}"
}

func boxDoc(outbound string) string {
	return `{
	  "log": {"level": "error"},
	  "inbounds": [{"type": "mixed", "tag": "in", "listen": "127.0.0.1", "listen_port": 1080}],
	  "outbounds": [` + outbound + `,{"type":"direct","tag":"direct"}]
	}`
}

// protoTLS is enough for the option check. NewClient reads NextProtos and
// returns before a handshake when HTTP/3 is the only ALPN.
type protoTLS struct{ protos []string }

func (p protoTLS) ServerName() string                 { return "example.com" }
func (p protoTLS) SetServerName(string)               {}
func (p protoTLS) NextProtos() []string               { return p.protos }
func (p protoTLS) SetNextProtos([]string)             {}
func (p protoTLS) HandshakeTimeout() time.Duration    { return 0 }
func (p protoTLS) SetHandshakeTimeout(time.Duration)  {}
func (p protoTLS) STDConfig() (*tls.STDConfig, error) { return nil, nil }
func (p protoTLS) Client(net.Conn) (tls.Conn, error)  { return nil, nil }
func (p protoTLS) Clone() tls.Config                  { return p }
