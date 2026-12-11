//go:build tools

// Keeps golang.org/x/mobile in go.mod for `gomobile bind` (make android).
package tools

import _ "golang.org/x/mobile/bind"
