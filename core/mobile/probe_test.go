//go:build linux && with_clash_api

package mobile

import (
	"encoding/json"
	"fmt"
	"net/http"
	"testing"
	"time"
)

// Exercise the same no-inbound document used by Android profile checks.
// fakePlatform rejects every OpenTun call. No external traffic or VPN is needed.
func TestMobileProbeWithoutTun(t *testing.T) {
	const config = `{
 "log":{"level":"error","timestamp":true},
 "outbounds":[{"type":"direct","tag":"b0"},{"type":"direct","tag":"direct"}],
 "dns":{"servers":[{"type":"local","tag":"dns-local"}],"final":"dns-local"},
 "route":{"auto_detect_interface":true,"final":"direct"},
 "experimental":{"cache_file":{"enabled":false},"clash_api":{"external_controller":"127.0.0.1:0","secret":"local-test"}}
 }`
	if err := Start(config, &fakePlatform{}); err != nil {
		t.Fatal(err)
	}
	defer Stop()
	port := DiagnosticsPort()
	if port == 0 {
		t.Fatal("diagnostics port was not published")
	}
	req, err := http.NewRequest(http.MethodGet, fmt.Sprintf("http://127.0.0.1:%d/proxies/b0", port), nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer local-test")
	client := http.Client{Timeout: 5 * time.Second}
	response, err := client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		t.Fatalf("proxy lookup returned %d", response.StatusCode)
	}
	var proxy struct{ Name string }
	if err := json.NewDecoder(response.Body).Decode(&proxy); err != nil || proxy.Name != "b0" {
		t.Fatalf("expected b0, got %q (%v)", proxy.Name, err)
	}
}
