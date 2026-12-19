package yotacore

import (
	"bytes"
	"compress/zlib"
	"fmt"
	"io"

	"github.com/sagernet/sing-box/common/srs"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
)

const (
	// RuleSetMaxBytes is the compressed ceiling. The lists YotaVPN uses are
	// tens of kilobytes; 2 MiB stops a download before it is stored.
	RuleSetMaxBytes = 2 * 1024 * 1024
	// RuleSetMaxDecodedBytes caps zlib output so a small file cannot expand
	// without a limit. Real lists stay far below this.
	RuleSetMaxDecodedBytes = 8 * 1024 * 1024
)

// RuleSetInfo is a structural summary of a binary rule-set.
type RuleSetInfo struct {
	Version  int
	Decoded  int
	Rules    int
	Domains  int
	Suffixes int
	Keywords int
	IPs      int
	Samples  []string
}

// CheckRuleSet parses [data] with sing-box's own SRS reader.
// A file that fails this check must not replace the last good copy.
func CheckRuleSet(data []byte) error {
	_, err := InspectRuleSet(data)
	return err
}

// InspectRuleSet parses [data] and counts the rules sing-box would load.
func InspectRuleSet(data []byte) (RuleSetInfo, error) {
	var info RuleSetInfo
	if len(data) < 6 || len(data) > RuleSetMaxBytes {
		return info, fmt.Errorf("rule-set size %d is outside 6…%d", len(data), RuleSetMaxBytes)
	}
	if !bytes.Equal(data[:3], []byte("SRS")) {
		return info, fmt.Errorf("rule-set magic is not SRS")
	}
	version := data[3]
	info.Version = int(version)
	if version < 1 || version > C.RuleSetVersionCurrent {
		return info, fmt.Errorf("unsupported rule-set version %d", version)
	}
	decoded, err := inflateLimited(data[4:], RuleSetMaxDecodedBytes)
	if err != nil {
		return info, err
	}
	info.Decoded = len(decoded)
	if len(decoded) == 0 {
		return info, fmt.Errorf("rule-set zlib body is empty")
	}
	// recover dumps domain and IP matchers back into lists so the summary
	// can show what the file actually contains.
	parsed, err := srs.Read(bytes.NewReader(data), true)
	if err != nil {
		return info, err
	}
	plain, err := parsed.Upgrade()
	if err != nil {
		return info, err
	}
	for _, rule := range plain.Rules {
		walkRule(rule, &info)
	}
	if info.Rules == 0 {
		return info, fmt.Errorf("rule-set contains no rules")
	}
	return info, nil
}

func inflateLimited(payload []byte, max int) ([]byte, error) {
	reader, err := zlib.NewReader(bytes.NewReader(payload))
	if err != nil {
		return nil, fmt.Errorf("rule-set zlib: %w", err)
	}
	defer reader.Close()
	decoded, err := io.ReadAll(io.LimitReader(reader, int64(max)+1))
	if err != nil {
		return nil, fmt.Errorf("rule-set zlib: %w", err)
	}
	if len(decoded) > max {
		return nil, fmt.Errorf("rule-set decoded size exceeds %d", max)
	}
	return decoded, nil
}

func walkRule(rule option.HeadlessRule, info *RuleSetInfo) {
	info.Rules++
	if rule.Type == C.RuleTypeLogical {
		for _, child := range rule.LogicalOptions.Rules {
			walkRule(child, info)
		}
		return
	}
	item := rule.DefaultOptions
	info.Domains += len(item.Domain)
	info.Suffixes += len(item.DomainSuffix)
	info.Keywords += len(item.DomainKeyword)
	info.IPs += len(item.IPCIDR)
	for _, name := range item.Domain {
		addSample(info, name)
	}
	for _, name := range item.DomainSuffix {
		addSample(info, "."+name)
	}
	for _, name := range item.DomainKeyword {
		addSample(info, "*"+name+"*")
	}
}

func addSample(info *RuleSetInfo, name string) {
	if len(info.Samples) >= 8 || name == "" {
		return
	}
	info.Samples = append(info.Samples, name)
}
