package ipc

import (
	"bufio"
	"bytes"
	"strings"
	"testing"
)

func TestReadFrameLimit(t *testing.T) {
	big := bytes.NewReader(bytes.Repeat([]byte("a"), MaxFrame+1))
	_, err := ReadFrame(bufio.NewReader(big))
	if err != ErrFrameTooLarge {
		t.Fatal(err)
	}
	cr := bufio.NewReader(strings.NewReader("{\"id\":1}\r\n"))
	if _, err := ReadFrame(cr); err != ErrFrameCR {
		t.Fatal(err)
	}
	ok := bufio.NewReader(strings.NewReader("{\"id\":1,\"method\":\"status\"}\n"))
	frame, err := ReadFrame(ok)
	if err != nil {
		t.Fatal(err)
	}
	req, err := parseRequest(frame)
	if err != nil || req.id != 1 || req.method != "status" {
		t.Fatalf("%+v %v", req, err)
	}
}
