import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';
import 'device_id.dart';

/// App 服务端 API 客户端（单例）
///
/// 覆盖 /api/v1/app/* 全部实际接口：
/// config / auth(sms-code·register·login) / overview / plans / order /
/// traffic / identity / device / whitelist / ip-report
class ApiClient {
  ApiClient._();

  static final ApiClient instance = ApiClient._();

  String? _token;
  int? _userId;
  String? _username;

  String? get token => _token;
  int? get userId => _userId;
  String? get username => _username;

  bool get loggedIn => _token != null && _token!.isNotEmpty;

  /// 从本地恢复登录态
  Future<void> restore() async {
    final sp = await SharedPreferences.getInstance();
    _token = sp.getString('token');
    _userId = sp.getInt('user_id');
    _username = sp.getString('username');
  }

  Future<void> _saveSession(Map<String, dynamic> data) async {
    _token = data['token'] as String?;
    _userId = data['user_id'] as int?;
    _username = data['username'] as String?;
    final sp = await SharedPreferences.getInstance();
    if (_token != null) await sp.setString('token', _token!);
    if (_userId != null) await sp.setInt('user_id', _userId!);
    if (_username != null) await sp.setString('username', _username!);
  }

  Future<void> logout() async {
    _token = null;
    _userId = null;
    _username = null;
    final sp = await SharedPreferences.getInstance();
    await sp.remove('token');
    await sp.remove('user_id');
    await sp.remove('username');
  }

  String _url(String path) => '${AppConfig.baseUrl}${AppConfig.apiPrefix}$path';

  Map<String, String> _headers({bool auth = false}) {
    final h = <String, String>{'Content-Type': 'application/json'};
    if (auth && _token != null) h['Authorization'] = 'Bearer $_token';
    return h;
  }

  /// 统一解析：code == 'OK' 返回整个 body，否则抛 [ApiException]
  Map<String, dynamic> _parse(http.Response resp) {
    Map<String, dynamic> body;
    try {
      body = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw ApiException('BAD_RESPONSE', '服务端响应异常（HTTP ${resp.statusCode}）');
    }
    if (body['code'] != 'OK') {
      throw ApiException(
        body['code'] as String? ?? 'ERROR',
        body['message'] as String? ?? '请求失败',
      );
    }
    return body;
  }

  /// ★ 共享 HTTP 客户端（单例，连接池 / keep-alive 复用）：
  ///  1. 避免每个请求新建 HttpClient 造成 TLS 握手风暴（页面快速切换时
  ///     并发新连接易触发 HandshakeException）；
  ///  2. 强制 DIRECT：控制面 API 永不走系统代理（连接代理时系统代理指向
  ///     127.0.0.1:7890，若被劫持会把 API 流量带进代理链，出口节点 IP
  ///     访问服务端可能导致握手中断）。
  static http.Client? _sharedClient;
  static http.Client get _client {
    if (_sharedClient == null) {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
      c.findProxy = (uri) => 'DIRECT';
      _sharedClient = IOClient(c);
    }
    return _sharedClient!;
  }

  /// 统一请求入口：网络层异常（HandshakeException / SocketException /
  /// TimeoutException 等）指数退避重试 [retries] 次；重试耗尽后转为友好
  /// 中文提示（页面不再显示原始异常文本）。业务异常（ApiException）不重试。
  Future<Map<String, dynamic>> _request(
    Future<http.Response> Function() send, {
    int retries = 2,
  }) async {
    http.Response? resp;
    Object? lastErr;
    for (var attempt = 0; attempt <= retries; attempt++) {
      try {
        resp = await send().timeout(const Duration(seconds: 20));
        lastErr = null;
        break;
      } catch (e) {
        lastErr = e;
        if (attempt < retries) {
          await Future.delayed(Duration(milliseconds: 400 * (1 << attempt)));
        }
      }
    }
    if (lastErr != null) {
      throw ApiException('NETWORK', _friendlyNetworkError(lastErr));
    }
    return _parse(resp!);
  }

  /// 网络层异常 → 用户友好中文提示
  static String _friendlyNetworkError(Object e) {
    final s = e.toString();
    if (s.contains('HandshakeException') ||
        s.contains('CertificateException')) {
      return '安全连接失败，请检查网络后重试';
    }
    if (s.contains('SocketException') || s.contains('ConnectionException')) {
      return '无法连接服务器，请检查网络后重试';
    }
    return '网络请求失败，请检查网络后重试';
  }

