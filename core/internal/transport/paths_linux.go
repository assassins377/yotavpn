//go:build linux

package transport

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
)

// RuntimeDir is the private directory for the socket and sing-box cache.
func RuntimeDir() (string, error) {
	if dir := os.Getenv("XDG_RUNTIME_DIR"); dir != "" {
		return filepath.Join(dir, "yotavpn"), nil
	}
	return filepath.Join("/run/user", strconv.Itoa(os.Getuid()), "yotavpn"), nil
}

// DefaultSocket is control.sock inside RuntimeDir.
func DefaultSocket() (string, error) {
	dir, err := RuntimeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "control.sock"), nil
}

// Prepare creates the runtime directory as 0700.
func Prepare(dir string) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return fmt.Errorf("права каталога демона: %w", err)
	}
	return nil
}
