//go:build windows

package transport

import (
	"errors"
	"fmt"
	"os"

	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

const displayName = "YotaVPN Service"

func isService() (bool, error) { return svc.IsWindowsService() }

// Install registers YotaVPND as LocalSystem and remembers the caller's SID.
func Install() error {
	if !elevated() {
		return errors.New("Установка службы требует права администратора.")
	}
	sid, err := currentUserSID()
	if err != nil {
		return err
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	manager, err := mgr.Connect()
	if err != nil {
		return fmt.Errorf("диспетчер служб: %w", err)
	}
	defer manager.Disconnect()
	if existing, err := manager.OpenService(serviceName); err == nil {
		existing.Close()
		return errors.New("Служба YotaVPN уже установлена.")
	}
	service, err := manager.CreateService(serviceName, exe, mgr.Config{
		DisplayName: displayName,
		StartType:   mgr.StartAutomatic,
		Description: "Привилегированное ядро YotaVPN",
	}, "run")
	if err != nil {
		return fmt.Errorf("не удалось установить службу: %w", err)
	}
	defer service.Close()
	if err := applyServiceRecovery(service); err != nil {
		_ = service.Delete()
		return fmt.Errorf("не удалось задать перезапуск службы: %w", err)
	}
	if err := storeClientSID(sid); err != nil {
		_ = service.Delete()
		return err
	}
	return nil
}

func applyServiceRecovery(service *mgr.Service) error {
	actions := make([]mgr.RecoveryAction, 0, len(serviceRestartPlan()))
	for _, step := range serviceRestartPlan() {
		actions = append(actions, mgr.RecoveryAction{Type: mgr.ServiceRestart, Delay: step.Delay})
	}
	if err := service.SetRecoveryActions(actions, serviceRecoveryReset); err != nil {
		return err
	}
	return service.SetRecoveryActionsOnNonCrashFailures(true)
}

// configureOwnRecovery applies the restart policy to an already installed
// service. A failure here must not stop the tunnel: the process still runs.
func configureOwnRecovery() {
	manager, err := mgr.Connect()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return
	}
	defer manager.Disconnect()
	service, err := manager.OpenService(serviceName)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return
	}
	defer service.Close()
	if err := applyServiceRecovery(service); err != nil {
		fmt.Fprintln(os.Stderr, err)
	}
}

// Uninstall removes YotaVPND.
func Uninstall() error {
	if !elevated() {
		return errors.New("Удаление службы требует права администратора.")
	}
	manager, err := mgr.Connect()
	if err != nil {
		return fmt.Errorf("диспетчер служб: %w", err)
	}
	defer manager.Disconnect()
	service, err := manager.OpenService(serviceName)
	if err != nil {
		return errors.New("Служба YotaVPN не установлена.")
	}
	defer service.Close()
	_, _ = service.Control(svc.Stop)
	if err := service.Delete(); err != nil {
		return fmt.Errorf("не удалось удалить службу: %w", err)
	}
	return nil
}

// RunService runs the SCM handler. serve is called once the service is running
// and must return when ctx inside it is cancelled. The callback receives the stop function.
func RunService(serve func(stop <-chan struct{}) error) error {
	configureOwnRecovery()
	return svc.Run(serviceName, &serviceHandler{serve: serve})
}

type serviceHandler struct {
	serve func(stop <-chan struct{}) error
}

func (h *serviceHandler) Execute(args []string, requests <-chan svc.ChangeRequest, changes chan<- svc.Status) (bool, uint32) {
	const accepted = svc.AcceptStop | svc.AcceptShutdown
	changes <- svc.Status{State: svc.StartPending}
	stop := make(chan struct{})
	done := make(chan struct{})
	var serveErr error
	go func() {
		defer close(done)
		serveErr = h.serve(stop)
	}()
	changes <- svc.Status{State: svc.Running, Accepts: accepted}
	for {
		select {
		case req := <-requests:
			switch req.Cmd {
			case svc.Interrogate:
				changes <- req.CurrentStatus
			case svc.Stop, svc.Shutdown:
				changes <- svc.Status{State: svc.StopPending}
				close(stop)
				<-done
				changes <- svc.Status{State: svc.Stopped}
				return false, 0
			default:
			}
		case <-done:
			changes <- svc.Status{State: svc.Stopped}
			return serviceFailureExit(serveErr)
		}
	}
}
