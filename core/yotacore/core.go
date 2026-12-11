// Package yotacore is a thin, thread-safe wrapper around an embedded
// sing-box instance. It is shared by the desktop c-shared library
// (cshared), the Android gomobile binding (mobile) and the yotacheck CLI.
package yotacore

import (
	"context"
	"errors"
	"os"
	"regexp"
	"strings"
	"sync"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/json"
	"github.com/sagernet/sing/service"
	"github.com/sagernet/sing/service/filemanager"
)

// SingBoxVersion is the sing-box release this module is pinned to (see go.mod).
const SingBoxVersion = "1.14.9"

// Status values reported by Status().
const (
	StatusStopped  = "stopped"
	StatusStarting = "starting"
	StatusRunning  = "running"
	StatusError    = "error"
)

// LogFunc receives every log line emitted by sing-box.
type LogFunc func(level, message string)

var (
	mu       sync.Mutex
	instance *box.Box
	cancelFn context.CancelFunc
	status   = StatusStopped
	lastErr  string

	logMu sync.RWMutex
	logFn LogFunc
)

// SetLogCallback installs (or clears, with nil) the log callback.
func SetLogCallback(fn LogFunc) {
	logMu.Lock()
	logFn = fn
	logMu.Unlock()
}

func emit(level, message string) {
	logMu.RLock()
	fn := logFn
	logMu.RUnlock()
	if fn != nil {
		fn(level, message)
	}
}

// sing-box hands every message (down to trace) to platform writers, already
// formatted with ANSI colours and regardless of log.level. Filter and clean
// them here so the app shows only the configured level, without escapes.
type platformWriter struct{ level log.Level }

var ansiEscape = regexp.MustCompile(`\x1b\[[0-9;]*[A-Za-z]`)

// levelPrefix is sing-box's own "INFO[0000] " prefix; the app shows the level separately.
var levelPrefix = regexp.MustCompile(`^(?:TRACE|DEBUG|INFO|WARN|ERROR|FATAL|PANIC)\[\d+\]\s*`)

// CleanMessage strips ANSI colours and the redundant "LEVEL[0000] " prefix.
func CleanMessage(s string) string {
	return levelPrefix.ReplaceAllString(StripANSI(s), "")
}

// StripANSI removes terminal colour escape sequences.
func StripANSI(s string) string {
	if !strings.Contains(s, "\x1b") {
		return s
	}
	return ansiEscape.ReplaceAllString(s, "")
}

func (w platformWriter) WriteMessage(level log.Level, message string) {
	if level > w.level {
		return
	}
	emit(log.FormatLevel(level), CleanMessage(message))
}

// logLevelOf returns the configured level (default info, like sing-box).
func logLevelOf(options *option.LogOptions) log.Level {
	if options == nil || options.Level == "" {
		return log.LevelInfo
	}
	level, err := log.ParseLevel(options.Level)
	if err != nil {
		return log.LevelInfo
	}
	return level
}

// StartOptions customises how the box is created (used by the Android binding).
type StartOptions struct {
	// RegisterDNS may override DNS transports, e.g. replace "local" with a
	// platform resolver on Android where /etc/resolv.conf does not exist.
	RegisterDNS func(registry *dns.TransportRegistry)
	// WorkingDir is the base directory for relative paths in the config
	// (cache.db, rule-sets, ...). Empty keeps the process working directory,
	// which on Android is "/" and read-only.
	WorkingDir string
	// TempDir replaces os.TempDir() for sing-box temporary files when set.
	TempDir string
}

// BaseContext returns a context with all sing-box registries attached.
func BaseContext(parent context.Context) context.Context {
	return baseContext(parent, StartOptions{})
}

func baseContext(parent context.Context, opts StartOptions) context.Context {
	if parent == nil {
		parent = context.Background()
	}
	dnsRegistry := include.DNSTransportRegistry()
	if opts.RegisterDNS != nil {
		opts.RegisterDNS(dnsRegistry)
	}
	if opts.WorkingDir != "" || opts.TempDir != "" {
		// Same as experimental/libbox baseContext.
		parent = filemanager.WithDefault(parent, opts.WorkingDir, opts.TempDir, os.Getuid(), os.Getgid())
	}
	return box.Context(parent, include.InboundRegistry(), include.OutboundRegistry(), include.EndpointRegistry(),
		dnsRegistry, include.ServiceRegistry(), include.CertificateProviderRegistry())
}

// ParseConfig decodes a sing-box JSON config using the registries of the
// pinned sing-box version. It does not start anything.
func ParseConfig(ctx context.Context, configJSON string) (option.Options, error) {
	return json.UnmarshalExtendedContext[option.Options](BaseContext(ctx), []byte(configJSON))
}

// Start launches sing-box with the given JSON config.
func Start(configJSON string) error {
	return StartWithContext(context.Background(), configJSON)
}

// StartWithContext is Start with a caller-provided parent context. The
// Android binding uses it to register an adapter.PlatformInterface.
func StartWithContext(parent context.Context, configJSON string) error {
	return StartWith(parent, configJSON, StartOptions{})
}

// StartWith is StartWithContext with extra StartOptions.
func StartWith(parent context.Context, configJSON string, opts StartOptions) error {
	mu.Lock()
	defer mu.Unlock()
	if instance != nil {
		return errors.New("yotacore: already running, call Stop first")
	}
	status = StatusStarting
	lastErr = ""
	ctx := baseContext(parent, opts)
	options, err := json.UnmarshalExtendedContext[option.Options](ctx, []byte(configJSON))
	if err != nil {
		return fail(err)
	}
	if options.Log == nil {
		options.Log = &option.LogOptions{}
	}
	options.Log.DisableColor = true
	ctx, cancel := context.WithCancel(service.ExtendContext(ctx))
	b, err := box.New(box.Options{
		Context:           ctx,
		Options:           options,
		PlatformLogWriter: platformWriter{level: logLevelOf(options.Log)},
	})
	if err != nil {
		cancel()
		return fail(err)
	}
	if err = b.Start(); err != nil {
		_ = b.Close()
		cancel()
		return fail(err)
	}
	instance, cancelFn, status = b, cancel, StatusRunning
	emit("info", "yotacore: started (sing-box "+SingBoxVersion+")")
	return nil
}

func fail(err error) error {
	status = StatusError
	lastErr = err.Error()
	emit("error", "yotacore: "+lastErr)
	return err
}

// Stop shuts sing-box down. It is a no-op when nothing is running.
func Stop() error {
	mu.Lock()
	defer mu.Unlock()
	if instance == nil {
		status = StatusStopped
		return nil
	}
	err := instance.Close()
	cancelFn()
	instance, cancelFn = nil, nil
	status = StatusStopped
	emit("info", "yotacore: stopped")
	return err
}

// Status returns one of the Status* constants.
func Status() string {
	mu.Lock()
	defer mu.Unlock()
	return status
}

// LastError returns the error message of the last failed Start, if any.
func LastError() string {
	mu.Lock()
	defer mu.Unlock()
	return lastErr
}

// Check validates a config by creating (but not starting) a box instance.
func Check(configJSON string) error {
	ctx := BaseContext(context.Background())
	options, err := json.UnmarshalExtendedContext[option.Options](ctx, []byte(configJSON))
	if err != nil {
		return err
	}
	ctx, cancel := context.WithCancel(service.ExtendContext(ctx))
	defer cancel()
	b, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		return err
	}
	return b.Close()
}
