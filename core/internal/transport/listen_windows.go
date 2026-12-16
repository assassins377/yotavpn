//go:build windows

package transport

import (
	"errors"
	"fmt"
	"net"
	"os"
	"sync"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

const pipeName = `\\.\pipe\yotavpn-control`

// Listen opens the per-user named pipe. socketPath is rejected: Windows has one pipe name.
func Listen(socketPath string) (net.Listener, error) {
	if socketPath != "" {
		return nil, errors.New(`На Windows канал один: \\.\pipe\yotavpn-control`)
	}
	service, err := isService()
	if err != nil {
		return nil, err
	}
	sid, err := ClientSID(service)
	if err != nil {
		return nil, err
	}
	dir, err := RuntimeDir()
	if err != nil {
		return nil, err
	}
	if err := Prepare(dir, sid); err != nil {
		return nil, err
	}
	return listenPipe(pipeName, sid)
}

func listenPipe(name, clientSID string) (*pipeListener, error) {
	sd, err := windows.SecurityDescriptorFromString("D:P(A;;GA;;;SY)(A;;GA;;;" + clientSID + ")")
	if err != nil {
		return nil, err
	}
	wake, err := windows.CreateEvent(nil, 1, 0, nil)
	if err != nil {
		return nil, err
	}
	return &pipeListener{name: name, client: clientSID, sd: sd, wake: wake}, nil
}

type pipeListener struct {
	name   string
	client string
	sd     *windows.SECURITY_DESCRIPTOR
	wake   windows.Handle
	mu     sync.Mutex
	closed bool
}

func (l *pipeListener) Accept() (net.Conn, error) {
	for {
		if err := l.closedErr(); err != nil {
			return nil, err
		}
		handle, err := l.create()
		if err != nil {
			return nil, err
		}
		connected, err := l.waitConnect(handle)
		if err != nil {
			windows.CloseHandle(handle)
			if errors.Is(err, net.ErrClosed) {
				return nil, err
			}
			return nil, err
		}
		if !connected || l.closedErr() != nil {
			windows.CloseHandle(handle)
			if l.closedErr() != nil {
				return nil, net.ErrClosed
			}
			continue
		}
		if !l.authorized(handle) {
			windows.CloseHandle(handle)
			continue
		}
		return &pipeConn{file: os.NewFile(uintptr(handle), "pipe")}, nil
	}
}

func (l *pipeListener) waitConnect(handle windows.Handle) (bool, error) {
	event, err := windows.CreateEvent(nil, 1, 0, nil)
	if err != nil {
		return false, err
	}
	defer windows.CloseHandle(event)
	overlapped := &windows.Overlapped{HEvent: event}
	callErr := windows.ConnectNamedPipe(handle, overlapped)
	switch {
	case callErr == nil || callErr == windows.ERROR_PIPE_CONNECTED:
		return true, nil
	case callErr != windows.ERROR_IO_PENDING:
		return false, callErr
	}
	which, err := windows.WaitForMultipleObjects([]windows.Handle{event, l.wake}, false, windows.INFINITE)
	if err != nil || which != windows.WAIT_OBJECT_0 {
		_ = windows.CancelIoEx(handle, overlapped)
		return false, net.ErrClosed
	}
	var transferred uint32
	if err := windows.GetOverlappedResult(handle, overlapped, &transferred, false); err != nil {
		return false, err
	}
	return true, nil
}

func (l *pipeListener) create() (windows.Handle, error) {
	path, err := windows.UTF16PtrFromString(l.name)
	if err != nil {
		return 0, err
	}
	sa := &windows.SecurityAttributes{
		Length:             uint32(unsafe.Sizeof(windows.SecurityAttributes{})),
		SecurityDescriptor: l.sd,
	}
	handle, err := windows.CreateNamedPipe(path,
		windows.PIPE_ACCESS_DUPLEX|windows.FILE_FLAG_OVERLAPPED,
		windows.PIPE_TYPE_BYTE|windows.PIPE_READMODE_BYTE|windows.PIPE_WAIT|windows.PIPE_REJECT_REMOTE_CLIENTS,
		windows.PIPE_UNLIMITED_INSTANCES,
		64*1024, 64*1024, 0, sa)
	if err != nil {
		return 0, err
	}
	return handle, nil
}

func (l *pipeListener) authorized(pipe windows.Handle) bool {
	var pid uint32
	if err := windows.GetNamedPipeClientProcessId(pipe, &pid); err != nil {
		return false
	}
	process, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return false
	}
	defer windows.CloseHandle(process)
	var token windows.Token
	if err := windows.OpenProcessToken(process, windows.TOKEN_QUERY, &token); err != nil {
		return false
	}
	defer token.Close()
	user, err := token.GetTokenUser()
	if err != nil {
		return false
	}
	return allowSID(user.User.Sid.String(), l.client)
}

func (l *pipeListener) Close() error {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.closed {
		return nil
	}
	l.closed = true
	if l.wake != 0 {
		_ = windows.SetEvent(l.wake)
	}
	return nil
}

func (l *pipeListener) closedErr() error {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.closed {
		return net.ErrClosed
	}
	return nil
}

func (l *pipeListener) Addr() net.Addr { return pipeAddr(l.name) }

type pipeAddr string

func (a pipeAddr) Network() string { return "pipe" }
func (a pipeAddr) String() string  { return string(a) }

type pipeConn struct{ file *os.File }

func (c *pipeConn) Read(p []byte) (int, error)  { return c.file.Read(p) }
func (c *pipeConn) Write(p []byte) (int, error) { return c.file.Write(p) }
func (c *pipeConn) Close() error                { return c.file.Close() }
func (c *pipeConn) LocalAddr() net.Addr         { return pipeAddr(pipeName) }
func (c *pipeConn) RemoteAddr() net.Addr        { return pipeAddr("client") }

func (c *pipeConn) SetDeadline(t time.Time) error {
	err := c.SetReadDeadline(t)
	err2 := c.SetWriteDeadline(t)
	if err != nil {
		return err
	}
	return err2
}
func (c *pipeConn) SetReadDeadline(t time.Time) error  { return c.file.SetReadDeadline(t) }
func (c *pipeConn) SetWriteDeadline(t time.Time) error { return c.file.SetWriteDeadline(t) }

// DialPipe opens a client handle. Tests and local tools use it.
func DialPipe(name string) (net.Conn, error) {
	if name == "" {
		name = pipeName
	}
	path, err := windows.UTF16PtrFromString(name)
	if err != nil {
		return nil, err
	}
	handle, err := windows.CreateFile(path, windows.GENERIC_READ|windows.GENERIC_WRITE, 0, nil, windows.OPEN_EXISTING, 0, 0)
	if err != nil {
		return nil, fmt.Errorf("канал YotaVPN: %w", err)
	}
	return &pipeConn{file: os.NewFile(uintptr(handle), "pipe")}, nil
}
