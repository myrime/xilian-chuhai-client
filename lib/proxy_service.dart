import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:win32_registry/win32_registry.dart';

import 'android_kernel.dart';
import 'api_client.dart';
import 'config_template.dart';

/// mihomo 内核 + Windows 系统代理控制服务
///
/// 连接流程：拉订阅 token → 用固化模板生成 config.yaml → 启动 mihomo 子进程
///          → 轮询探测 7890 端口就绪 → 设置系统代理 → InternetSetOption 刷新
/// 断开流程：清系统代理 + 刷新 → 终止 mihomo 子进程
///
/// ★ 配置模板固化在 App 底层（config_template.dart），服务端只下发「订阅 token」。
///   mihomo 通过 proxy-providers 动态拉节点（filter Tunnel/Landing 链式）。
/// ★ 关键修复：
///  1. 系统代理模式（模板不含 tun，防断网、免管理员）
///  2. 启动后轮询探测端口，内核没起来绝不假装"已连接"
///  3. 设系统代理后调用 wininet InternetSetOption 刷新，浏览器立即生效
class ProxyService {
  ProxyService._() {
    // ★ 安卓：隧道被系统/用户外部终止时同步 UI 状态（Windows 永不触发）
    AndroidKernel.onTunnelLostExternally = () {
      _connected = false;
    };
  }

  static final ProxyService instance = ProxyService._();

  Process? _process;
  bool _connected = false;
  String _secret = '123456';

  /// 缓存的订阅 token 与面板地址（connect 时保存；切场景直接复用，避免重新拉订阅）
  String _cachedToken = '';
  String _cachedPanelUrl = 'https://admin.laoning.vip';

  /// 记录被关闭 Forwarding 的网卡 ifIndex（断开时恢复）
  int? _forwardingDisabledIndex;

  /// 业务场景：'rule'=获客（国内直连）/ 'live'=直播（国内也走代理）
  String _scene = 'rule';

  bool get connected => _connected;
  String get scene => _scene;

  /// mihomo 配置里的 HTTP 代理端口（与 XB 下发配置一致）
  static const int httpPort = 7890;
  static const int apiPort = 9090;

  /// ★ mihomo external-controller 专用 HTTP 客户端：强制 DIRECT 直连 127.0.0.1:9090。
  ///   客户端会设置系统代理（127.0.0.1:7890），若不强制直连，
  ///   访问 9090 的请求会被系统代理劫持回 7890 形成自环超时（实测确认）。
  HttpClient? _apiHttpClient;
  http.Client get _mihomoClient {
    if (_apiHttpClient == null) {
      final c = HttpClient();
      c.findProxy = (uri) => 'DIRECT';
      c.connectionTimeout = const Duration(seconds: 4);
      _apiHttpClient = c;
    }
    return IOClient(_apiHttpClient!);
  }

  /// mihomo.exe 路径：与主程序 exe 同目录的 mihomo/ 子目录
  String get _exePath {
    final exe = File(Platform.resolvedExecutable);
    final dir = exe.parent.path;
    return '$dir${Platform.pathSeparator}mihomo${Platform.pathSeparator}mihomo.exe';
  }

  String get _configDir =>
      '${Directory.systemTemp.path}${Platform.pathSeparator}xilian_mihomo';
  String get _configPath => '$_configDir${Platform.pathSeparator}config.yaml';

  // ── 连接 / 断开 ────────────────────────────────────────────

  /// ★ 仅安卓：冷启动清理陈旧隧道。
  ///   进程被前台服务续命时（从最近任务划掉再打开），旧 VpnService/通知残留，
  ///   与新引擎"未连接"状态不一致（表现为：通知常驻、界面状态错乱）。
  ///   启动时若 Kotlin 侧隧道存活而本会话未连接 → 确定性停掉，保证干净起步。
  Future<void> cleanupStaleTunnelOnStartup() async {
    if (!Platform.isAndroid) return;
    try {
      final running = await AndroidKernel.instance.isTunRunning();
      debugPrint('[proxy] startup stale-tunnel check: running=$running');
      if (running) {
        await AndroidKernel.instance.disconnect();
      }
    } catch (e) {
      debugPrint('[proxy] startup stale-tunnel cleanup skipped: $e');
    }
  }

