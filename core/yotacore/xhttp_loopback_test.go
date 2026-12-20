//go:build with_clash_api

package yotacore

import (
	"encoding/pem"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	vlesswire "github.com/sagernet/sing-vmess/vless"
)

// The HTTP/2 fixture terminates VLESS locally. It never dials the requested target.
func TestXHTTPLoopbackCascade(t *testing.T) {
	const id = "11111111-2222-4333-8444-555555555555"
	const payload = "loopback-check"
	// A direct fallback would leave a connection queued on this listener.
	target, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer target.Close()
	dest := target.Addr().String()
	var hits atomic.Int32
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		if r.ProtoMajor != 2 || r.Method != "POST" || r.URL.Path != "/xh/" {
			t.Errorf("unexpected request %s %s %s", r.Proto, r.Method, r.URL.Path)
			return
		}
		w.WriteHeader(200)
		w.(http.Flusher).Flush()
		req, err := vlesswire.ReadRequest(r.Body)
		if err != nil || req.Destination.String() != dest {
			t.Errorf("unexpected VLESS request %v: %v", req, err)
			return
		}
		b := make([]byte, len(payload))
		if _, err = io.ReadFull(r.Body, b); err != nil || string(b) != payload {
			t.Errorf("payload %q: %v", b, err)
			return
		}
		w.Write(append([]byte{0, 0}, b...))
	}))
	server.EnableHTTP2 = true
	server.StartTLS()
	defer server.Close()
	cert := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})
	for _, tc := range []struct {
		name, detour, user string
		want               int32
	}{
		{"single", "", id, 1},
		{"cascade", `,"detour":"hop"`, id, 1},
		{"rejected-hop", `,"detour":"hop"`, "aaaaaaaa-2222-4333-8444-555555555555", 0},
		{"reconnect", `,"detour":"hop"`, id, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			hits.Store(0)
			proxy, hop := freePort(t), freePort(t)
			for hop == proxy {
				hop = freePort(t)
			}
			cfg := fmt.Sprintf(`{
 "inbounds":[{"type":"mixed","tag":"local","listen":"127.0.0.1","listen_port":%d},
 {"type":"vless","tag":"relay","listen":"127.0.0.1","listen_port":%d,"users":[{"uuid":"%s"}]}],
 "outbounds":[{"type":"vless","tag":"exit","server":"127.0.0.1","server_port":%d,"uuid":"%s",
 "tls":{"enabled":true,"server_name":"example.com","alpn":["h2"],"certificate":%q},
 "transport":{"type":"xhttp","mode":"stream-one","path":"/xh"}%s},
 {"type":"vless","tag":"hop","server":"127.0.0.1","server_port":%d,"uuid":"%s"},
 {"type":"direct","tag":"direct"}],
 "route":{"rules":[{"inbound":["relay"],"outbound":"direct"}],"final":"exit"}}`, proxy, hop, id, server.Listener.Addr().(*net.TCPAddr).Port, id, cert, tc.detour, hop, tc.user)
			if err := Start(cfg); err != nil {
				t.Fatal(err)
			}
			defer func() {
				if err := Stop(); err != nil {
					t.Error(err)
				}
			}()
			conn, err := socksDial(fmt.Sprintf("127.0.0.1:%d", proxy), dest)
			if err == nil {
				defer conn.Close()
				conn.SetDeadline(time.Now().Add(4 * time.Second))
				if _, err = io.WriteString(conn, payload); err == nil {
					b := make([]byte, len(payload))
					_, err = io.ReadFull(conn, b)
					if err == nil && string(b) != payload {
						t.Fatalf("bad echo %q", b)
					}
				}
			}
			if (err == nil) != (tc.want == 1) || hits.Load() != tc.want {
				t.Fatalf("exchange error %v, exit requests %d, want %d", err, hits.Load(), tc.want)
			}
		})
	}

	target.SetDeadline(time.Now().Add(150 * time.Millisecond))
	if c, err := target.Accept(); err == nil {
		c.Close()
		t.Fatal("direct connection to target bypassed the cascade")
	} else if e, ok := err.(net.Error); !ok || !e.Timeout() {
		t.Fatal(err)
	}
}
