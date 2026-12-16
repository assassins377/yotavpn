//go:build linux

package transport

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/assassins377/yotavpn/core/internal/daemon"
	"github.com/assassins377/yotavpn/core/internal/ipc"
)

// Serve listens and runs until the process is signalled. The session is stopped on exit.
func Serve(socketPath string, session *daemon.Session, server *ipc.Server) error {
	ln, err := Listen(socketPath)
	if err != nil {
		return err
	}
	defer ln.Close()
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go func() {
		<-ctx.Done()
		ln.Close()
	}()
	err = server.Serve(ctx, ln)
	session.Shutdown()
	return err
}
