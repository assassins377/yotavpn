package ipc

import "github.com/assassins377/yotavpn/core/internal/daemon"

// DaemonControl adapts a session to the IPC controller.
type DaemonControl struct {
	Session *daemon.Session
}

func (d DaemonControl) Snapshot() Status {
	snap := d.Session.Snapshot()
	return Status{State: snap.State, DiagnosticsPort: snap.Port, LastError: snap.LastError}
}

func (d DaemonControl) Start(configJSON string) (Status, *RPCError) {
	snap, err := d.Session.Start(configJSON)
	return statusOf(snap), rpcOf(err)
}

func (d DaemonControl) Stop() (Status, *RPCError) {
	snap, err := d.Session.Stop()
	return statusOf(snap), rpcOf(err)
}

func (d DaemonControl) Subscribe(onOverflow func()) (<-chan daemon.Event, func()) {
	return d.Session.Subscribe(onOverflow)
}

func statusOf(snap daemon.Snapshot) Status {
	return Status{State: snap.State, DiagnosticsPort: snap.Port, LastError: snap.LastError}
}

func rpcOf(err *daemon.Error) *RPCError {
	if err == nil {
		return nil
	}
	return &RPCError{Code: err.Code, Message: err.Message}
}
