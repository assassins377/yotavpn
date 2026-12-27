//go:build linux && with_clash_api

package mobile

import (
	"encoding/json"
	"encoding/pem"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

// Run in a child because Go caches the system CA pool for the whole process.
// Only this test trusts the temporary HTTPS listener.
func TestProbeThroughShadowsocks(t *testing.T) {
	if os.Getenv("YOTAVPN_LOCAL_SS_TEST") != "1" {
		cmd := exec.Command(os.Args[0], "-test.run=^TestProbeThroughShadowsocks$", "-test.v")
		cmd.Env = append(os.Environ(), "YOTAVPN_LOCAL_SS_TEST=1")
		output, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("%v\n%s", err, output)
		}
		t.Log(string(output))
		return
	}
	var calls atomic.Int32
	endpoint := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodHead && r.URL.Path == "/generate_204" {
			calls.Add(1)
		}
		// Clash rejects a delay rounded down to zero milliseconds.
		time.Sleep(10 * time.Millisecond)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer endpoint.Close()
	ca := filepath.Join(t.TempDir(), "test.pem")
	if err := os.WriteFile(ca, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: endpoint.Certificate().Raw}), 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("SSL_CERT_FILE", ca)
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := listener.Addr().(*net.TCPAddr).Port
	if err := listener.Close(); err != nil {
		t.Fatal(err)
	}
	// The two outbounds differ only in password. A direct fallback would make
	// the negative control hit the HTTPS listener too.
	config := fmt.Sprintf(`{
 "log":{"level":"error"},
 "inbounds":[{"type":"shadowsocks","listen":"127.0.0.1","listen_port":%[1]d,"network":"tcp","method":"aes-128-gcm","password":"loopback"}],
 "outbounds":[
  {"type":"shadowsocks","tag":"b0","server":"127.0.0.1","server_port":%[1]d,"method":"aes-128-gcm","password":"loopback"},
  {"type":"shadowsocks","tag":"b1","server":"127.0.0.1","server_port":%[1]d,"method":"aes-128-gcm","password":"wrong"},
  {"type":"direct","tag":"direct"}],
 "route":{"final":"direct"},
 "experimental":{"cache_file":{"enabled":false},"clash_api":{"external_controller":"127.0.0.1:0","secret":"local-test"}}
 }`, port)
	if err := Start(config, &fakePlatform{}); err != nil {
		t.Fatal(err)
	}
	defer Stop()
	client := http.Client{Timeout: 6 * time.Second, Transport: &http.Transport{}}
	defer client.CloseIdleConnections()
	for _, tag := range []string{"b1", "b0"} {
		uri := fmt.Sprintf("http://127.0.0.1:%d/proxies/%s/delay?timeout=4000&url=%s", DiagnosticsPort(), tag, url.QueryEscape(endpoint.URL+"/generate_204"))
		req, err := http.NewRequest(http.MethodGet, uri, nil)
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Authorization", "Bearer local-test")
		res, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		var result struct{ Delay int }
		decodeErr := json.NewDecoder(res.Body).Decode(&result)
		res.Body.Close()
		t.Logf("%s status=%d delay=%d ms HTTPS requests=%d", tag, res.StatusCode, result.Delay, calls.Load())
		if tag == "b1" {
			if (res.StatusCode != http.StatusServiceUnavailable && res.StatusCode != http.StatusGatewayTimeout) || calls.Load() != 0 {
				t.Fatal("unexpected success for invalid local profile")
			}
		} else if res.StatusCode != http.StatusOK || decodeErr != nil || result.Delay <= 0 || calls.Load() != 1 {
			t.Fatalf("valid local profile failed: %v", decodeErr)
		}
	}
}
