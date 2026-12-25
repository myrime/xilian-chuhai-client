# 犀联出海 · 客户端（Xilian Chuhai Client）

跨境电商 / 直播场景的代理加速客户端，Flutter 编写，支持 **Windows** 与 **Android**。
本仓库以 **GPL-3.0** 开源（见 [LICENSE](LICENSE)）。

## 为什么是 GPL-3.0

Android 端将 [mihomo](https://github.com/MetaCubeX/mihomo)（GPL-3.0）内核编译为
`libxilian_kernel.so` 并**进程内加载**（FFI 直调，非独立进程），构成衍生作品，
依 GPL-3.0 义务公开对应源码。mihomo 上游为 GPL-3.0，本仓库内核包装层
（`kernel/`）同样以 GPL-3.0 发布。

GPL-3.0 不禁止商业收费与服务（见许可证序言及第 10 节）：运营方可对订阅服务收费，
义务是向软件获取者提供对应源码。服务端（PHP）为独立作品、保持私有，不在本仓库
范围，亦不构成衍生作品（无代码共享/链接）。

## 目录结构

```
lib/            Flutter 客户端（Dart）
  android_kernel.dart   安卓内核桥接（FFI + MethodChannel）
  proxy_service.dart    代理连接编排（Windows TUN / 安卓 VpnService fd）
  config_template.dart  订阅配置模板（Windows / 安卓两种变体）
android/        Android 平台
  .../XilianVpnService.kt   VPN 隧道服务（TUN fd 模式，参数镜像 CFA）
  .../MainActivity.kt       MethodChannel 桥接 + VPN 授权流程
  .../jniLibs/              内核 .so（构建产物，不入库，build.sh 可重现）
windows/        Windows 平台（Inno Setup 安装包脚本）
kernel/         Go 内核包装层（mihomo 编译为 c-shared .so）
mihomo/         Windows 内核二进制（mihomo.exe，GPL-3.0）
test/           单元测试（配置模板变体）
```

## 构建

### 工具链

- Flutter 3.32.x stable（Dart 3.8+）
- Go 1.23+（仅安卓内核交叉编译需要）
- Android NDK 26/27（cgo 交叉编译用 clang）
- Android SDK（build-tools 34+）

### 1. 获取内核源码（pin 版本）

内核固定于 mihomo **Alpha 分支 `d3dadabf`**（2026-12 快照，Version 1.10.0）：

```bash
git clone https://github.com/MetaCubeX/mihomo .tmp_android_src/mihomo-kernel
cd .tmp_android_src/mihomo-kernel
git checkout d3dadabf
```

> `kernel/go.mod` 通过 `replace` 指向该本地副本。本仓库（公开仓库）中 replace
> 路径为 `../.tmp_android_src/mihomo-kernel`（相对 `kernel/`，即仓库根目录下）；
> 私有 monorepo 中为 `../../`（副本在工作区根）。除这一行外两仓库源码一致。

### 2. 编译安卓内核 .so

```bash
cd kernel
# 按本机 NDK 路径修改 build.sh 中 NDK_BIN 后：
bash build.sh    # 产出 arm64-v8a / armeabi-v7a 的 libxilian_kernel.so
                  # 落位 android/app/src/main/jniLibs/<abi>/
```

编译参数：`CGO_ENABLED=1 GOOS=android`、`-buildmode=c-shared`、
`-tags cmfa`、`-ldflags "-s -w"`；CC 指向 NDK 的
`aarch64-linux-android23-clang` / `armv7a-linux-androideabi21-clang`。

### 3. 构建应用

```bash
# Android（正式签名：android/key.properties + key.jks，缺失时回退 debug 签名）
flutter build apk --release

# Windows
flutter build windows --release
# 安装包：Inno Setup 编译 windows/install.iss
```

## 架构要点

- **订阅**：客户端只固化服务端地址与模板；节点由 mihomo 内核经 proxy-providers
  从订阅接口动态拉取（filter Tunnel/Landing）。
- **链式**：一级 Tunnel（中转）→ 二级 Landing（落地，`dialer-proxy` 经一级出国）。
- **Android TUN**：`VpnService.establish()` 的 fd 直交内核（YAML
  `tun.file-descriptor`），`stack: mips`（纯 Go 栈），无需 root；
  `bindProcessToNetwork` 保证 App 自身流量（REST 127.0.0.1:9090）不走隧道。
- **Windows**：系统 TUN（需管理员）+ 本地 REST 控制（external-controller）。
- **场景切换**：获客（国内直连）/ 直播（国内走代理）两套规则，热重载不重启隧道。

## 上游致谢

- [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) — 代理内核（GPL-3.0）
- [MetaCubeX/sing-tun](https://github.com/MetaCubeX/sing-tun) — TUN 栈（go.mod 依赖）
- [Flutter](https://flutter.dev) — 客户端框架（BSD-3-Clause）

完整 Go 依赖清单见 `kernel/go.mod` / `kernel/go.sum`。