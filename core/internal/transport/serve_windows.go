//go:build windows

package transport

import (
	"context"
	"fmt"
	"os"
	"os/signal"

	"github.com/assassins377/yotavpn/core/internal/daemon"
	"github.com/assassins377/yotavpn/core/internal/ipc"
)

// Serve runs as a Windows service when SCM started the process, and as a console otherwise.
func Serve(socketPath string, session *daemon.Session, server *ipc.Server) error {
	service, err := isService()
	if err != nil {
		return err
	}
	if service {
		if socketPath != "" {
			return fmt.Errorf("служба не принимает --socket")
		}
		return RunService(func(stop <-chan struct{}) {
			ln, err := Listen("")
			if err != nil {
				fmt.Fprintln(os.Stderr, err)
				return
			}
			defer ln.Close()
			ctx, cancel := context.WithCancel(context.Background())
			go func() {
				<-stop
				cancel()
				ln.Close()
			}()
			_ = server.Serve(ctx, ln)
			session.Shutdown()
		})
	}
	ln, err := Listen(socketPath)
	if err != nil {
		return err
	}
	defer ln.Close()
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	go func() {
		<-ctx.Done()
		ln.Close()
	}()
	err = server.Serve(ctx, ln)
	session.Shutdown()
	return err
}
