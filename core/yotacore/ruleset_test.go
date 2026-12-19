package yotacore

import (
	"bytes"
	"compress/zlib"
	"testing"

	"github.com/sagernet/sing-box/common/srs"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/json/badoption"
)

func TestCheckRuleSetAcceptsParserRoundTrip(t *testing.T) {
	data := mustRuleSet(t, "allowed.example")
	info, err := InspectRuleSet(data)
	if err != nil {
		t.Fatal(err)
	}
	if info.Version != int(C.RuleSetVersionCurrent) || info.Domains != 1 || info.Rules == 0 {
		t.Fatalf("%+v", info)
	}
	if len(info.Samples) != 1 || info.Samples[0] != "allowed.example" {
		t.Fatalf("samples %+v", info.Samples)
	}
}

func TestCheckRuleSetRejectsDamagedBodies(t *testing.T) {
	cases := []struct {
		name string
		data []byte
	}{
		{name: "empty", data: nil},
		{name: "bad magic", data: []byte("XXX\x05zzzz")},
		{name: "version", data: []byte{'S', 'R', 'S', 9, 1, 2, 3, 4}},
		{name: "zlib garbage", data: append([]byte{'S', 'R', 'S', 5}, zlibOf(t, []byte{1, 2, 3, 4})...)},
		{name: "bomb", data: append([]byte{'S', 'R', 'S', 5}, zlibOf(t, bytes.Repeat([]byte{0}, RuleSetMaxDecodedBytes+1))...)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if err := CheckRuleSet(tc.data); err == nil {
				t.Fatal("accepted")
			}
		})
	}
}

func mustRuleSet(t *testing.T, domain string) []byte {
	t.Helper()
	var buf bytes.Buffer
	err := srs.Write(&buf, option.PlainRuleSet{
		Rules: []option.HeadlessRule{{
			Type:           C.RuleTypeDefault,
			DefaultOptions: option.DefaultHeadlessRule{Domain: badoption.Listable[string]{domain}},
		}},
	}, C.RuleSetVersionCurrent)
	if err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func zlibOf(t *testing.T, payload []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	writer := zlib.NewWriter(&buf)
	if _, err := writer.Write(payload); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}
