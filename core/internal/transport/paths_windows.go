//go:build windows

package transport

import (
	"fmt"
	"os"
	"path/filepath"
	"unsafe"

	"golang.org/x/sys/windows"
)

// RuntimeDir is %ProgramData%\YotaVPN\runtime.
func RuntimeDir() (string, error) {
	root := os.Getenv("ProgramData")
	if root == "" {
		root = `C:\ProgramData`
	}
	return filepath.Join(root, "YotaVPN", "runtime"), nil
}

// Prepare creates the runtime directory for SYSTEM and the client user.
func Prepare(dir, clientSID string) error {
	if err := os.MkdirAll(filepath.Dir(dir), 0o755); err != nil {
		return err
	}
	sd, err := windows.SecurityDescriptorFromString(inheritACL(clientSID))
	if err != nil {
		return err
	}
	sa := &windows.SecurityAttributes{
		Length:             uint32(unsafe.Sizeof(windows.SecurityAttributes{})),
		SecurityDescriptor: sd,
	}
	path, err := windows.UTF16PtrFromString(dir)
	if err != nil {
		return err
	}
	err = windows.CreateDirectory(path, sa)
	if err != nil && err != windows.ERROR_ALREADY_EXISTS {
		return fmt.Errorf("каталог демона: %w", err)
	}
	return nil
}

func inheritACL(clientSID string) string {
	return "D:P(A;OICI;GA;;;SY)(A;OICI;GA;;;" + clientSID + ")"
}
