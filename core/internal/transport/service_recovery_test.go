package transport

import (
	"errors"
	"testing"
	"time"
)

func TestServiceRestartPlan(t *testing.T) {
	plan := serviceRestartPlan()
	if len(plan) != 3 {
		t.Fatalf("len %d", len(plan))
	}
	want := []time.Duration{5 * time.Second, 30 * time.Second, 60 * time.Second}
	for i, step := range plan {
		if step.Delay != want[i] {
			t.Fatalf("step %d delay %s", i, step.Delay)
		}
	}
	if serviceRecoveryReset != 24*60*60 {
		t.Fatalf("reset %d", serviceRecoveryReset)
	}
}

func TestServiceFailureExit(t *testing.T) {
	specific, code := serviceFailureExit(nil)
	if specific || code != 0 {
		t.Fatalf("clean stop: %v %d", specific, code)
	}
	specific, code = serviceFailureExit(errors.New("pipe"))
	if !specific || code != 1 {
		t.Fatalf("failure: %v %d", specific, code)
	}
}