  /// 连接：拉订阅 token → 固化模板生成配置 → 启动内核 → 探测端口 → 设系统代理
  /// [scene] 'rule'=获客 / 'live'=直播；[refresh] 是否强制刷新订阅（切场景用缓存更快）
  Future<void> connect({String? scene, bool refresh = true}) async {
    if (scene != null) _scene = scene;
    await disconnect();

    if (Platform.isAndroid) {
      await _connectAndroid(refresh: refresh);
      return;
    }

    // ★ 关闭物理网卡 IPv4 Forwarding（ZeroTier/VMware 开启会导致 TUN DIRECT 回环）
    await _prepareNetwork();

    final sub = await ApiClient.instance.subscription(refresh: refresh);
    final token = sub['token'] as String? ?? '';
    final panelUrl =
        (sub['panel_url'] as String?)?.isNotEmpty == true
            ? sub['panel_url'] as String
            : 'https://admin.laoning.vip';
    if (token.isEmpty) {
      throw Exception('订阅 token 为空，无法启动代理');
    }
    _cachedToken = token;
    _cachedPanelUrl = panelUrl;

    await _startKernel();
  }

  /// ★ 安卓连接流程：拉订阅 → 生成安卓变体 YAML（tun fd 占位）→
  ///   VpnService 建隧道拿 fd → fd 注入 YAML → FFI 启动内核 → 探测 REST 端口。
  ///   环回由 XilianVpnService 的 bindProcessToNetwork 保证（App 自身流量不走隧道）。
  Future<void> _connectAndroid({required bool refresh}) async {
    final sub = await ApiClient.instance.subscription(refresh: refresh);
    final token = sub['token'] as String? ?? '';
    final panelUrl =
        (sub['panel_url'] as String?)?.isNotEmpty == true
            ? sub['panel_url'] as String
            : 'https://admin.laoning.vip';
    if (token.isEmpty) {
      throw Exception('订阅 token 为空，无法启动代理');
    }
    _cachedToken = token;
    _cachedPanelUrl = panelUrl;

    _secret = _randomSecret();
    final config = ConfigTemplate.build(
      panelUrl: _cachedPanelUrl,
      subscribeToken: _cachedToken,
      secret: _secret,
      scene: _scene,
      android: true,
    );

    await AndroidKernel.instance.connect(config, _secret);

    // ★ 轮询探测 REST API 就绪（内核没起来绝不假装"已连接"）
    final ok = await _waitForPort(apiPort, timeoutSec: 12);
    if (!ok) {
      await AndroidKernel.instance.disconnect();
      throw Exception('代理内核启动失败（REST $apiPort 未就绪）');
    }
    _connected = true;
  }

