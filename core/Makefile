# Yotavpn core. Pinned to sing-box v1.14.9, replaced by the XHTTP fork (see go.mod).
TAGS    ?= with_quic,with_utls,with_gvisor,with_clash_api,badlinkname,tfogo_checklinkname0
# Matches release/LDFLAGS in the pinned sing-box version.
LINKNAME_FLAGS ?= -checklinkname=0
LDFLAGS ?= -s -w -buildid= $(LINKNAME_FLAGS) -X runtime.godebugDefault=multipathtcp=0,tlssha1=1
GO_TEST_FLAGS ?=
OUT     ?= ../app/native
LINUX_OUT ?= $(OUT)/linux
GOFLAGS_COMMON = -trimpath -tags "$(TAGS)" -ldflags "$(LDFLAGS)"

.PHONY: all vet test check daemon linux windows android android-libbox clean

all: vet check linux

vet:
	go vet -tags "$(TAGS)" ./...

test:
	go test $(GO_TEST_FLAGS) -tags "$(TAGS)" -ldflags "$(LINKNAME_FLAGS)" ./...

# CLI for testing server configs: ./bin/yotacheck -c config.json
check:
	go build $(GOFLAGS_COMMON) -o bin/yotacheck ./cmd/yotacheck

# Privileged desktop daemon. CGO stays off: the process links yotacore directly.
daemon:
	CGO_ENABLED=0 go build -trimpath -tags "$(TAGS)" -ldflags "$(LDFLAGS) -X github.com/assassins377/yotavpn/core/internal/daemon.Version=0.1.23" -o bin/yotavpnd ./cmd/yotavpnd

# Desktop Linux: FFI library (needs gcc) and the standalone TUN process.
linux:
	mkdir -p $(LINUX_OUT)
	CGO_ENABLED=1 GOOS=linux go build $(GOFLAGS_COMMON) -buildmode=c-shared -o $(LINUX_OUT)/libyotacore.so ./cshared
	CGO_ENABLED=0 GOOS=linux go build $(GOFLAGS_COMMON) -o $(LINUX_OUT)/yotavpn-tun ./cmd/yotavpn-tun

# Desktop Windows: yotacore.dll (native on Windows with MinGW, or cross with
# CC=x86_64-w64-mingw32-gcc on Linux)
windows:
	mkdir -p $(OUT)/windows
	CGO_ENABLED=1 GOOS=windows GOARCH=amd64 CC=$${CC:-x86_64-w64-mingw32-gcc} go build $(GOFLAGS_COMMON) -buildmode=c-shared -o $(OUT)/windows/yotacore.dll ./cshared

# Android: yotacore.aar via gomobile (needs ANDROID_HOME + NDK).
#   go install golang.org/x/mobile/cmd/gomobile@latest && gomobile init
# Reference for a full-featured build: sing-box's own
#   go run ./cmd/internal/build_libbox -target android
# in a sing-box checkout (produces libbox.aar used by SFA).
android:
	mkdir -p ../app/android/app/libs
	gomobile bind -v -target=android/arm64,android/arm,android/amd64 -androidapi 21 \
		-javapkg=io.yotavpn.core -trimpath -tags "$(TAGS)" -ldflags "$(LDFLAGS)" \
		-o ../app/android/app/libs/yotacore.aar ./mobile

clean:
	rm -rf bin $(OUT)
