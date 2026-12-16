package daemon

import (
	"context"

	"github.com/assassins377/yotavpn/core/yotacore"
)

// Engine starts and stops one sing-box session. The real implementation is
// yotacore; tests supply a fake.
type Engine interface {
	Start(workDir, configJSON string) (port int, err error)
	Stop() error
}

type yotaEngine struct{}

func (yotaEngine) Start(workDir, configJSON string) (int, error) {
	err := yotacore.StartWith(context.Background(), configJSON, yotacore.StartOptions{WorkingDir: workDir})
	if err != nil {
		return 0, err
	}
	return int(yotacore.DiagnosticsPort()), nil
}

func (yotaEngine) Stop() error { return yotacore.Stop() }
