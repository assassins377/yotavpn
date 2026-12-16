//go:build windows

package transport

import (
	"bufio"
	"encoding/json"
	"io"
	"net"
	"os"
	"strconv"
	"testing"
	"time"

	"github.com/assassins377/yotavpn/core/internal/daemon"
	"github.com/assassins377/yotavpn/core/internal/ipc"
)

type memControl struct{}

func (memControl) Snapshot() ipc.Status { return ipc.Status{State: "stopped"} }
func (memControl) Start(string) (ipc.Status, *ipc.RPCError) {
	return ipc.Status{State: "stopped"}, nil
}
func (memControl) Stop() (ipc.Status, *ipc.RPCError) {
	return ipc.Status{State: "stopped"}, nil
}
func (memControl) Subscribe(func()) (<-chan daemon.Event, func()) {
	return make(chan daemon.Event), func() {}
}

func TestPipeRejectsForeignSID(t *testing.T) {
	name := `\\.\pipe\yotavpn-test-` + strconv.Itoa(os.Getpid())
	ln, err := listenPipe(name, "S-1-5-32-544")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go func() { _, _ = ln.Accept() }()
	client := dialRetry(t, name)
	defer client.Close()
	_ = client.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, err := io.ReadAll(client); err != nil && err != io.EOF {
		t.Fatal(err)
	}
}

func TestPipeHello(t *testing.T) {
	sid, err := currentUserSID()
	if err != nil {
		t.Fatal(err)
	}
	name := `\\.\pipe\yotavpn-hello-` + strconv.Itoa(os.Getpid())
	ln, err := listenPipe(name, sid)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go (&ipc.Server{Control: memControl{}, HelloTimeout: time.Hour}).Serve(t.Context(), ln)
	client := dialRetry(t, name)
	defer client.Close()
	if _, err := client.Write([]byte("{\"id\":1,\"method\":\"hello\",\"params\":{\"proto\":1}}\n")); err != nil {
		t.Fatal(err)
	}
	_ = client.SetReadDeadline(time.Now().Add(5 * time.Second))
	frame, err := ipc.ReadFrame(bufio.NewReader(client))
	if err != nil {
		t.Fatal(err)
	}
	var msg map[string]any
	if err := json.Unmarshal(frame, &msg); err != nil {
		t.Fatal(err)
	}
	result, _ := msg["result"].(map[string]any)
	if result["state"] != "stopped" || result["platform"] != "windows" {
		t.Fatalf("%s", frame)
	}
}

func dialRetry(t *testing.T, name string) net.Conn {
	t.Helper()
	var last error
	for i := 0; i < 50; i++ {
		conn, err := DialPipe(name)
		if err == nil {
			return conn
		}
		last = err
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal(last)
	return nil
}
