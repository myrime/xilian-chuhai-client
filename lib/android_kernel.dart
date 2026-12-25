import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

/// 犀联出海 · 安卓端 mihomo 内核桥接
///
/// ★ 仅安卓生效。架构：
///   - VpnService（XilianVpnService，主进程）establish 后 detachFd，
///     fd 经 MethodChannel 传给 Dart（同进程，fd 即普通 int）；
///   - Dart 把 fd 写进 YAML 的 tun.file-descriptor，FFI 调内核：
///     XilianInit（home/config 路径）→ XilianStart（hub.Parse 读文件）；
///   - 断开：XilianStop（OFF 配置，内核确定性关 fd）→ MethodChannel stopTun。
///
/// 环回：XilianVpnService 在 establish 前捕获底层网络并 bindProcessToNetwork，
/// App 自身流量（含 127.0.0.1:9090 REST）不走隧道，避免自环。
class AndroidKernel {
  AndroidKernel._();

  static final AndroidKernel instance = AndroidKernel._();

  static const MethodChannel _channel = MethodChannel('city.the9.xilian/kernel');
  static const MethodChannel _fdChannel =
      MethodChannel('city.the9.xilian/kernel/fd');

  bool _channelReady = false;
  bool _kernelReady = false;
  bool _connected = false;
  String _secret = '';
  int _currentFd = -1;

  /// 隧道被系统/用户外部终止时的回调（ProxyService 注册，同步 UI 状态）
  static void Function()? onTunnelLostExternally;

  /// 连接状态（Dart 视角：隧道已建立且内核已应用配置）
  bool get connected => _connected;

  /// ★ 仅安卓：查询 Kotlin 侧 VpnService 是否仍有存活隧道。
  ///   用于冷启动清理：进程被前台服务续命后（如从最近任务划掉再打开），
  ///   旧隧道/旧通知可能残留，与新引擎的"未连接"状态不一致。
  Future<bool> isTunRunning() async {
    _ensureChannel();
    try {
      return await _channel.invokeMethod<bool>('isVpnRunning') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 当前隧道 fd（未连接为 -1）。热重载时 tun 段不变，fd 复用。
  int get currentFd => _currentFd;

  /// external-controller 鉴权密钥（YAML 写入后与 _mihomoGet 等一致）
  String get secret => _secret;

  void _ensureChannel() {
    if (_channelReady) return;
    _channelReady = true;
    _fdChannel.setMethodCallHandler(_onFdCall);
  }

  Future<void> _onFdCall(MethodCall call) async {
    if (call.method == 'tunStopped') {
      // 系统/用户终止了隧道（如进程被杀后重建、用户在系统设置断开）
      _kernelReady = false;
      _connected = false;
      _currentFd = -1;
      onTunnelLostExternally?.call();
    }
  }

  /// 启动隧道 + 内核。[yaml] 为已含 tun.file-descriptor 的完整配置。
  /// 返回后 connected == true（失败抛异常）。
  Future<void> connect(String yaml, String secret) async {
    _ensureChannel();
    _secret = secret;

    // Kotlin 侧持有 result 直到 fd 就绪（success(fd)）或失败（error）。
    final int fd;
    try {
      fd = await _channel.invokeMethod<int>('startTun') ?? -1;
    } on PlatformException catch (e) {
      throw Exception(_describePlatformError(e));
    }
    if (fd <= 0) {
      throw Exception('VPN 隧道建立失败（fd 无效）');
    }
    _currentFd = fd;

    // fd 注入 YAML → 落盘 → 内核初始化并应用
    final yamlFd = yaml.replaceAll('{{FD}}', '$fd');
    final dir = Directory.systemTemp;
    final file = File('${dir.path}/xilian_config.yaml');
    await file.writeAsString(yamlFd);

    final home = dir.path;
    final rc = _xilianInit(home, file.path);
    if (rc != 0) {
      throw Exception('内核初始化失败：${_lastError()}');
    }
    final rc2 = _xilianStart();
    if (rc2 != 0) {
      throw Exception('内核启动失败：${_lastError()}');
    }
    _kernelReady = true;
    _connected = true;
  }

  /// 热重载：场景切换等只改规则的场景。tun 段不变 → 内核走 OnReload，
  /// 不重启隧道（fd 不变，比 Windows 全重启快）。
  Future<void> reload(String yaml) async {
    if (!_kernelReady) throw Exception('内核未初始化');
    final dir = Directory.systemTemp;
    final file = File('${dir.path}/xilian_config.yaml');
    await file.writeAsString(yaml);
    final rc = _xilianStart();
    if (rc != 0) {
      throw Exception('内核热重载失败：${_lastError()}');
    }
  }

  /// 断开：先内核关 fd（OFF 配置），再停 VpnService。顺序不可反。
  Future<void> disconnect() async {
    if (_kernelReady) {
      _xilianStop();
      _kernelReady = false;
    }
    _connected = false;
    _currentFd = -1;
    await _channel.invokeMethod<void>('stopTun');
  }

  /// 内核版本信息（诊断用）
  String version() {
    _ensureChannel();
    final p = _lib.version();
    if (p == nullptr) return 'unknown';
    final s = p.toDartString();
    _lib.free(p);
    return s;
  }

  String _lastError() {
    final p = _lib.lastError();
    if (p == nullptr) return '';
    final s = p.toDartString();
    _lib.free(p);
    return s;
  }

  /// Kotlin 侧 MethodChannel error → 用户可读文案
  String _describePlatformError(PlatformException e) {
    switch (e.code) {
      case 'vpn_denied':
        return '用户取消了 VPN 授权，无法建立隧道';
      case 'busy':
        return '已有连接请求进行中，请稍候';
      case 'vpn_failed':
        return e.message ?? 'VPN 隧道建立失败';
      default:
        return 'VPN 隧道建立失败：${e.message ?? e.code}';
    }
  }

  int _xilianInit(String home, String config) {
    final h = home.toNativeUtf8();
    final c = config.toNativeUtf8();
    final rc = _lib.init(h, c);
    malloc.free(h);
    malloc.free(c);
    return rc;
  }

  int _xilianStart() => _lib.start();

  int _xilianStop() => _lib.stop();

  // ── FFI 绑定 ──────────────────────────────────────────────

  late final _KernelBindings _lib = _openLib();

  static _KernelBindings _openLib() {
    if (!Platform.isAndroid) {
      throw UnsupportedError('AndroidKernel 仅支持安卓');
    }
    final dy = DynamicLibrary.open('libxilian_kernel.so');
    return _KernelBindings(
      dy.lookupFunction<Int32 Function(Pointer<Utf8>, Pointer<Utf8>),
          int Function(Pointer<Utf8>, Pointer<Utf8>)>('XilianInit'),
      dy.lookupFunction<Int32 Function(), int Function()>('XilianStart'),
      dy.lookupFunction<Int32 Function(), int Function()>('XilianStop'),
      dy.lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
          'XilianLastError'),
      dy.lookupFunction<Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)>('XilianFree'),
      dy.lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
          'XilianVersion'),
    );
  }
}

class _KernelBindings {
  const _KernelBindings(this.init, this.start, this.stop, this.lastError,
      this.free, this.version);

  final int Function(Pointer<Utf8>, Pointer<Utf8>) init;
  final int Function() start;
  final int Function() stop;
  final Pointer<Utf8> Function() lastError;
  final void Function(Pointer<Utf8>) free;
  final Pointer<Utf8> Function() version;
}