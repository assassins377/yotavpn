//go:build linux

package mobile

import (
	"os"
	"path/filepath"
	"sync"

	E "github.com/sagernet/sing/common/exceptions"
)

var (
	setupMu     sync.Mutex
	workingPath string
	tempPath    string
)

// Setup configures writable directories for the core, like libbox.Setup.
// On Android the process working directory is "/", which is read-only, so
// sing-box would fail with "open cache.db: read-only file system". The app
// passes its filesDir as basePath/workingPath and its cacheDir as tempPath.
// Relative paths in the config (cache.db, local rule-sets, clash external_ui,
// ...) are resolved against workingPath. Call it before Start.
func Setup(basePath string, workingPathArg string, tempPathArg string) error {
	if workingPathArg == "" {
		workingPathArg = basePath
	}
	if tempPathArg == "" {
		tempPathArg = filepath.Join(workingPathArg, "tmp")
	}
	if workingPathArg == "" {
		return E.New("mobile: working path is empty")
	}
	for _, dir := range []string{workingPathArg, tempPathArg} {
		if err := os.MkdirAll(dir, 0o700); err != nil {
			return E.Cause(err, "create ", dir)
		}
	}
	setupMu.Lock()
	workingPath, tempPath = workingPathArg, tempPathArg
	setupMu.Unlock()
	_ = os.Setenv("TMPDIR", tempPathArg)
	// Also move cwd so any code that uses relative paths directly writes here.
	if err := os.Chdir(workingPathArg); err != nil {
		return E.Cause(err, "chdir ", workingPathArg)
	}
	return nil
}

func setupPaths() (string, string) {
	setupMu.Lock()
	defer setupMu.Unlock()
	return workingPath, tempPath
}
