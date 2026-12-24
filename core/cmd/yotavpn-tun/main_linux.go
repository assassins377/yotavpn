// yotavpn-tun runs one Linux TUN session with CAP_NET_ADMIN under the
// desktop user's UID. The desktop sends a single JSON request over stdin.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"

	"os"
	"os/signal"
	"path/filepath"
	"sync"
	"syscall"

	"github.com/assassins377/yotavpn/core/internal/tunlease"
	"github.com/assassins377/yotavpn/core/yotacore"
	"golang.org/x/sys/unix"
)

const protocolVersion = 1

type request struct {
	Version int             `json:"version"`
	Config  json.RawMessage `json:"config"`
}

type event struct {
	Type    string `json:"type"`
	Version int    `json:"version,omitempty"`
	Port    int32  `json:"port"`
	Level   string `json:"level,omitempty"`
	Message string `json:"message,omitempty"`
}

func main() {
	// If Flutter disappears, a log to a broken stdout must not kill the
	// process before sing-box has removed its policy routes.
	signal.Ignore(syscall.SIGPIPE)
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	encoder := json.NewEncoder(os.Stdout)
	var output sync.Mutex
	send := func(msg event) {
		output.Lock()
		defer output.Unlock()
		if err := encoder.Encode(msg); err != nil {
			cancel()
		}
	}
	if err := run(ctx, cancel, os.Stdin, send); err != nil {
		send(event{Type: "error", Message: err.Error()})
		os.Exit(1)
	}
}

func run(ctx context.Context, cancel context.CancelFunc, stdin io.Reader, send func(event)) error {
	var req request
	if err := json.NewDecoder(stdin).Decode(&req); err != nil {
		if errors.Is(err, io.EOF) {
			return nil
		}
		return fmt.Errorf("не удалось прочитать настройки Linux TUN: %w", err)
	}
	if req.Version != protocolVersion {
		return errors.New("версия компонента Linux TUN несовместима, переустановите его из той же сборки YotaVPN")
	}
	go func() {
		_, _ = io.Copy(io.Discard, stdin)
		cancel()
	}()
	if err := checkPermissions(); err != nil {
		return err
	}
	cache, err := os.UserCacheDir()
	if err != nil {
		return fmt.Errorf("не удалось определить каталог кэша Linux TUN: %w", err)
	}
	cache = filepath.Join(cache, "yotavpn", "tun")
	if err := os.MkdirAll(cache, 0700); err != nil {
		return fmt.Errorf("не удалось создать каталог кэша Linux TUN: %w", err)
	}
	if ctx.Err() != nil {
		return nil
	}
	if dir, err := tunlease.StateDir(tunlease.LegacyRuntimeDir()); err == nil {
		cache = dir
	}
	lease, config, err := tunlease.Prepare(cache, string(req.Config), true)
	if err != nil {
		return err
	}
	defer lease.Close()
	yotacore.SetLogCallback(func(level, message string) {
		send(event{Type: "log", Level: level, Message: message})
	})
	if err := yotacore.StartWith(ctx, config, yotacore.StartOptions{WorkingDir: cache}); err != nil {
		if ctx.Err() != nil {
			return nil
		}
		return fmt.Errorf("не удалось подключить Linux TUN: %w", err)
	}
	if err := lease.Record(); err != nil {
		_ = yotacore.Stop()
		return fmt.Errorf("не удалось сохранить состояние маршрутов: %w", err)
	}
	if ctx.Err() == nil {
		send(event{Type: "ready", Version: protocolVersion, Port: yotacore.DiagnosticsPort()})
		<-ctx.Done()
	}
	if err := yotacore.Stop(); err != nil {
		return fmt.Errorf("не удалось остановить Linux TUN: %w", err)
	}
	return nil
}

func checkPermissions() error {
	header := unix.CapUserHeader{Version: unix.LINUX_CAPABILITY_VERSION_3}
	var caps [2]unix.CapUserData
	if err := unix.Capget(&header, &caps[0]); err != nil {
		return fmt.Errorf("не удалось проверить права Linux TUN: %w", err)
	}
	if caps[0].Effective&(1<<unix.CAP_NET_ADMIN) == 0 {
		return errors.New("у компонента Linux TUN отсутствует CAP_NET_ADMIN, см. настройку Linux TUN в README")
	}
	tun, err := os.OpenFile("/dev/net/tun", os.O_RDWR, 0)
	if err != nil {
		return fmt.Errorf("устройство /dev/net/tun недоступно: %w", err)
	}
	return tun.Close()
}
