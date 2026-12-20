package yotacore

import (
	"runtime/debug"
	"strings"
)

const (
	singBoxModule = "github.com/sagernet/sing-box"
	forkModule    = "github.com/assassins377/sing-box"
)

// CoreBuild is the sing-box module linked into this binary.
// Fork is empty for an unmodified upstream module.
// A filesystem replace is reported as "local" and the path is not kept.
type CoreBuild struct {
	Upstream     string
	Fork         string
	Experimental bool
}

// CurrentCoreBuild reads the module metadata of the running binary.
func CurrentCoreBuild() CoreBuild {
	info, ok := debug.ReadBuildInfo()
	if !ok {
		return CoreBuild{Upstream: SingBoxVersion}
	}
	for _, dep := range info.Deps {
		if dep.Path != singBoxModule {
			continue
		}
		replacePath, replaceVersion := "", ""
		if dep.Replace != nil {
			replacePath = dep.Replace.Path
			replaceVersion = dep.Replace.Version
		}
		return interpretSingBox(dep.Version, replacePath, replaceVersion, dep.Replace != nil)
	}
	return CoreBuild{Upstream: SingBoxVersion}
}

func interpretSingBox(version, replacePath, replaceVersion string, hasReplace bool) CoreBuild {
	build := CoreBuild{Upstream: SingBoxVersion}
	switch version {
	case "":
	case "(devel)":
		build.Upstream = "(devel)"
		build.Experimental = true
	default:
		build.Upstream = trimVersion(version)
	}
	if hasReplace {
		build.Experimental = true
		build.Fork = forkLabel(replacePath, replaceVersion)
	}
	return build
}

// DisplayVersion identifies a fork without exposing replacement paths.
func (b CoreBuild) DisplayVersion() string {
	if b.Fork != "" {
		return b.Fork
	}
	if b.Experimental {
		return b.Upstream + " (experimental)"
	}
	return b.Upstream
}

// Lines is the yotacheck -version text.
func (b CoreBuild) Lines(yotaVPN string) string {
	var buf strings.Builder
	buf.WriteString("YotaVPN ")
	buf.WriteString(yotaVPN)
	buf.WriteByte('\n')
	buf.WriteString("sing-box ")
	buf.WriteString(b.Upstream)
	buf.WriteByte('\n')
	if b.Fork != "" {
		buf.WriteString("fork ")
		buf.WriteString(b.Fork)
		buf.WriteByte('\n')
	}
	if b.Experimental {
		buf.WriteString("experimental yes\n")
	} else {
		buf.WriteString("experimental no\n")
	}
	return buf.String()
}

func trimVersion(version string) string {
	return strings.TrimPrefix(version, "v")
}

func forkLabel(path, version string) string {
	if path == forkModule {
		if version == "" {
			return "replaced"
		}
		return trimVersion(version)
	}
	if looksLikeLocalPath(path) {
		return "local"
	}
	if version != "" {
		return trimVersion(version)
	}
	return "replaced"
}

func looksLikeLocalPath(path string) bool {
	return strings.ContainsAny(path, `\:`) || strings.HasPrefix(path, "/") || strings.HasPrefix(path, ".")
}
