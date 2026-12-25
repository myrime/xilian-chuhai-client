import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';

import 'api_client.dart';
import 'config.dart';
import 'pages/home_page.dart';
import 'pages/login_page.dart';
import 'proxy_service.dart';
import 'single_instance.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // ★ 单实例：已有实例则激活其窗口并退出本实例（避免两个 App / 新实例显示未联网）
  //   仅 Windows：命名互斥量 + FindWindow 是 Win32 机制；安卓由系统保证单实例。
  if (Platform.isWindows && !SingleInstance.tryAcquire()) {
    exit(0);
  }

  await ApiClient.instance.restore();
  runApp(const XilianApp());
}

class XilianApp extends StatefulWidget {
  const XilianApp({super.key});

  @override
  State<XilianApp> createState() => _XilianAppState();
}

class _XilianAppState extends State<XilianApp> {
  late final AppLifecycleListener _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: _onExitRequested,
    );
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  Future<AppExitResponse> _onExitRequested() async {
    // ★ 根治孤儿进程：App 点 × 关闭前先断开代理（杀 mihomo + 恢复系统代理）
    await ProxyService.instance.disconnect();
    return AppExitResponse.exit;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AppTheme.liveNotifier,
      builder: (context, isLive, _) {
        return MaterialApp(
          title: AppConfig.appName,
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark(),
          home: ApiClient.instance.loggedIn
              ? const HomePage()
              : const LoginPage(),
        );
      },
    );
  }
}
