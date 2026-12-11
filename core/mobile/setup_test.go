//go:build linux

package mobile

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

// cache.db (and other relative paths) must land in the directory given to
// Setup, not in the process working directory, which is "/" on Android.
func TestCacheFileUsesSetupWorkingDir(t *testing.T) {
	root := t.TempDir()
	cwd := filepath.Join(root, "cwd")
	work := filepath.Join(root, "files")
	tmp := filepath.Join(root, "cache")
	if err := os.MkdirAll(cwd, 0o700); err != nil {
		t.Fatal(err)
	}
	oldCwd, _ := os.Getwd()
	if err := os.Chdir(cwd); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chdir(oldCwd) })

	if err := Setup(work, work, tmp); err != nil {
		t.Fatal(err)
	}
	proxyPort := freePort(t)
	clashPort := freePort(t)
	config := fmt.Sprintf(`{
	  "log": {"level": "debug"},
	  "inbounds": [{"type": "mixed", "tag": "in", "listen": "127.0.0.1", "listen_port": %d}],
	  "outbounds": [{"type": "direct", "tag": "direct"}],
	  "experimental": {
	    "cache_file": {"enabled": true},
	    "clash_api": {"external_controller": "127.0.0.1:%d"}
	  }
	}`, proxyPort, clashPort)
	if err := Start(config, &fakePlatform{}); err != nil {
		t.Fatal(err)
	}
	if err := Stop(); err != nil {
		t.Fatal(err)
	}

	if _, err := os.Stat(filepath.Join(work, "cache.db")); err != nil {
		t.Errorf("cache.db not created in working dir: %v", err)
	}
	if _, err := os.Stat(filepath.Join(cwd, "cache.db")); err == nil {
		t.Errorf("cache.db written to the original cwd %s", cwd)
	}
	if got, _ := os.Getwd(); got != work {
		t.Errorf("cwd = %s, want %s", got, work)
	}
	if got := os.Getenv("TMPDIR"); got != tmp {
		t.Errorf("TMPDIR = %s, want %s", got, tmp)
	}
}
