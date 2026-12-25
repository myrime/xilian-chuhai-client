import 'dart:io';

/// 客户端全局配置
class AppConfig {
  /// ★ 固定 App 服务端地址（客户端不提供修改入口，服务端域名固化）
  static const String baseUrl = 'https://shop.the9.city';

  /// App API 前缀（与 index.php 分发一致）
  static const String apiPrefix = '/api/v1/app';

  /// 应用名
  static const String appName = '犀联出海';

  /// 客户端平台标识（上报设备用）——运行时判定。
  /// ★ 服务端 app.php 对 platform 做白名单校验
  ///   （ios/android/windows/macos），未知值会导致设备登记被拒。
  static String get platform {
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    if (Platform.isIOS) return 'ios';
    if (Platform.isMacOS) return 'macos';
    return 'windows';
  }

  /// 客户端版本
  /// ★ 版本号规则（老大 2026-12-14）：每次新增功能 patch 位 +1（如 0.1.1 → 0.1.2），
  ///   打安装包时同步改：本文件 appVersion、pubspec.yaml 的 version、windows/install.iss 的 AppVersion + OutputBaseFilename。
  static const String appVersion = '0.1.25';

  /// ★ 隐私政策 / 服务条款（跳转 App 服务端 Web 页，内容由服务端维护）
  static const String privacyUrl = '$baseUrl/privacy';
  static const String termsUrl = '$baseUrl/terms';
}
