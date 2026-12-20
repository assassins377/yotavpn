// Command cshared builds the desktop core library (yotacore.dll /
// libyotacore.so) consumed by the Flutter app through dart:ffi.
//
// ABI (all strings are UTF-8, returned strings must be freed with YotaFree):
//
//	char* YotaStart(const char* config) // NULL on success, error text otherwise
//	char* YotaStop(void)                // NULL on success, error text otherwise
//	char* YotaStatus(void)              // "stopped" | "starting" | "running" | "error"
//	int   YotaDiagnosticsPort(void)     // actual loopback port, or zero
//	char* YotaLastError(void)
//	char* YotaPollLogs(void)            // buffered "level\tmessage\n" lines, may be ""
//	char* YotaVersion(void)             // pinned sing-box version
//	char* YotaCheck(const char* config) // NULL if config is valid
//	char* YotaCheckRuleSet(const char* data, int length) // NULL if the .srs parses
//	void  YotaFree(char* p)
//
// Logs are polled instead of pushed so Dart never gets called back on a
// foreign Go thread.
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"strings"
	"sync"
	"unsafe"

	"github.com/assassins377/yotavpn/core/yotacore"
)

const maxBufferedLogs = 2000

var (
	logMu  sync.Mutex
	logBuf []string
)

func init() {
	yotacore.SetLogCallback(func(level, message string) {
		logMu.Lock()
		defer logMu.Unlock()
		if len(logBuf) >= maxBufferedLogs {
			logBuf = logBuf[len(logBuf)-maxBufferedLogs/2:]
		}
		logBuf = append(logBuf, level+"\t"+strings.ReplaceAll(message, "\n", " "))
	})
}

func errString(err error) *C.char {
	if err == nil {
		return nil
	}
	return C.CString(err.Error())
}

//export YotaStart
func YotaStart(config *C.char) *C.char {
	return errString(yotacore.Start(C.GoString(config)))
}

//export YotaStop
func YotaStop() *C.char {
	return errString(yotacore.Stop())
}

//export YotaStatus
func YotaStatus() *C.char {
	return C.CString(yotacore.Status())
}

//export YotaDiagnosticsPort
func YotaDiagnosticsPort() C.int {
	return C.int(yotacore.DiagnosticsPort())
}

//export YotaLastError
func YotaLastError() *C.char {
	return C.CString(yotacore.LastError())
}

//export YotaPollLogs
func YotaPollLogs() *C.char {
	logMu.Lock()
	lines := logBuf
	logBuf = nil
	logMu.Unlock()
	if len(lines) == 0 {
		return C.CString("")
	}
	return C.CString(strings.Join(lines, "\n") + "\n")
}

//export YotaVersion
func YotaVersion() *C.char {
	return C.CString(yotacore.CurrentCoreBuild().DisplayVersion())
}

//export YotaCheck
func YotaCheck(config *C.char) *C.char {
	return errString(yotacore.Check(C.GoString(config)))
}

//export YotaCheckRuleSet
func YotaCheckRuleSet(data *C.char, length C.int) *C.char {
	if data == nil || length <= 0 {
		return C.CString("empty rule-set")
	}
	buf := C.GoBytes(unsafe.Pointer(data), length)
	return errString(yotacore.CheckRuleSet(buf))
}

//export YotaFree
func YotaFree(p *C.char) {
	if p != nil {
		C.free(unsafe.Pointer(p))
	}
}

func main() {}
