package main

import (
	"flag"
	"fmt"
	"os"

	"github.com/assassins377/yotavpn/core/internal/daemon"
	"github.com/assassins377/yotavpn/core/internal/ipc"
	"github.com/assassins377/yotavpn/core/internal/transport"
)

func main() {
	if len(os.Args) < 2 {
		usage()
		os.Exit(2)
	}
	switch os.Args[1] {
	case "install":
		if err := transport.Install(); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	case "uninstall":
		if err := transport.Uninstall(); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	case "run":
		fs := flag.NewFlagSet("run", flag.ContinueOnError)
		fs.SetOutput(os.Stderr)
		socket := fs.String("socket", "", "путь unix-сокета, только Linux")
		if err := fs.Parse(os.Args[2:]); err != nil {
			os.Exit(2)
		}
		if err := run(*socket); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	default:
		usage()
		os.Exit(2)
	}
}

func run(socket string) error {
	dir, err := transport.RuntimeDir()
	if err != nil {
		return err
	}
	session := daemon.New(dir, nil)
	server := &ipc.Server{Control: ipc.DaemonControl{Session: session}}
	return transport.Serve(socket, session, server)
}

func usage() {
	fmt.Fprint(os.Stderr, `yotavpnd run [--socket путь]
yotavpnd install
yotavpnd uninstall
`)
}
