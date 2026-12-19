// yotacheck runs (or just validates) a sing-box config with the same
// embedded core as the Yotavpn app. Useful for testing servers:
//
//	yotacheck -c config.json          # run until Ctrl+C
//	yotacheck -c config.json -check   # validate only
package main

import (
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"github.com/assassins377/yotavpn/core/internal/daemon"
	"github.com/assassins377/yotavpn/core/yotacore"
)

func main() {
	path := flag.String("c", "config.json", "path to sing-box config")
	checkOnly := flag.Bool("check", false, "validate config and exit")
	version := flag.Bool("version", false, "print YotaVPN, sing-box, and fork versions")
	ruleSet := flag.String("ruleset", "", "validate a sing-box .srs file and print a summary")
	flag.Parse()
	if *version {
		fmt.Print(yotacore.CurrentCoreBuild().Lines(daemon.Version))
		return
	}
	if *ruleSet != "" {
		data, err := os.ReadFile(*ruleSet)
		if err != nil {
			fatal(err)
		}
		info, err := yotacore.InspectRuleSet(data)
		if err != nil {
			fatal(err)
		}
		fmt.Printf("ok bytes=%d decoded=%d version=%d rules=%d domains=%d suffixes=%d keywords=%d ip=%d samples=%q\n",
			len(data), info.Decoded, info.Version, info.Rules, info.Domains, info.Suffixes, info.Keywords, info.IPs, info.Samples)
		return
	}
	data, err := os.ReadFile(*path)
	if err != nil {
		fatal(err)
	}
	if *checkOnly {
		if err := yotacore.Check(string(data)); err != nil {
			fatal(err)
		}
		fmt.Println("config OK")
		return
	}
	yotacore.SetLogCallback(func(level, message string) {
		fmt.Fprintf(os.Stderr, "[%s] %s\n", level, message)
	})
	if err := yotacore.Start(string(data)); err != nil {
		fatal(err)
	}
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, os.Interrupt, syscall.SIGTERM)
	<-sig
	if err := yotacore.Stop(); err != nil {
		fatal(err)
	}
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, "yotacheck:", err)
	os.Exit(1)
}