  Future<Map<String, dynamic>> _get(String path, {bool auth = true}) =>
      _request(() =>
          _client.get(Uri.parse(_url(path)), headers: _headers(auth: auth)));

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body, {
    bool auth = true,
  }) =>
      _request(() => _client.post(Uri.parse(_url(path)),
          headers: _headers(auth: auth), body: jsonEncode(body)));

  // ── 公开接口（无需鉴权）──────────────────────────────────────
  Future<Map<String, dynamic>> config() => _get('/config', auth: false);

  Future<Map<String, dynamic>> smsCode(String phone, String purpose) =>
      _post('/auth/sms-code', {'phone': phone, 'purpose': purpose},
          auth: false);

  Future<Map<String, dynamic>> register(
      String phone, String smsCode, String password) async {
    final d = await _post('/auth/register',
        {'phone': phone, 'sms_code': smsCode, 'password': password},
        auth: false);
    await _saveSession(d);
    await autoEnroll();
    return d;
  }

  Future<Map<String, dynamic>> loginPassword(String phone, String password,
      {String? deviceId}) async {
    final d = await _post('/auth/login', {
      'phone': phone,
      'mode': 'password',
      'password': password,
      'device_id': deviceId ?? '',
    }, auth: false);
    await _saveSession(d);
    await autoEnroll();
    return d;
  }

  Future<Map<String, dynamic>> loginSms(String phone, String smsCode,
      {String? deviceId}) async {
    final d = await _post('/auth/login', {
      'phone': phone,
      'mode': 'sms',
      'sms_code': smsCode,
      'device_id': deviceId ?? '',
    }, auth: false);
    await _saveSession(d);
    await autoEnroll();
    return d;
  }

  // ── 鉴权接口 ─────────────────────────────────────────────────
  Future<Map<String, dynamic>> overview() => _get('/overview');

  /// 拉取订阅配置（完整 ClashMeta YAML）
  Future<Map<String, dynamic>> subscription({bool refresh = false}) =>
      _get(refresh ? '/subscription?refresh=1' : '/subscription');

  /// 合规状态（SOC 绑定 + 审计留痕）
  Future<Map<String, dynamic>> compliance() => _get('/compliance');

  Future<Map<String, dynamic>> plans() => _get('/plans');

  Future<Map<String, dynamic>> traffic({String? month}) =>
      _get(month == null || month.isEmpty ? '/traffic' : '/traffic?month=$month');

  Future<Map<String, dynamic>> identityStatus() => _get('/identity/status');

  Future<Map<String, dynamic>> identityVerify(Map<String, dynamic> body) =>
      _post('/identity/verify', body);

  Future<Map<String, dynamic>> deviceList() => _get('/device/list');

  Future<Map<String, dynamic>> deviceEnroll(
    String deviceId,
    String platform, {
    String deviceName = '',
    String deviceModel = '',
    String osVersion = '',
    String appVersion = '',
  }) =>
      _post('/device/enroll', {
        'device_id': deviceId,
        'platform': platform,
        'device_name': deviceName,
        'device_model': deviceModel,
        'os_version': osVersion,
        'app_version': appVersion,
      });

  /// 登录后自动登记本机硬件（不强制绑死，仅留痕；失败不阻断登录）
  Future<void> autoEnroll() async {
    try {
      final deviceId = await getDeviceId();
      await deviceEnroll(deviceId, AppConfig.platform,
          appVersion: AppConfig.appVersion);
    } catch (_) {
      // 设备登记失败不阻断登录
    }
  }

  Future<Map<String, dynamic>> whitelistMine() => _get('/whitelist/mine');

  Future<Map<String, dynamic>> whitelistCheck(String domain) =>
      _get('/whitelist/check?domain=${Uri.encodeComponent(domain)}');

  Future<Map<String, dynamic>> whitelistRequest(
          String domain, String category, String purpose) =>
      _post('/whitelist/request',
          {'domain': domain, 'category': category, 'purpose': purpose});

  Future<Map<String, dynamic>> createOrder(
    int planId, {
    Map<String, dynamic> options = const {},
    String country = '',
    String bandwidth = '',
    String promoCode = '',
  }) =>
      _post('/order', {
        'plan_id': planId,
        'options': options,
        'country': country,
        'bandwidth': bandwidth,
        'promo_code': promoCode,
      });

  /// 发起支付：为订单指定渠道并返回支付信息（qrcode/redirect/form），余额渠道直接扣款返回 paid
  Future<Map<String, dynamic>> payOrder(String orderNo, {String channel = ''}) =>
      _post('/order/$orderNo/pay', {'channel': channel});

  /// 订单支付状态（扫码后轮询）
  Future<Map<String, dynamic>> orderStatus(String orderNo) =>
      _get('/order/$orderNo/status');

  /// 可用支付方式列表（余额 + 后台启用的所有渠道）
  Future<Map<String, dynamic>> payChannels() => _get('/pay/channels');

  /// 余额与流水
  Future<Map<String, dynamic>> walletInfo() => _get('/wallet');

  /// 余额充值下单（amount 单位：元），返回 order_no + payable_cents
  Future<Map<String, dynamic>> walletDeposit(num amount) =>
      _post('/wallet/deposit', {'amount': amount});

  /// 优惠码试算（下单前实时校验折扣金额）
  Future<Map<String, dynamic>> promoCheck(String code, int amountCents) =>
      _get('/promo/check?code=${Uri.encodeComponent(code)}&amount=$amountCents');
}

/// API 业务异常
class ApiException implements Exception {
  final String code;
  final String message;

  ApiException(this.code, this.message);

  @override
  String toString() => message;
}
