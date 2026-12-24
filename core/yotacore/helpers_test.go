package yotacore

import (
	"net"
	"testing"
)

func useCore(t *testing.T) func() {
	t.Helper()
	if err := Stop(); err != nil {
		t.Fatal(err)
	}
	return func() {
		if err := Stop(); err != nil {
			t.Errorf("cleanup stop: %v", err)
		}
	}
}

func freePort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	ln.Close()
	return port
}
