package daemon

import (
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func TestValidateLoopbackAndTun(t *testing.T) {
	dir := t.TempDir()
	outside := strconv.Quote(filepath.Join(filepath.VolumeName(dir)+string(filepath.Separator), "outside", "cache.db"))
	ok := `{
	  "inbounds": [
	    {"type": "mixed", "tag": "in", "listen": "127.0.0.1", "listen_port": 1080},
	    {"type": "tun", "tag": "tun-in", "address": ["172.19.0.1/30"]}
	  ],
	  "outbounds": [{"type": "direct", "tag": "direct"}],
	  "experimental": {
	    "clash_api": {"external_controller": "127.0.0.1:0"},
	    "cache_file": {"enabled": true}
	  }
	}`
	if err := Validate(ok, dir); err != nil {
		t.Fatal(err)
	}
	cases := []struct {
		name string
		json string
		want string
	}{
		{"open", `{"inbounds":[{"type":"mixed","tag":"in","listen":"0.0.0.0","listen_port":1}],"outbounds":[{"type":"direct","tag":"direct"}]}`, "не loopback"},
		{"missing", `{"inbounds":[{"type":"mixed","tag":"in","listen_port":1}],"outbounds":[{"type":"direct","tag":"direct"}]}`, "не loopback"},
		{"localhost", `{"inbounds":[{"type":"mixed","tag":"in","listen":"localhost","listen_port":1}],"outbounds":[{"type":"direct","tag":"direct"}]}`, "*"},
		{"tun-netns", `{"inbounds":[{"type":"tun","tag":"tun-in","netns":"other"}],"outbounds":[{"type":"direct","tag":"direct"}]}`, "netns"},
		{"clash", `{"inbounds":[{"type":"mixed","tag":"in","listen":"127.0.0.1","listen_port":1}],"outbounds":[{"type":"direct","tag":"direct"}],"experimental":{"clash_api":{"external_controller":"0.0.0.0:9090"}}}`, "Clash API"},
		{"v6", `{"inbounds":[{"type":"mixed","tag":"in","listen":"::1","listen_port":1}],"outbounds":[{"type":"direct","tag":"direct"}],"experimental":{"clash_api":{"external_controller":"[::1]:9090"}}}`, ""},
		{"cache", `{"inbounds":[{"type":"mixed","tag":"in","listen":"127.0.0.1","listen_port":1}],"outbounds":[{"type":"direct","tag":"direct"}],"experimental":{"cache_file":{"path":` + outside + `}}}`, "cache_file"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			err := Validate(tc.json, dir)
			if tc.want == "" {
				if err != nil {
					t.Fatal(err)
				}
				return
			}
			if err == nil || (tc.want != "*" && !strings.Contains(err.Error(), tc.want)) {
				t.Fatalf("got %v", err)
			}
		})
	}
}