  /// 用缓存 token/面板地址生成配置并启动内核（不拉订阅）。
  /// ★ 切场景时直接复用缓存，只改 rules 两条 + 重启内核（约 1-2 秒），
  ///   不再走 subscription 接口，避免切换卡很久。
  Future<void> _startKernel() async {
    // ★ 启动前先清掉残留的旧 mihomo 进程（防 App 点 × 退出后子进程变孤儿、再启动堆积）
    await _killAllMihomo();

    // 随机生成 secret（external-controller 鉴权，不硬编码弱密钥）
    _secret = _randomSecret();

    // ★ 用固化模板 + token 生成完整配置（含场景：获客国内直连 / 直播国内走代理）
    final config = ConfigTemplate.build(
      panelUrl: _cachedPanelUrl,
      subscribeToken: _cachedToken,
      secret: _secret,
      scene: _scene,
    );

    final dir = Directory(_configDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    File(_configPath).writeAsStringSync(config);

    final exeFile = File(_exePath);
    if (!exeFile.existsSync()) {
      throw Exception('内核缺失：${_exePath}');
    }

    _process = await Process.start(
      _exePath,
      ['-d', _configDir, '-f', 'config.yaml'],
      workingDirectory: _configDir,
    );
    _process!.stdout.drain<void>();
    _process!.stderr.drain<void>();

    // ★ 轮询探测端口就绪（内核没起来就报错，不假装成功）
    final ok = await _waitForPort(httpPort, timeoutSec: 12);
    if (!ok) {
      _process?.kill();
      _process = null;
      throw Exception('代理内核启动失败（端口 $httpPort 未就绪）');
    }

    // ★ 设置系统代理；失败则报错（内核起了但没接管系统，等于没连上）
    final proxySet = _setSystemProxy(true);
    if (!proxySet) {
      _process?.kill();
      _process = null;
      throw Exception('系统代理设置失败，未能接管网络');
    }
    _connected = true;
  }

  /// 断开：清系统代理 + 终止内核 + 恢复 Forwarding
  Future<void> disconnect() async {
    if (Platform.isAndroid) {
      await _disconnectAndroid();
      return;
    }
    _setSystemProxy(false);
    if (_process != null) {
      _process!.kill();
      _process = null;
    }
    // ★ 兜底：杀掉所有残留 mihomo 进程（防 App 异常退出后的孤儿堆积）
    await _killAllMihomo();
    _connected = false;
    await _restoreForwarding();
  }

  /// ★ 安卓断开：先内核关 fd（OFF 配置，隧道消亡），再停 VpnService。
  ///   顺序不可反（先停服务会让内核对着已关闭的 fd 读写）。
  Future<void> _disconnectAndroid() async {
    try {
      await AndroidKernel.instance.disconnect();
    } catch (_) {
      // 内核未初始化/服务已停：忽略
    }
    _connected = false;
  }

  /// ★ 杀掉所有 mihomo 进程（根治孤儿进程：App 关闭时子进程不会自动退出，
  ///   必须显式 taskkill 兜底；无旧进程时返回非0，忽略即可）
  Future<void> _killAllMihomo() async {
    try {
      await Process.run('taskkill', ['/F', '/IM', 'mihomo.exe']);
    } catch (_) {
      // taskkill 失败（无进程/权限）不影响主流程
    }
  }

  /// ★ 关闭物理网卡 IPv4 Forwarding（ZeroTier/VMware 会开启，导致 TUN DIRECT 回环）
  /// 关闭后记录 ifIndex，断开时恢复。
  Future<void> _prepareNetwork() async {
    try {
      // 查默认网卡 ifIndex
      final idx = await Process.run('powershell', [
        '-NoProfile', '-Command',
        r"(Get-NetRoute -DestinationPrefix '0.0.0.0/0' | Sort-Object RouteMetric | Select-Object -First 1).InterfaceIndex",
      ]);
      final ifIndex = (idx.stdout as String).trim();
      if (ifIndex.isEmpty) return;
      // 查 Forwarding 状态
      final fwd = await Process.run('powershell', [
        '-NoProfile', '-Command',
        "(Get-NetIPInterface -InterfaceIndex $ifIndex -AddressFamily IPv4).Forwarding",
      ]);
      if ((fwd.stdout as String).trim() == 'Enabled') {
        await Process.run('powershell', [
          '-NoProfile', '-Command',
          "Set-NetIPInterface -InterfaceIndex $ifIndex -Forwarding Disabled",
        ]);
        _forwardingDisabledIndex = int.tryParse(ifIndex);
      }
    } catch (_) {
      // 关闭 Forwarding 失败不阻断连接（TUN 可能仍回环，但不至于崩）
    }
  }

  Future<void> _restoreForwarding() async {
    final idx = _forwardingDisabledIndex;
    if (idx == null) return;
    _forwardingDisabledIndex = null;
    try {
      await Process.run('powershell', [
        '-NoProfile', '-Command',
        "Set-NetIPInterface -InterfaceIndex $idx -Forwarding Enabled",
      ]);
    } catch (_) {}
  }

  // ── 内核控制（external-controller API）────────────────────

  Future<Map<String, dynamic>> _mihomoGet(String path) async {
    final resp = await _mihomoClient
        .get(Uri.parse('http://127.0.0.1:$apiPort$path'),
            headers: {'Authorization': 'Bearer $_secret'})
        .timeout(const Duration(seconds: 6));
    return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> _mihomoPut(String path,
      Map<String, dynamic> body) async {
    final resp = await _mihomoClient
        .put(Uri.parse('http://127.0.0.1:$apiPort$path'),
            headers: {
              'Authorization': 'Bearer $_secret',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(body))
        .timeout(const Duration(seconds: 6));
    if (resp.statusCode == 204) return {};
    return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> _mihomoDelete(String path) async {
    final resp = await _mihomoClient
        .delete(Uri.parse('http://127.0.0.1:$apiPort$path'),
            headers: {'Authorization': 'Bearer $_secret'})
        .timeout(const Duration(seconds: 6));
    if (resp.statusCode == 204) return {};
    return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  }

  /// 全部代理节点 + 分组（含当前选中、历史延迟）
  Future<Map<String, dynamic>> proxies() => _mihomoGet('/proxies');

  /// 单节点延迟测试（ms），失败返回 0
  /// ★ provider 节点不在 /proxies 顶层，此方法对 provider 节点会 404，
  ///   请优先用 testGroupDelay（/group/{group}/delay）。
  Future<int> testDelay(String name,
      {String url = 'http://www.gstatic.com/generate_204',
      int timeout = 5000}) async {
    try {
      final encoded = Uri.encodeComponent(name);
      final resp = await _mihomoClient
          .get(
            Uri.parse(
                'http://127.0.0.1:$apiPort/proxies/$encoded/delay?url=${Uri.encodeComponent(url)}&timeout=$timeout'),
            headers: {'Authorization': 'Bearer $_secret'},
          )
          .timeout(Duration(seconds: timeout ~/ 1000 + 3));
      final body = jsonDecode(utf8.decode(resp.bodyBytes)) as Map;
      final d = body['delay'];
      final raw = d is int ? d : (d is num ? d.toInt() : 0);
      return raw > 0 ? (raw / 2).round() : 0;
    } catch (_) {
      return 0;
    }
  }

  /// 测策略组内所有节点延迟，返回 {节点名: 延迟ms}
  /// ★ provider 动态节点不在 /proxies 顶层，必须用 /group/{group}/delay
  Future<Map<String, int>> testGroupDelay(String group,
      {String url = 'http://www.gstatic.com/generate_204',
      int timeout = 5000}) async {
    try {
      final resp = await _mihomoClient
          .get(
            Uri.parse(
                'http://127.0.0.1:$apiPort/group/${Uri.encodeComponent(group)}/delay?url=${Uri.encodeComponent(url)}&timeout=$timeout'),
            headers: {'Authorization': 'Bearer $_secret'},
          )
          .timeout(Duration(seconds: timeout ~/ 1000 + 5));
      final body = jsonDecode(utf8.decode(resp.bodyBytes)) as Map;
      final result = <String, int>{};
      // ★ mihomo 返回完整链路往返耗时，约为实际感知延迟 2 倍，统一除以 2
      body.forEach((k, v) {
        if (v is num) {
          final raw = v.toInt();
          result[k.toString()] = raw > 0 ? (raw / 2).round() : 0;
        }
      });
      return result;
    } catch (_) {
      return {};
    }
  }

  /// 切换策略组选中节点（如 SD-WAN 组）
  Future<void> switchNode(String group, String node) =>
      _mihomoPut('/proxies/${Uri.encodeComponent(group)}', {'name': node});

  /// ★ 断开所有活动连接：切换节点后调用，让已建立的 TCP/UDP 连接重连走新节点。
  ///   mihomo selector 切换只影响新建连接，必须显式 DELETE /connections 才断旧连接。
  Future<void> closeAllConnections() => _mihomoDelete('/connections');

  /// 切换业务场景（获客 rule ↔ 直播 live）
  /// ★ 直播不是 global——是 rule 配置修改（国内直连两条改走代理），需重写配置+重启内核
  Future<void> switchScene(String scene) async {
    if (scene == _scene && _connected) return;
    _scene = scene;
    if (_connected) {
      if (Platform.isAndroid) {
        // ★ 安卓热重载：tun 段不变（fd 不变）→ 内核 OnReload 路径，
        //   不重启隧道，比 Windows 全重启更快
        await _hotReloadKernel();
        return;
      }
      // 用缓存 token 重写配置 + 重启内核，不重新拉订阅（快）
      await disconnect();
      await _prepareNetwork();
      await _startKernel();
    }
  }

  /// ★ 安卓热重载：重写 YAML（场景规则不同）→ XilianStart 重新应用。
  ///   不重建隧道（fd 不变），仅内核内部 reload。secret 沿用，
  ///   避免在途 REST 请求鉴权错位。
  Future<void> _hotReloadKernel() async {
    final config = ConfigTemplate.build(
      panelUrl: _cachedPanelUrl,
      subscribeToken: _cachedToken,
      secret: _secret,
      scene: _scene,
      android: true,
    );
    // tun 段含 {{FD}} 占位——热重载时 fd 不变，用已建立的 fd 替换
    final yaml =
        config.replaceAll('{{FD}}', '${AndroidKernel.instance.currentFd}');
    await AndroidKernel.instance.reload(yaml);
  }

  /// 实时流量（累计字节）。
  /// ★ mihomo 的 /traffic 是流式端点（chunked 持续输出，永不结束），
  ///   http.get 等响应体读完会永远超时。改用 /connections（一次性返回），
  ///   其自带 uploadTotal/downloadTotal = 累计流量字节。
  Future<Map<String, dynamic>> traffic() async {
    final data = await _mihomoGet('/connections');
    return {
      'up': 0,
      'down': 0,
      'upTotal': (data['uploadTotal'] as num?)?.toInt() ?? 0,
      'downTotal': (data['downloadTotal'] as num?)?.toInt() ?? 0,
    };
  }

  /// 活动连接列表（读 /connections 的 connections 字段）
  Future<dynamic> connections() async {
    try {
      final data = await _mihomoGet('/connections');
      return data['connections'] ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// 出站公网 IP（走代理访问 ipify，即"别人看到的我的出口 IP"）
  Future<String?> outboundIp() async {
    final client = HttpClient();
    client.findProxy = (uri) => 'PROXY 127.0.0.1:$httpPort';
    client.connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse('http://api.ipify.org'));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      final ip = body.trim();
      return RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(ip) ? ip : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// 本机公网 IP（直连访问 myip.ipip.net，即"这台设备真实的本地公网 IP"）。
  /// ★ 与 [outboundIp] 相反：**不走代理**。代理（TUN/系统代理）模式下，
  ///   靠内核 rules 顶层 `DOMAIN,myip.ipip.net,DIRECT` 保证拿到的是真实本机 IP，
  ///   而非出站节点 IP。返回 myip.ipip.net 回显里的「当前 IP：x.x.x.x」。
  Future<String?> localPublicIp() async {
    final client = HttpClient();
    client.findProxy = (uri) => 'DIRECT';
    client.connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse('https://myip.ipip.net'));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      final m = RegExp(r'当前\s*IP\s*[：:]\s*([0-9]{1,3}(?:\.[0-9]{1,3}){3})')
          .firstMatch(body);
      return m?.group(1);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  // ── 内部工具 ──────────────────────────────────────────────

  /// 随机生成 external-controller 鉴权 secret（不硬编码弱密钥）
  String _randomSecret() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(18, (_) => rnd.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// 轮询探测端口是否就绪
  Future<bool> _waitForPort(int port, {int timeoutSec = 12}) async {
    final deadline = DateTime.now().add(Duration(seconds: timeoutSec));
    while (DateTime.now().isBefore(deadline)) {
      try {
        final socket = await Socket.connect('127.0.0.1', port,
            timeout: const Duration(milliseconds: 500));
        socket.destroy();
        return true;
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 300));
      }
    }
    return false;
  }

  /// 设置 / 清除 Windows 系统代理（HKCU Internet Settings）+ 通知系统刷新
  /// ★ 返回是否设置成功（供 connect 校验，避免"显示已连接但代理没接管"）
  bool _setSystemProxy(bool enable) {
    try {
      // ★ 必须写权限（默认 readOnly，用只读句柄写值会访问拒绝）
      final key = Registry.openPath(
        RegistryHive.currentUser,
        path: r'Software\Microsoft\Windows\CurrentVersion\Internet Settings',
        desiredAccessRights: AccessRights.writeOnly,
      );
      key.createValue(RegistryValue(
        'ProxyEnable',
        RegistryValueType.int32,
        enable ? 1 : 0,
      ));
      if (enable) {
        key.createValue(RegistryValue(
          'ProxyServer',
          RegistryValueType.string,
          '127.0.0.1:$httpPort',
        ));
        key.createValue(RegistryValue(
          'ProxyOverride',
          RegistryValueType.string,
          'localhost;127.*;<local>',
        ));
      }
      key.close();
      _notifySystemProxyChanged();
      return true;
    } catch (e) {
      debugPrint('[proxy] 系统代理设置失败: $e');
      return false;
    }
  }

  /// ★ 通知 Windows 刷新系统代理（InternetSetOption）
  void _notifySystemProxyChanged() {
    try {
      final wininet = DynamicLibrary.open('wininet.dll');
      final internetSetOption = wininet.lookupFunction<
          Int32 Function(IntPtr, Int32, Pointer<Void>, Int32),
          int Function(int, int, Pointer<Void>, int)>('InternetSetOptionW');
      final nullPtr = Pointer<Void>.fromAddress(0);
      // INTERNET_OPTION_SETTINGS_CHANGED = 39
      internetSetOption(0, 39, nullPtr, 0);
      // INTERNET_OPTION_REFRESH = 37
      internetSetOption(0, 37, nullPtr, 0);
    } catch (_) {
      // 刷新失败不阻断
    }
  }
}
