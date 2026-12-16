//go:build linux

package transport

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"

	"golang.org/x/sys/unix"
)

// Listen opens the control socket. An inherited systemd socket wins over socketPath.
// An empty socketPath uses DefaultSocket. The directory is 0700 and the socket is 0600.
func Listen(socketPath string) (net.Listener, error) {
	if ln, ok, err := listenSystemd(); err != nil || ok {
		return ln, err
	}
	if socketPath == "" {
		var err error
		socketPath, err = DefaultSocket()
		if err != nil {
			return nil, err
		}
	}
	dir := filepath.Dir(socketPath)
	if err := Prepare(dir); err != nil {
		return nil, err
	}
	if err := reuseOrRemove(socketPath); err != nil {
		return nil, err
	}
	ln, err := net.Listen("unix", socketPath)
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(socketPath, 0o600); err != nil {
		ln.Close()
		return nil, err
	}
	return &peerListener{Listener: ln}, nil
}

// Install is not the Linux setup path. Units are installed separately.
func Install() error {
	return errors.New("На Linux демона запускает пользовательский unit systemd, не эта команда.")
}

// Uninstall is not the Linux setup path.
func Uninstall() error {
	return errors.New("На Linux демона останавливает пользовательский unit systemd, не эта команда.")
}

func listenSystemd() (net.Listener, bool, error) {
	pid := os.Getenv("LISTEN_PID")
	if pid == "" || pid != strconv.Itoa(os.Getpid()) {
		return nil, false, nil
	}
	n, err := strconv.Atoi(os.Getenv("LISTEN_FDS"))
	if err != nil || n < 1 {
		return nil, false, nil
	}
	file := os.NewFile(uintptr(3), "systemd")
	ln, err := net.FileListener(file)
	file.Close()
	if err != nil {
		return nil, false, err
	}
	return &peerListener{Listener: ln}, true, nil
}

func reuseOrRemove(path string) error {
	conn, err := net.Dial("unix", path)
	if err == nil {
		conn.Close()
		return fmt.Errorf("сокет %s уже обслуживается другим демоном", path)
	}
	if _, statErr := os.Lstat(path); statErr == nil {
		if err := os.Remove(path); err != nil {
			return err
		}
	}
	return nil
}

type peerListener struct{ net.Listener }

func (l *peerListener) Accept() (net.Conn, error) {
	for {
		conn, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		if allowedPeer(conn) {
			return conn, nil
		}
		conn.Close()
	}
}

func allowedPeer(conn net.Conn) bool {
	unixConn, ok := conn.(*net.UnixConn)
	if !ok {
		return false
	}
	raw, err := unixConn.SyscallConn()
	if err != nil {
		return false
	}
	var uid uint32
	var credErr error
	err = raw.Control(func(fd uintptr) {
		cred, err := unix.GetsockoptUcred(int(fd), unix.SOL_SOCKET, unix.SO_PEERCRED)
		if err != nil {
			credErr = err
			return
		}
		uid = cred.Uid
	})
	if err != nil || credErr != nil {
		return false
	}
	return uid == uint32(os.Getuid())
}
