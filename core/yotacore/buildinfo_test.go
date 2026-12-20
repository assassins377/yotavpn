package yotacore

import (
	"runtime/debug"
	"strings"
	"testing"
)

func TestDisplayVersion(t *testing.T) {
	for build, want := range map[CoreBuild]string{
		{Upstream: "1.14.9"}: "1.14.9",
		{Upstream: "1.14.9", Fork: "1.14.9-yotavpn.2", Experimental: true}: "1.14.9-yotavpn.2",
		{Upstream: "(devel)", Experimental: true}:                          "(devel) (experimental)",
	} {
		if got := build.DisplayVersion(); got != want {
			t.Errorf("got %q, want %q", got, want)
		}
	}
}

func TestCurrentCoreBuildMatchesModuleMetadata(t *testing.T) {
	build := CurrentCoreBuild()
	text := build.Lines("0.1.20")
	if strings.Contains(text, `\`) || strings.Contains(text, ":\\") || strings.Contains(strings.ToLower(text), "users") {
		t.Fatalf("version text exposes a local path:\n%s", text)
	}
	if !strings.HasPrefix(text, "YotaVPN 0.1.20\n") || !strings.Contains(text, "sing-box "+build.Upstream+"\n") {
		t.Fatalf("version text:\n%s", text)
	}
	info, ok := debug.ReadBuildInfo()
	if !ok {
		t.Fatal("no build info")
	}
	var want CoreBuild
	var found bool
	for _, dep := range info.Deps {
		if dep.Path != singBoxModule {
			continue
		}
		found = true
		replacePath, replaceVersion := "", ""
		if dep.Replace != nil {
			replacePath = dep.Replace.Path
			replaceVersion = dep.Replace.Version
		}
		want = interpretSingBox(dep.Version, replacePath, replaceVersion, dep.Replace != nil)
	}
	if !found {
		t.Fatal("sing-box is not in the build info")
	}
	if build != want {
		t.Fatalf("build %+v, module %+v", build, want)
	}
	if want.Fork != "" && !strings.Contains(text, "fork "+want.Fork+"\n") {
		t.Fatalf("version text:\n%s", text)
	}
	if want.Experimental {
		if !strings.Contains(text, "experimental yes\n") {
			t.Fatalf("version text:\n%s", text)
		}
	} else if !strings.Contains(text, "experimental no\n") || strings.Contains(text, "fork ") {
		t.Fatalf("version text:\n%s", text)
	}
}

func TestInterpretSingBox(t *testing.T) {
	published := interpretSingBox("v1.14.9", forkModule, "v1.14.9-yotavpn.1", true)
	if published.Upstream != "1.14.9" || published.Fork != "1.14.9-yotavpn.1" || !published.Experimental {
		t.Fatalf("%+v", published)
	}
	local := interpretSingBox("(devel)", "", "", false)
	if local.Upstream != "(devel)" || local.Fork != "" || !local.Experimental {
		t.Fatalf("%+v", local)
	}
	text := local.Lines("0.1.20")
	if strings.Contains(text, `\`) || strings.Contains(text, "fork ") || !strings.Contains(text, "experimental yes\n") {
		t.Fatalf("version text:\n%s", text)
	}
	stock := interpretSingBox("v1.14.9", "", "", false)
	if stock.Upstream != "1.14.9" || stock.Fork != "" || stock.Experimental {
		t.Fatalf("%+v", stock)
	}
}

func TestForkLabelHidesAFilesystemReplace(t *testing.T) {
	got := forkLabel(`C:\Users\secret\sing-box`, "v1.14.9-yotavpn.1")
	if got != "local" || strings.Contains(got, "secret") {
		t.Fatalf("label %q", got)
	}
	if forkLabel(forkModule, "v1.14.9-yotavpn.1") != "1.14.9-yotavpn.1" {
		t.Fatal(forkLabel(forkModule, "v1.14.9-yotavpn.1"))
	}
}
