package ipc

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
)

const MaxFrame = 4 * 1024 * 1024

var (
	ErrFrameTooLarge = errors.New("ipc: frame too large")
	ErrFrameCR       = errors.New("ipc: carriage return")
)

// ReadFrame reads one NDJSON frame, including its trailing newline.
// The returned slice is owned by the caller.
func ReadFrame(r *bufio.Reader) ([]byte, error) {
	var buf bytes.Buffer
	for {
		frag, err := r.ReadSlice('\n')
		if bytes.IndexByte(frag, '\r') >= 0 {
			return nil, ErrFrameCR
		}
		if buf.Len()+len(frag) > MaxFrame {
			return nil, ErrFrameTooLarge
		}
		buf.Write(frag)
		if err == bufio.ErrBufferFull {
			continue
		}
		if err != nil {
			return nil, err
		}
		return buf.Bytes(), nil
	}
}

type request struct {
	id     uint64
	method string
	params json.RawMessage
	badID  bool
}

func parseRequest(frame []byte) (request, error) {
	dec := json.NewDecoder(bytes.NewReader(frame))
	dec.UseNumber()
	var raw map[string]json.RawMessage
	if err := dec.Decode(&raw); err != nil {
		return request{}, err
	}
	var extra any
	if err := dec.Decode(&extra); err != io.EOF {
		return request{}, errors.New("ipc: trailing json")
	}
	req := request{params: raw["params"]}
	idRaw, ok := raw["id"]
	if !ok || len(bytes.TrimSpace(idRaw)) == 0 || string(idRaw) == "null" {
		req.badID = true
	} else {
		numDec := json.NewDecoder(bytes.NewReader(idRaw))
		numDec.UseNumber()
		var num json.Number
		if err := numDec.Decode(&num); err != nil {
			req.badID = true
		} else if i, err := num.Int64(); err != nil || i < 1 || i > 1<<53-1 {
			req.badID = true
		} else {
			req.id = uint64(i)
		}
	}
	if method, ok := raw["method"]; ok {
		var s string
		if err := json.Unmarshal(method, &s); err != nil || s == "" {
			return request{}, errors.New("ipc: method")
		}
		req.method = s
	}
	if len(req.params) > 0 && string(req.params) != "null" {
		var probe any
		if err := json.Unmarshal(req.params, &probe); err != nil {
			return request{}, err
		}
		if _, ok := probe.(map[string]any); !ok {
			return request{}, errors.New("ipc: params")
		}
	}
	return req, nil
}
