//go:build !linux

package tunlease

type Lease struct{}

func Prepare(_, config string, _ bool) (*Lease, string, error) { return nil, config, nil }
func (*Lease) Close()                                          {}
func (*Lease) Record() error                                   { return nil }

// StateDir is only used on Linux.
func StateDir(string) (string, error) { return "", nil }
