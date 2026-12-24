package daemon

import (
	"context"

	"github.com/assassins377/yotavpn/core/internal/tunlease"
	"github.com/assassins377/yotavpn/core/yotacore"
)

// Engine starts and stops one sing-box session. The real implementation is
// yotacore; tests supply a fake.
type Engine interface {
	Start(workDir, configJSON string) (port int, err error)
	Stop() error
}

type yotaEngine struct{ lease *tunlease.Lease }

func (e *yotaEngine) Start(workDir, configJSON string) (int, error) {
	leaseDir := workDir
	if dir, err := tunlease.StateDir(workDir); err == nil && dir != "" {
		leaseDir = dir
	}
	lease, config, err := tunlease.Prepare(leaseDir, configJSON, false)
	if err != nil {
		return 0, err
	}
	err = yotacore.StartWith(context.Background(), config, yotacore.StartOptions{WorkingDir: workDir})
	if err != nil {
		lease.Close()
		return 0, err
	}
	if err := lease.Record(); err != nil {
		_ = yotacore.Stop()
		lease.Close()
		return 0, err
	}
	e.lease = lease
	return int(yotacore.DiagnosticsPort()), nil
}

func (e *yotaEngine) Stop() error {
	err := yotacore.Stop()
	e.lease.Close()
	e.lease = nil
	return err
}
