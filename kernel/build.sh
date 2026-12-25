#!/usr/bin/env bash
# 犀联出海安卓内核交叉编译脚本
#
# 产出：libxilian_kernel.so（arm64-v8a / armeabi-v7a）
# 落位：app-client/android/app/src/main/jniLibs/<abi>/
#
# 构建标签：cmfa（走 server_notandroid.go 的 no-op buildAndroidRules 路径，
#           非 root 不读 packages.xml；dns/route 的 android 补丁为纯 Go）。
# 注意：不加 with_gvisor——安卓端 TUN 栈用 mips（Metacubex 自研纯 Go 栈，
#       与 CFA 默认一致），gvisor 栈不需要。
#
# Go 文件名/标签约定（实证，go/build build.go:1959,1992）：
#   GOOS=android 时 `linux` 构建约束恒为真、`_linux.go` 后缀文件同样编译，
#   因此 mihomo/sing-tun 的 linux 实现（tun_linux.go 等）在安卓完整可用。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(dirname "$SCRIPT_DIR")"
JNI_DIR="$APP_DIR/android/app/src/main/jniLibs"

export PATH="/c/Go/bin:$PATH"
export GOFLAGS="-trimpath"

NDK_BIN="/c/Android/ndk/26.3.11579264/toolchains/llvm/prebuilt/windows-x86_64/bin"
# NDK 的 windows 工具链 wrapper 为 .cmd；Go cgo 在 Windows 上通过 exec 调用 CC，
# 直接指向 .cmd 即可（os/exec 支持 .bat/.cmd）。
CC_ARM64="$NDK_BIN/aarch64-linux-android23-clang.cmd"
CC_ARMV7="$NDK_BIN/armv7a-linux-androideabi21-clang.cmd"

BUILD_TAGS="cmfa"
LDFLAGS="-s -w"

build_one() {
  local goarch="$1" cc="$2" abi="$3" out="$JNI_DIR/$abi/libxilian_kernel.so"
  echo "==> building $abi (GOARCH=$goarch)"
  mkdir -p "$JNI_DIR/$abi"
  (
    cd "$SCRIPT_DIR"
    CGO_ENABLED=1 GOOS=android GOARCH="$goarch" CC="$cc" \
      go build -buildmode=c-shared -tags "$BUILD_TAGS" -ldflags "$LDFLAGS" -o "$out" .
  )
  ls -la "$out"
}

build_one arm64      "$CC_ARM64" arm64-v8a
build_one armeabi    "$CC_ARMV7" armeabi-v7a

echo "==> done"