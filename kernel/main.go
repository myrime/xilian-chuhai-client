// Package main 是犀联出海安卓端的 mihomo 内核桥接层。
//
// 内核源码为 MetaCubeX/mihomo（Alpha 分支，GPL-3.0）的本地副本，
// 通过 go.mod 的 replace 指令引入。本文件不编译内核自带的 main.go
// （那是 CLI 入口），只导入其子包并复刻 main.go 的关键启动序列：
//
//	XilianInit  -> C.SetHomeDir / C.SetConfig / config.Init
//	XilianStart -> hub.Parse(nil)（从 C.Path.Config() 读配置并应用）
//	XilianStop  -> hub.Parse(OFF 配置字节)（关 TUN fd / 关监听 / 停 REST API）
//
// 停止语义说明：不用 executor.Shutdown()——它不重置 listener.LastTunConf，
// 而 ReCreateTun 会先比较 tunConf.Equal(LastTunConf)，若 OS 复用同一 fd 号
// 会导致 TUN 静默不重启。走 OFF 配置则 fd=0 与运行态 fd>0 必然不等，
// 确定性触发 closeTunListener()。
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"fmt"
	"net"
	"runtime"
	"strings"
	"sync"
	"unsafe"

	"github.com/metacubex/mihomo/config"
	mc "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/constant/features"
	"github.com/metacubex/mihomo/hub"
)

// main 在 -buildmode=c-shared 下不会被调用，但必须存在。
func main() {}

// offConfigYAML 是"停止"语义的配置：所有入站端口归零、REST API 关闭、TUN 关闭。
//
// 已实证的内核行为（listener.go / hub.go）：
//   - port 0 -> portIsZero -> ReCreateHTTP/Socks/Mixed 关闭旧监听后直接返回；
//   - external-controller 为空 -> route.ReCreateServer 关闭旧 REST API 且不新建；
//   - tun.enable=false 且 file-descriptor 缺省(0) -> Tun.Equal(LastTunConf) 必为
//     false -> closeTunListener() 关闭 TUN fd。
const offConfigYAML = `mixed-port: 0
socks-port: 0
port: 0
redir-port: 0
tproxy-port: 0
external-controller: ""
external-ui: ""
tun:
  enable: false
`

var (
	lastErrMu  sync.Mutex
	lastErrStr string
)

func setLastError(err error) {
	lastErrMu.Lock()
	defer lastErrMu.Unlock()
	if err == nil {
		lastErrStr = ""
		return
	}
	lastErrStr = err.Error()
}

func getLastError() string {
	lastErrMu.Lock()
	defer lastErrMu.Unlock()
	return lastErrStr
}

// guardPanic 兜底捕获 cgo 边界内的 panic，转为错误码 + lastError，
// 避免 panic 穿越 FFI 边界导致进程崩溃。
func guardPanic(op string) {
	if r := recover(); r != nil {
		buf := make([]byte, 4096)
		for i := 0; i < 4; i++ {
			n := runtime.Stack(buf, false)
			if n <= len(buf) {
				buf = buf[:n]
				break
			}
			buf = make([]byte, len(buf)*2)
		}
		setLastError(fmt.Errorf("%s panic: %v\n%s", op, r, buf))
	}
}

// initDone 防止重复初始化。
var initDone bool
var initMu sync.Mutex

// XilianInit 初始化内核主目录与配置文件路径。
//
// homeDir:    应用私有目录（Dart 侧 getApplicationSupportDirectory 或类似）
// configFile: 配置文件绝对路径（Dart 须在 XilianStart 之前把 YAML 写到这里）
//
// 返回 0 成功，非 0 失败（错误详情用 XilianLastError 取）。
//
//export XilianInit
func XilianInit(homeDir, configFile *C.char) C.int {
	defer guardPanic("XilianInit")

	initMu.Lock()
	defer initMu.Unlock()
	if initDone {
		return 0
	}

	h := C.GoString(homeDir)
	f := C.GoString(configFile)
	if h == "" {
		setLastError(fmt.Errorf("XilianInit: homeDir is empty"))
		return 1
	}

	// 防御性措施（复刻内核 main.go）：拦截误用 Go 默认解析器的代码路径。
	// 内核所有出站解析都走自有 dialer/DNS，走到这里说明有 bug——记录堆栈但不杀进程。
	net.DefaultResolver.PreferGo = true
	net.DefaultResolver.Dial = func(ctx context.Context, network, address string) (net.Conn, error) {
		buf := make([]byte, 4096)
		for i := 0; i < 4; i++ {
			n := runtime.Stack(buf, true)
			if n <= len(buf) {
				buf = buf[:n]
				break
			}
			buf = make([]byte, len(buf)*2)
		}
		setLastError(fmt.Errorf("net.DefaultResolver.Dial should never be called: %s\n%s", address, buf))
		return nil, fmt.Errorf("default resolver intercepted")
	}

	mc.SetHomeDir(h)
	if f != "" {
		mc.SetConfig(f)
	}

	if err := config.Init(mc.Path.HomeDir()); err != nil {
		setLastError(fmt.Errorf("config.Init: %w", err))
		return 1
	}

	initDone = true
	setLastError(nil)
	return 0
}

// XilianStart 从 C.Path.Config() 读取配置并应用（启动/重载/TUN 切换共用）。
// 返回 0 成功，1 失败。
//
//export XilianStart
func XilianStart() C.int {
	defer guardPanic("XilianStart")

	initMu.Lock()
	done := initDone
	initMu.Unlock()
	if !done {
		setLastError(fmt.Errorf("XilianStart: not initialized"))
		return 1
	}

	if err := hub.Parse(nil); err != nil {
		setLastError(err)
		return 1
	}
	setLastError(nil)
	return 0
}

// XilianStop 应用 OFF 配置：关闭 TUN fd、关闭全部入站监听、停止 REST API。
// 返回 0 成功，1 失败。
//
//export XilianStop
func XilianStop() C.int {
	defer guardPanic("XilianStop")

	initMu.Lock()
	done := initDone
	initMu.Unlock()
	if !done {
		setLastError(fmt.Errorf("XilianStop: not initialized"))
		return 1
	}

	if err := hub.Parse([]byte(offConfigYAML)); err != nil {
		setLastError(err)
		return 1
	}
	setLastError(nil)
	return 0
}

// XilianLastError 返回最近一次错误信息（UTF-8 C 字符串），无错误时返回 NULL。
// 调用方必须用 XilianFree 释放。
//
//export XilianLastError
func XilianLastError() *C.char {
	msg := getLastError()
	if msg == "" {
		return nil
	}
	return C.CString(msg)
}

// XilianFree 释放由 XilianLastError 等返回的 C 字符串。
//
//export XilianFree
func XilianFree(p *C.char) {
	if p != nil {
		C.free(unsafe.Pointer(p))
	}
}

// XilianVersion 返回内核版本信息（mihomo 版本 + 构建标签），供 Dart 侧诊断。
// 调用方必须用 XilianFree 释放。
//
//export XilianVersion
func XilianVersion() *C.char {
	info := fmt.Sprintf("mihomo %s go %s %s/%s tags=[%s]",
		mc.Version, runtime.Version(), runtime.GOOS, runtime.GOARCH,
		strings.Join(features.Tags(), ","))
	return C.CString(info)
}