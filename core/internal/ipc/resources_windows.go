package ipc

import (
	"unsafe"

	"golang.org/x/sys/windows"
)

var getProcessMemoryInfo = windows.NewLazySystemDLL("kernel32.dll").NewProc("K32GetProcessMemoryInfo")

// PROCESS_MEMORY_COUNTERS (SIZE_T fields follow the two DWORDs).
type memoryCounters struct {
	Size, Faults               uint32
	PeakWorkingSet, WorkingSet uintptr
	QuotaAndPagefile           [6]uintptr
}

func processResources() map[string]any {
	out := map[string]any{}
	process := windows.CurrentProcess()
	var created, exited, kernel, user windows.Filetime
	if windows.GetProcessTimes(process, &created, &exited, &kernel, &user) == nil {
		// Durations in 100 ns units, not absolute Windows timestamps.
		ticks := func(t windows.Filetime) uint64 {
			return uint64(t.HighDateTime)<<32 | uint64(t.LowDateTime)
		}
		out["cpuUs"] = (ticks(kernel) + ticks(user)) / 10
	}
	var memory memoryCounters
	memory.Size = uint32(unsafe.Sizeof(memory))
	if getProcessMemoryInfo.Find() == nil {
		ok, _, _ := getProcessMemoryInfo.Call(uintptr(process), uintptr(unsafe.Pointer(&memory)), uintptr(memory.Size))
		if ok != 0 && memory.WorkingSet > 0 {
			out["rssBytes"] = memory.WorkingSet
		}
	}
	return out
}
