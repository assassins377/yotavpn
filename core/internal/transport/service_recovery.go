package transport

import (
	"time"
)

// serviceRestartStep is one SCM recovery delay. The last step repeats.
type serviceRestartStep struct {
	Delay time.Duration
}

// serviceRestartPlan is how soon YotaVPND comes back after it dies.
// Linux already uses Restart=on-failure. Windows needs the same policy.
func serviceRestartPlan() []serviceRestartStep {
	return []serviceRestartStep{
		{Delay: 5 * time.Second},
		{Delay: 30 * time.Second},
		{Delay: 60 * time.Second},
	}
}

// serviceRecoveryReset is how long a quiet service must run before the
// failure count returns to zero, in seconds.
const serviceRecoveryReset = 24 * 60 * 60

// serviceFailureExit reports a service-specific failure when the listener
// stops without an SCM stop request. A nil error is a clean stop.
func serviceFailureExit(err error) (specific bool, code uint32) {
	if err == nil {
		return false, 0
	}
	return true, 1
}
