//go:build !windows && !linux

package ipc

func processResources() map[string]any { return map[string]any{} }
