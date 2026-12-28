package ipc

import (
	"os"
	"strconv"
	"strings"

	"golang.org/x/sys/unix"
)

// Only the current service process. Never accept a PID from the client.
func processResources() map[string]any {
	out := map[string]any{}
	var usage unix.Rusage
	if unix.Getrusage(unix.RUSAGE_SELF, &usage) == nil {
		out["cpuUs"] = (usage.Utime.Nano() + usage.Stime.Nano()) / 1000
	}
	if data, err := os.ReadFile("/proc/self/statm"); err == nil {
		fields := strings.Fields(string(data))
		if len(fields) >= 2 {
			if pages, err := strconv.ParseInt(fields[1], 10, 64); err == nil && pages > 0 {
				out["rssBytes"] = pages * int64(os.Getpagesize())
			}
		}
	}
	return out
}
