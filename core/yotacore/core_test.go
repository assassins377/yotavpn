package yotacore

import (
	"strings"
	"sync"
	"testing"

	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
)

func TestStripANSI(t *testing.T) {
	in := "\x1b[37mTRACE\x1b[0m[0001] \x1b[38;5;222m[123 1ms]\x1b[0m router: found package name"
	want := "TRACE[0001] [123 1ms] router: found package name"
	if got := StripANSI(in); got != want {
		t.Fatalf("got %q want %q", got, want)
	}
	if got := StripANSI("plain"); got != "plain" {
		t.Fatal(got)
	}
}

func TestLogLevelOf(t *testing.T) {
	cases := map[string]log.Level{"": log.LevelInfo, "debug": log.LevelDebug, "warn": log.LevelWarn, "bogus": log.LevelInfo}
	for in, want := range cases {
		if got := logLevelOf(&option.LogOptions{Level: in}); got != want {
			t.Errorf("%q: got %v want %v", in, got, want)
		}
	}
	if logLevelOf(nil) != log.LevelInfo {
		t.Error("nil options should be info")
	}
}

func TestPlatformWriterFiltersAndStrips(t *testing.T) {
	var mu sync.Mutex
	var got []string
	SetLogCallback(func(level, message string) {
		mu.Lock()
		got = append(got, level+" "+message)
		mu.Unlock()
	})
	defer SetLogCallback(nil)
	w := platformWriter{level: log.LevelInfo}
	w.WriteMessage(log.LevelTrace, "\x1b[37mTRACE\x1b[0m sniff")
	w.WriteMessage(log.LevelDebug, "debug line")
	w.WriteMessage(log.LevelError, "\x1b[31mERROR\x1b[0m outbound/vless[proxy]: dial failed")
	mu.Lock()
	defer mu.Unlock()
	if len(got) != 1 || strings.Contains(got[0], "\x1b") || !strings.Contains(got[0], "dial failed") {
		t.Fatalf("got %q", got)
	}
}
